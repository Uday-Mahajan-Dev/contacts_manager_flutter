# Contacts Manager (Offline-First Flutter App)

An offline-first Contacts Manager built with Flutter, Riverpod, Drift (SQLite), Dio, and `go_router` against the DummyJSON `/users` API. SQLite is the single source of truth for all displayed contacts; mutations made offline persist locally in a durable sync queue and synchronize automatically when connectivity returns.

- **Flutter SDK**: `3.41.4` (`channel stable`)
- **Dart SDK**: `3.11.1` (sound null safety)

---

## Features

- **Paginated Contacts List**: Fetches remote pages using `limit`/`skip` (`AppConstants.defaultPageSize = 20`) without loading the full remote dataset at once; displays a loading footer, pull-to-refresh (page 1), and distinct initial loading, loaded, empty, offline, and error-with-retry states.
- **Debounced Offline-First Search**: Filters by first name, last name, full name, or email with a `350ms` debounce (`AppConstants.searchDebounceDuration`). Queries local SQLite immediately while typing and reconciles remote `/users/search?q=...` results when online, ignoring stale responses via request generation tokens and Dio `CancelToken`s.
- **Contact Details**: Displays full profile identity, deterministic initials avatar (with HTTPS image fallback), contact/work/location cards, a minimal-contact prompt (`Add details`), reactive `SyncStatusBadge` (`Synced`, `Local only`, `Pending`, `Syncing`, `Failed`), and a manual **Retry sync** action + error banner when a contact is in `SyncStatus.failed`.
- **Validated Create & Edit Form**: Sectioned `Identity`, `Contact`, and `Work & Location` cards with required `firstName`, optional `lastName`, validated `email` and `phone`, duplicate-Save prevention, `PopScope` + Back/Cancel unsaved-changes confirmation, and drag-to-dismiss keyboard ergonomics.
- **Optimistic Delete & Tombstones**: Confirmation dialog removes the contact immediately from active UI via soft-delete tombstones (`is_deleted = 1`) for synced/remote contacts or atomic hard-delete for unsynced local-only creations.
- **Persistent Sync Queue & Recovery**: Durable `sync_queue` table with monotonic `sequence_no` FIFO ordering, exponential backoff with jitter, automatic flush on startup/resume/connectivity recovery, and `in_flight` crash recovery.

---

## Architecture

The project follows a strict 3-layer Clean Architecture (`Presentation → Domain → Data`):

```text
Presentation (Flutter Screens, Widgets, Riverpod Controllers)
   │  observes reactive SQLite streams & invokes Domain UseCases
   ▼
Domain (Pure Dart: Entities, Validators, Repository Interfaces, UseCases)
   │  implemented by
   ▼
Data (ContactRepositoryImpl, Drift/SQLite DAOs, Dio RemoteDataSource, SyncEngine)
```

### Key Choices & Reasoning

- **State Management & DI (`flutter_riverpod`)**: Compile-safe dependency injection without global singletons reached from widgets, clean `StreamProvider` bindings for reactive Drift queries, `ref.onDispose` lifecycle management, and straightforward provider overrides in tests.
- **Local Persistence (`drift` + SQLite)**: Type-safe, parameterized SQLite queries, reactive `watch*` streams, atomic transactions across `contacts`, `sync_queue`, and `sync_metadata`, and foreign-key enforcement (`PRAGMA foreign_keys = ON`).
- **Networking (`dio`)**: HTTPS-only `Dio` client (`createDioClient`) with explicit timeouts, `CancelToken` support, allowlisted `?select=...` fields, and `DioErrorMapper` translating transport/HTTP errors into sealed `AppFailure` types.
- **Routing (`go_router`)**: Declarative routes (`/`, `/contacts/new`, `/contacts/:localId`, `/contacts/:localId/edit`) in `lib/app/router.dart`.

### Folder Structure

```text
lib/
├── main.dart
├── app/
│   ├── app.dart                         # MaterialApp.router + SyncLifecycleScope
│   ├── providers.dart                   # Riverpod DI wiring (DB, Dio, repos, use cases)
│   ├── router.dart                      # go_router route definitions
│   ├── sync_lifecycle_scope.dart        # Startup & app-resume sync trigger
│   └── theme/app_theme.dart             # Crisp Slate Utility Material 3 theme & tokens
├── core/
│   ├── constants/app_constants.dart     # Page size (20), debounce (350ms), backoff bounds
│   ├── errors/                          # Sealed AppFailure hierarchy & Result<T>
│   ├── network/                         # ConnectivityService, HTTPS Dio client & error mapper
│   └── utils/clock.dart                 # Injectable UTC Clock for deterministic backoff
├── domain/
│   ├── entities/                        # Contact, ContactDraft, SyncOperation, PageFetchInfo
│   ├── repositories/                    # ContactRepository & SyncRepository interfaces
│   ├── usecases/                        # Watch, LoadPage, Search, Save, Delete, SyncPending
│   └── validation/contact_validator.dart# Pure-Dart normalization & field validation
├── data/
│   ├── local/                           # AppDatabase, Drift tables & DAOs (ContactsDao, SyncQueueDao)
│   ├── mappers/                         # ContactLocalMapper & ContactRemoteMapper
│   ├── remote/                          # DummyJsonContactsRemoteDataSource & json_serializable DTOs
│   ├── repositories/contact_repository_impl.dart
│   └── sync/sync_engine.dart            # Single-flight FIFO queue processor & backoff
└── presentation/
    ├── controllers/                     # ContactsList, ContactDetail, ContactForm, ContactDelete, ContactRetry
    ├── screens/                         # ContactsListScreen, ContactDetailScreen, ContactFormScreen
    └── widgets/                         # ContactAvatar, ContactListTile, SyncStatusBadge, shared views
```

---

## Offline-First & Synchronization Behavior

1. **SQLite as Single Source of Truth**: Widgets never read Dio responses directly. Remote pagination, refresh, and search results are reconciled into SQLite inside `ContactRepositoryImpl`, and Drift `watch*` streams update the UI reactively.
2. **Identity Model**: Every contact uses a client-generated UUID `local_id` as its SQLite primary key and a nullable unique `remote_id` integer for remote association.
3. **Transactional Queueing**: `createContact`, `updateContact`, and `deleteContact` update `contacts` and `sync_queue` atomically in a single Drift transaction.
4. **Effective UI Sync Status**: `ContactsDao` left-outer-joins `contacts` with `sync_queue` and `ContactLocalMapper.deriveEffectiveSyncStatus` applies strict precedence:
   `in_flight` (`Syncing`) > `failed` / `permanent_failed` (`Failed`) > `pending` (`Pending`) > cached contact status (`Synced` / `Local only`).
5. **FIFO & Backoff**: `SyncEngine` processes one head operation per contact ordered by monotonic `sequence_no`, recovers interrupted `in_flight` rows on startup (`recoverInterruptedInFlight`), retries transient failures with capped exponential backoff + jitter (`2s` base, `300s` cap), and stops retrying `permanent_failed` errors.

### Conflict & Ordering Case: Offline Edit Followed by Delete

When a contact is created or edited offline and then deleted before synchronization completes:
- **Unsynced local-only contact (`remoteId == null`, pending `CREATE` only)**: `ContactRepositoryImpl.deleteContact` cancels the pending `CREATE` and hard-deletes the local contact inside one transaction so no orphan remote `POST` is ever sent.
- **In-flight `CREATE` or existing `remoteId != null` contact**: `deleteContact` marks `is_deleted = 1` (tombstone), cancels any unstarted `UPDATE` operations, and appends a `DELETE` operation after any `in_flight` head operation. `ContactsDao` excludes tombstoned rows from all UI queries/streams, and remote `refreshFirstPage` / `fetchNextPage` / `searchRemoteAndCache` preserve `is_deleted = 1` and `has_local_override = 1` so deleted or locally edited contacts are never resurrected or overwritten.

---

## API Integration & Known Limitations

- **Endpoints (`https://dummyjson.com`)**:
  - `GET /users?limit=20&skip=...&select=...`
  - `GET /users/search?q=...&limit=30&skip=0&select=...`
  - `POST /users/add`
  - `PUT /users/{id}`
  - `DELETE /users/{id}`
- **DummyJSON Simulated Writes**: DummyJSON mutation endpoints (`POST`, `PUT`, `DELETE`) return simulated `200`/`201` responses without persisting changes on the server, and repeated `POST /users/add` calls return `id: 209`. Therefore, reconciled local creations settle as `SyncStatus.localOnly` (`local_only`) rather than falsely claiming durable remote `synced` persistence.
- **CREATE Idempotency Across Process Crashes**: `SyncEngine` uses an in-memory `_unackedCreateResults` cache to avoid re-sending `POST /users/add` if local acknowledgement fails within the same process, but this cannot guarantee exactly-once `CREATE` across an OS process kill between remote HTTP success and local SQLite acknowledgement without server-side idempotency keys.
- **Android Runtime Verification**: Automated Flutter unit, widget, and end-to-end integration tests pass, and debug APK compilation is verified; however, live Android emulator/device runtime verification remains **blocked** because the configured AVD (`AlgoVerse_API36`) stalled before Android boot completion during earlier environment checks.

---

## Setup & Execution (Windows PowerShell)

### Prerequisites
- Flutter `3.41.4` (`stable`), Dart `3.11.1`
- Android SDK (for building the debug APK)

### Commands

```powershell
# Install dependencies
flutter pub get

# Run static analysis
flutter analyze

# Verify formatting
dart format --output=none --set-exit-if-changed .

# Run the complete test suite (single documented command)
flutter test

# Run tests with LCOV coverage
flutter test --coverage

# Run the application on a connected device/emulator
flutter run

# Build the debug APK
flutter build apk --debug
```

---

## Testing & Coverage

- **Single documented test command**: `flutter test`
- **Final verified test count**: **219 / 219 passing** (`exit code 0`), covering:
  - **Domain (`lib/domain/`)**: Entity behavior, pure-Dart validation/normalization, and all 6 use cases.
  - **Data & Sync (`lib/data/`)**: Drift schema/indexes/foreign keys, `ContactsDao` escaped `LIKE` search & join status derivation, `ContactRepositoryImpl` transactional coalescing & remote reconciliation, `DummyJsonContactsRemoteDataSource` & DTOs, `SyncEngine` FIFO/backoff/recovery/disposal, and file-backed SQLite DB recreation.
  - **Presentation & Integration**: Riverpod providers, all 5 presentation controllers/providers, `ContactsListScreen`, `ContactDetailScreen`, `ContactFormScreen`, `SyncStatusBadge`, shared UI primitives, responsive `320x568` (`2.0x` textScale) & `1024x768` layouts, and `test/integration/app_end_to_end_test.dart`.
- **Freshly generated line coverage (`coverage/lcov.info`)**:
  - **Overall (all `lib/` including generated `*.g.dart`)**: `3052 / 4354` lines (**70.10%**)
  - **Overall (non-generated `lib/`, excluding `*.g.dart`)**: `2593 / 2917` lines (**88.89%**)
  - **Data layer (`lib/data/` excluding `*.g.dart`)**: `1097 / 1289` lines (**85.10%**) *(including `*.g.dart`: `1556 / 2726` = **57.08%**)*
  - **Domain layer (`lib/domain/`, no generated files)**: `205 / 221` lines (**92.76%**)
- **Automated testing limits**: Remote HTTP calls and `ConnectivityService` are mocked in tests; live Android OS process kill/relaunch and real device network transitions are not covered by widget/unit tests.

---

## Deliverables

- **Debug APK path**: `build/app/outputs/flutter-apk/app-debug.apk` (generated via `flutter build apk --debug`).
- **Install on a connected Android device/emulator**:
  ```powershell
  flutter install --debug
  ```
