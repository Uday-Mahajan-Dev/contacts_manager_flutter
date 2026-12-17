# PROJECT_PLAN.md — Offline-First Contacts Manager (Phase 0 Assessment)

> **Status:** Phase 0 Engineering Assessment & Architecture Plan (Awaiting Owner Approval)
> **Primary Specification:** `Flutter_Developer_Assignment (1).pdf`
> **Workspace:** `c:\Users\udayk\Contacts_Manager`

---

## 1. Assignment Requirement Breakdown

### 1.1 Functional Requirements (Must-Have)
| ID | Area | Requirement | Key Details & Edge Cases |
|----|------|-------------|------------------------|
| FR-1 | Contacts List | Paginated / infinite-scroll list | Fetch via `limit`/`skip` (never load all 208 at once); loading footer for next page; pull-to-refresh re-syncs page 1; distinct states for initial loading, loaded, empty, and error with retry. |
| FR-2 | Contact Row | Avatar, full name, email, phone | Handle missing/empty fields gracefully; long names and unusual Unicode characters must not break layout; offline/broken avatar URLs fall back cleanly to initials. |
| FR-3 | Search | Debounced search by name/email | Debounce ~300–400ms (350ms target); no request per keystroke; cancel/ignore stale in-flight responses; run against local SQLite when offline (and always render from local DB). |
| FR-4 | Contact Detail | Full contact info screen | View full details + per-row sync status badge (`synced`, `pending`, `failed`, `in_flight`) and retry action if failed. |
| FR-5 | Create & Edit | Validated form | Name required, valid email, valid phone; inline validation messages rejecting obviously invalid input; prevent duplicate submission on double-tap Save. |
| FR-6 | Delete | Confirmation + optimistic delete | Confirmation dialog before delete; row disappears immediately in UI (optimistic local update) and is reconciled via sync queue. |
| FR-7 | Offline-First & Sync | SQLite as single source of truth | UI reads exclusively from local DB; mutations persist transactionally before sync; pending-sync queue with per-row status; automatic flush on connectivity return; exponential backoff; surface persistent failures to user. |
| FR-8 | Conflict / Ordering | Documented & handled conflict case | Handle create → edit → delete while offline, edit → delete while offline, and concurrent/interrupted sync. |
| FR-9 | Deliverables | Git, README, Tests, APK | Public Git repo with clean incremental commits; comprehensive `README.md`; unit + widget tests runnable via single command + coverage report; runnable debug APK (or 60–90s recording). |

### 1.2 Non-Negotiable Engineering Principles
1. SQLite (via Drift) is the single source of truth; UI never reads directly from network responses.
2. Layered architecture: `Presentation → Domain → Data` with repository interfaces isolating domain from data sources.
3. No database or networking logic inside widgets; no global singletons accessed from widgets (DI via Riverpod).
4. All mutations persist transactionally locally before synchronization is attempted.
5. Synchronization survives app termination/restarts with zero silent data loss.
6. HTTPS only, parameterized queries only, strict boundary validation, no fake security claims.
7. Priority order: Correctness & Data Integrity → Offline-First → Security & Validation → Automated Testing → Architecture & Maintainability → UI/UX Polish.

### 1.3 Bonus Scope (Deferred Until Must-Haves Are Solid)
- Persisted light/dark theme toggle.
- Lightweight GitHub Actions CI (`flutter analyze` + `flutter test`).
- Sort options (name, city) / golden tests / empty-state illustrations.

### 1.4 Assignment Ambiguities & Missing Requirements Identified
1. **DummyJSON non-persistent mutations vs Pull-to-Refresh:** DummyJSON returns simulated responses (`POST /users/add` always returns `id: 209`; `PUT`/`DELETE` do not persist on server). Without explicit reconciliation rules, a subsequent pull-to-refresh or search would overwrite locally edited contacts or resurrect locally deleted contacts. (Addressed in Section 8.)
2. **Search online vs local truth:** Requirement 2.2 asks for debounced API search + offline local search, while Requirement 2.4 mandates UI always reads from SQLite. Solution: UI always watches SQLite `LIKE` query; when online, debounced search fetches `/users/search?q=...`, upserts non-conflicting results into SQLite, and SQLite's reactive stream updates the UI.
3. **Contact form fields vs DummyJSON schema:** DummyJSON has `firstName` + `lastName` separately, while the prompt specifies "name required, valid email, valid phone" plus optional detail fields (e.g., company, address/city). We will require `firstName` (and support `lastName`, `email`, `phone`, plus optional `companyName`, `jobTitle`, `city`, `country`) and sanitize/normalize full name display when `lastName` is empty.
4. **Pagination offset drift with local inserts/deletes:** Because locally created contacts (`origin = 'local'`) live in the same SQLite table as remote pages (`origin = 'remote'`), `skip` for remote API pagination MUST count only `origin = 'remote'` cached entries (or track `nextRemoteSkip`), not `COUNT(*) FROM contacts`.

---

## 2. Environment Inspection Results

Inspected on `2026-12-17` via `flutter --version`, `dart --version`, `flutter doctor -v`, `flutter emulators`, `adb devices`, `git --version`, and live DummyJSON endpoint checks:

| Component | Observed Value / Status | Notes / Action Needed |
|-----------|------------------------|-----------------------|
| **OS** | Windows 11 (`10.0.26300.10251`, `en-IN`) | Verified via `flutter doctor -v` |
| **Flutter SDK** | `3.41.4` (channel `stable`, rev `ff37bef603`) at `C:\Users\udayk\Flutter` | Satisfies Flutter stable requirement |
| **Dart SDK** | `3.11.1` (stable, `windows_x64`) | Null-safety enabled |
| **Android SDK** | `C:\Users\udayk\Android` (`ANDROID_SDK_ROOT` set), platform `android-36`, build-tools `36.0.0`, emulator `37.1.11.0` | **Action required before APK build:** `flutter doctor` reported `! Some Android licenses not accepted` (`flutter doctor --android-licenses`) |
| **Java / JDK** | `JAVA_HOME = C:\Program Files\Java\jdk-21.0.10` (JDK `21.0.10+8-LTS-217`); `java` on `PATH` is `17.0.12` | Gradle uses `JAVA_HOME` (JDK 21), compatible with Android 36/AGP 8+. Verify Gradle build in Phase 1. |
| **Android Devices / Emulators** | 1 AVD configured (`AlgoVerse_API36`, Google Android); `adb devices` currently empty | Emulator will need to be booted when running manual E2E / APK smoke verification |
| **Other Toolchains** | Visual Studio Build Tools 2019 (`16.11.52`), Chrome `158.0.8127.108`, Edge `159.0.4402.55` | Windows desktop target available if needed, primary target is Android APK |
| **Git** | `2.51.1.windows.1`; workspace is NOT yet a Git repository | Initialize Git repo in Phase 1 with `.gitignore` and incremental commits |
| **Workspace Files** | `Flutter_Developer_Assignment (1).pdf` only | Confirmed as intended project workspace |
| **DummyJSON API Check** | Live `GET /users?limit=2&skip=0` returned `total: 208`; `GET /users/search?q=emily.johnson` matched email; `?select=...` filtered fields | Confirmed `?select=firstName,lastName,email,phone,image,company,address` avoids fetching `password`, `ssn`, `ein`, `bank`, `crypto`, `ip`, `macAddress` |

---

## 3. Recommended Architecture

We will use a **3-layer Clean/Layered Architecture** (`Presentation → Domain → Data`) paired with **Offline-First Reactive Streams**:

```
┌──────────────────────────────────────────────────────────────────────┐
│                         PRESENTATION LAYER                           │
│  Screens & Widgets (List, Search, Detail, Form) + go_router          │
│  Riverpod Notifiers / StreamProviders (UI state, debounce, guards)   │
└─────────────────────────────────┬────────────────────────────────────┘
                                  │ calls UseCases / Watches Streams
                                  ▼
┌──────────────────────────────────────────────────────────────────────┐
│                            DOMAIN LAYER                              │
│  Pure Dart Entities (Contact, SyncOperation, SyncStatus, Result/AppError)
│  Input Validators (Name, Email, Phone, Length/Control-Char Sanitizer)│
│  Repository Interfaces (ContactRepository, SyncRepository)           │
│  Use Cases (WatchContacts, FetchNextPage, Refresh, Search,           │
│             CreateContact, UpdateContact, DeleteContact, SyncQueue)  │
└─────────────────────────────────┬────────────────────────────────────┘
                                  │ implemented by
                                  ▼
┌──────────────────────────────────────────────────────────────────────┐
│                             DATA LAYER                               │
│  ContactRepositoryImpl & SyncEngine (lock/mutex, backoff, coalescing)│
│  ┌──────────────────────────────┐  ┌──────────────────────────────┐  │
│  │   Local Data Source (Drift)  │  │  Remote Data Source (Dio)    │  │
│  │  SQLite: contacts, sync_queue│  │  HTTPS DummyJSON /users API  │  │
│  │  sync_metadata (pagination)  │  │  Timeouts, CancelToken, DTOs │  │
│  └──────────────────────────────┘  └──────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────┘
```

### Architectural Rules
- **Single Source of Truth:** Presentation only observes Drift `Stream<List<Contact>>` / `Stream<Contact?>` via Domain use cases. Network calls write to SQLite; UI reacts to SQLite.
- **State Management & DI Justification:** **Riverpod (`flutter_riverpod`)** provides compile-safe dependency injection without global singletons, seamless `StreamProvider` bindings for reactive Drift queries, built-in `ref.onDispose` cleanup for debounce timers/CancelTokens, and trivial provider overrides in widget/unit tests.
- **Typed Error Handling:** No raw `dynamic` catches or leaked Dio/SQLite exceptions in UI. Data layer maps exceptions into a sealed `AppFailure` hierarchy (`NetworkFailure`, `TimeoutFailure`, `ServerFailure`, `ValidationFailure`, `StorageFailure`, `CancelledFailure`).

---

## 4. Folder Structure

```text
lib/
├── main.dart
├── app/
│   ├── app.dart                         # MaterialApp.router, theme, connectivity sync listener
│   ├── router.dart                      # go_router routes (/contacts, /contacts/new, /contacts/:id, /contacts/:id/edit)
│   └── providers.dart                   # Top-level Riverpod DI wiring (DB, Dio, Repositories, SyncEngine)
├── core/
│   ├── constants/
│   │   └── app_constants.dart           # Page size (20), debounce (350ms), backoff bounds, field limits
│   ├── errors/
│   │   └── app_failure.dart             # Sealed AppFailure types & user-safe messages
│   ├── network/
│   │   ├── connectivity_service.dart    # Wrapper interface + connectivity_plus impl
│   │   └── dio_client.dart              # HTTPS-only Dio setup, timeouts, sanitized logging interceptor
│   └── utils/
│       └── clock.dart                   # Injectable Clock for deterministic backoff/retry tests
├── domain/
│   ├── entities/
│   │   ├── contact.dart                 # Immutable Contact entity + SyncStatus enum
│   │   ├── sync_operation.dart          # Immutable SyncOperation entity + SyncOpType enum
│   │   └── pagination_state.dart        # Remote pagination metadata
│   ├── repositories/
│   │   └── contact_repository.dart        # Abstract ContactRepository & SyncRepository interfaces
│   ├── usecases/
│   │   ├── watch_contacts_usecase.dart
│   │   ├── load_contacts_page_usecase.dart
│   │   ├── search_contacts_usecase.dart
│   │   ├── save_contact_usecase.dart    # Validates + creates/updates via repository
│   │   ├── delete_contact_usecase.dart
│   │   └── sync_pending_operations_usecase.dart
│   └── validation/
│       └── contact_validator.dart       # Strict pure-Dart validation & normalization rules
├── data/
│   ├── local/
│   │   ├── app_database.dart            # Drift database definition + schema migration
│   │   ├── app_database.g.dart          # Generated Drift code
│   │   ├── tables/
│   │   │   ├── contacts_table.dart
│   │   │   ├── sync_queue_table.dart
│   │   │   └── sync_metadata_table.dart
│   │   └── daos/
│   │       ├── contacts_dao.dart        # Parameterized queries, escaped LIKE search, transactions
│   │       └── sync_queue_dao.dart      # Enqueue, coalesce, claim in-flight, backoff updates
│   ├── remote/
│   │   ├── contacts_remote_datasource.dart
│   │   └── dtos/
│   │       ├── contact_dto.dart         # json_serializable DTOs (allowlisted fields only)
│   │       ├── contact_dto.g.dart
│   │       └── users_page_dto.dart
│   ├── mappers/
│   │   └── contact_mapper.dart          # DTO ↔ Drift row ↔ Domain entity mappers
│   ├── repositories/
│   │   └── contact_repository_impl.dart # Transactional local writes + remote pagination/search merge
│   └── sync/
│       └── sync_engine.dart             # Mutex-guarded queue processor + exponential backoff + lifecycle wakeup
└── presentation/
    ├── controllers/
    │   ├── contacts_list_controller.dart
    │   ├── contact_detail_controller.dart
    │   ├── contact_form_controller.dart
    │   └── sync_status_controller.dart
    ├── screens/
    │   ├── contacts_list_screen.dart    # Search bar, sync banner, paginated list, states
    │   ├── contact_detail_screen.dart   # Full details, sync status card, edit/delete actions
    │   └── contact_form_screen.dart     # Create/edit validated form with submit lock
    └── widgets/
        ├── contact_list_tile.dart
        ├── contact_avatar.dart          # Network avatar with offline initials fallback
        ├── sync_status_badge.dart
        └── state_views.dart             # Empty, offline-first-run, error-with-retry, loading footer
test/
├── unit/
│   ├── domain/contact_validator_test.dart
│   ├── data/contact_repository_impl_test.dart
│   ├── data/sync_engine_test.dart
│   └── data/contacts_dao_test.dart      # Using Drift NativeDatabase.memory()
└── widget/
    ├── contacts_list_screen_test.dart
    └── contact_form_screen_test.dart
```

---

## 5. Database Schema (Drift / SQLite)

### 5.1 Design Rationale
- **Primary Key:** `local_id` (UUID v4 string) is always the primary key.
- **Why `remote_id` is NOT unique globally:** DummyJSON returns `id: 209` for *every* simulated `POST /users/add`. Making `remote_id` globally `UNIQUE` would crash when syncing a second offline-created contact. Instead, we store `origin` (`'remote'` | `'local'`) and enforce uniqueness only via a partial unique index on `remote_id WHERE origin = 'remote' AND remote_id IS NOT NULL`.
- **Soft Deletes & Local Overrides:** `is_deleted` hides deleted rows immediately from UI queries while retaining a tombstone so simulated server refreshes cannot resurrect deleted contacts. `has_local_override` prevents non-persistent DummyJSON refreshes from reverting local edits.

### 5.2 Tables

#### Table 1: `contacts`
| Column | SQLite Type | Constraints / Default | Purpose |
|--------|-------------|-----------------------|---------|
| `local_id` | `TEXT` | `PRIMARY KEY` | Immutable UUID v4 (or deterministic `'remote_<id>'`? No: UUID v4 on creation, or `'remote_<id>'` for remote-discovered rows to make upserts idempotent). Using UUID v4 for local creations and `'remote_<id>'` for remote-fetched rows makes remote upserts clean and deterministic. |
| `remote_id` | `INTEGER` | `NULLABLE` | DummyJSON `id` (`1..208` for remote, `209` for simulated creates). |
| `origin` | `TEXT` | `NOT NULL` (`'remote'` / `'local'`) | Distinguishes API-fetched contacts from user-created contacts. |
| `first_name` | `TEXT` | `NOT NULL` | Required contact first/display name (1–100 chars). |
| `last_name` | `TEXT` | `NOT NULL DEFAULT ''` | Optional last name (0–100 chars). |
| `email` | `TEXT` | `NOT NULL` | Validated email (max 254 chars). |
| `phone` | `TEXT` | `NOT NULL` | Validated phone (7–25 chars). |
| `image_url` | `TEXT` | `NULLABLE` | HTTPS-validated avatar URL only; null otherwise. |
| `company_name` | `TEXT` | `NULLABLE` | Optional detail field. |
| `job_title` | `TEXT` | `NULLABLE` | Optional detail field. |
| `city` | `TEXT` | `NULLABLE` | Optional detail field. |
| `country` | `TEXT` | `NULLABLE` | Optional detail field. |
| `sync_status` | `TEXT` | `NOT NULL DEFAULT 'synced'` | `'synced'` \| `'pending'` \| `'in_flight'` \| `'failed'`. |
| `last_sync_error` | `TEXT` | `NULLABLE` | Sanitized user-safe error summary if `failed`. |
| `is_deleted` | `INTEGER` | `NOT NULL DEFAULT 0` | Tombstone flag (`0` = active, `1` = deleted). |
| `has_local_override` | `INTEGER` | `NOT NULL DEFAULT 0` | `1` if mutated locally so non-persistent DummyJSON refresh won't overwrite it. |
| `created_at` | `INTEGER` | `NOT NULL` | Epoch millis (UTC). |
| `updated_at` | `INTEGER` | `NOT NULL` | Epoch millis (UTC). |

**Indexes on `contacts`:**
- `CREATE UNIQUE INDEX idx_contacts_remote_origin ON contacts(remote_id) WHERE origin = 'remote' AND remote_id IS NOT NULL;`
- `CREATE INDEX idx_contacts_active_sort ON contacts(is_deleted, first_name, last_name);`
- `CREATE INDEX idx_contacts_sync_status ON contacts(sync_status);`

#### Table 2: `sync_queue`
| Column | SQLite Type | Constraints / Default | Purpose |
|--------|-------------|-----------------------|---------|
| `op_id` | `TEXT` | `PRIMARY KEY` | UUID v4 unique operation identifier. |
| `sequence_no` | `INTEGER` | `NOT NULL` | Monotonic local sequence (`AUTOINCREMENT` or `MAX(sequence_no)+1` in tx) for deterministic FIFO ordering. |
| `contact_local_id` | `TEXT` | `NOT NULL` | References `contacts.local_id`. |
| `operation_type` | `TEXT` | `NOT NULL` | `'CREATE'` \| `'UPDATE'` \| `'DELETE'`. |
| `payload_json` | `TEXT` | `NOT NULL` | JSON-serialized snapshot of contact fields for the mutation (empty `{}` for `DELETE`). |
| `status` | `TEXT` | `NOT NULL DEFAULT 'pending'` | `'pending'` \| `'in_flight'` \| `'failed'`. (Completed ops are deleted upon success.) |
| `retry_count` | `INTEGER` | `NOT NULL DEFAULT 0` | Number of failed attempts. |
| `next_retry_at` | `INTEGER` | `NOT NULL` | Epoch millis (UTC); eligible when `now >= next_retry_at`. |
| `last_error` | `TEXT` | `NULLABLE` | Sanitized failure description. |
| `created_at` | `INTEGER` | `NOT NULL` | Epoch millis (UTC). |
| `updated_at` | `INTEGER` | `NOT NULL` | Epoch millis (UTC). |

**Indexes on `sync_queue`:**
- `CREATE INDEX idx_sync_queue_ready ON sync_queue(status, next_retry_at, sequence_no);`
- `CREATE INDEX idx_sync_queue_contact ON sync_queue(contact_local_id, sequence_no);`

#### Table 3: `sync_metadata`
| Column | SQLite Type | Constraints / Default | Purpose |
|--------|-------------|-----------------------|---------|
| `key` | `TEXT` | `PRIMARY KEY` | e.g., `'remote_next_skip'`, `'remote_total'`, `'last_full_sync_at'`. |
| `value` | `TEXT` | `NOT NULL` | Stringified integer/timestamp tracking remote pagination cursor safely across restarts. |

---

## 6. Repository Design

### 6.1 Interfaces (Domain Layer)
```dart
abstract interface class ContactRepository {
  /// Reactive stream of active (non-deleted) contacts filtered locally.
  Stream<List<Contact>> watchContacts({String query = ''});

  /// Reactive stream for a single contact detail view.
  Stream<Contact?> watchContactById(String localId);

  /// Reactive count of pending/failed operations for UI badge/banner.
  Stream<int> watchPendingSyncCount();

  /// Fetches page from remote API using stored skip/limit and upserts into SQLite.
  Future<Result<PageFetchInfo>> fetchNextPage({int limit = 20});

  /// Re-syncs page 1 (skip=0) from remote API without clobbering local mutations.
  Future<Result<PageFetchInfo>> refreshFirstPage({int limit = 20});

  /// Runs remote search (if reachable) and upserts non-conflicting hits into SQLite.
  /// Stale callers are aborted via cancellation token.
  Future<Result<void>> searchRemoteAndCache(String query, {CancelToken? cancelToken});

  /// Validates and persists a new contact + enqueues CREATE atomically.
  Future<Result<Contact>> createContact(ContactDraft draft);

  /// Validates and persists edits + coalesces/enqueues UPDATE atomically.
  Future<Result<Contact>> updateContact(String localId, ContactDraft draft);

  /// Soft-deletes immediately (optimistic) + coalesces/enqueues DELETE atomically.
  Future<Result<void>> deleteContact(String localId);
}

abstract interface class SyncRepository {
  /// Recovers crashed in_flight items on startup and processes ready queue items.
  Future<SyncRunSummary> syncPendingOperations({bool ignoreBackoff = false});

  /// Manually resets a permanently/temporarily failed contact's retry timer and triggers sync.
  Future<void> retryContactSync(String contactLocalId);
}
```

### 6.2 Remote Upsert Merge Rule (in `ContactRepositoryImpl`)
When `GET /users` or `GET /users/search` returns remote users:
- Run inside a single `db.transaction`:
  - For each remote DTO, check if a row exists with `local_id = 'remote_${dto.id}'`.
  - If **absent**: insert with `sync_status = 'synced'`, `origin = 'remote'`, `has_local_override = 0`.
  - If **present** and `sync_status == 'synced'` AND `is_deleted == 0` AND `has_local_override == 0`: update fields from remote DTO.
  - If **present** and (`sync_status != 'synced'` OR `is_deleted == 1` OR `has_local_override == 1`): **skip overwriting** so pending/failed edits, local overrides, and deletes are never lost.

---

## 7. Synchronization Algorithm

### 7.1 Lifecycle & Concurrency Protection
1. **Single-Flight Mutex + Re-run Flag:** `SyncEngine` holds `_isSyncing` boolean (plus a `Completer` if callers await completion) and `_syncRequestedWhileRunning` flag. If connectivity returns or a user taps "Retry" while a sync pass is already running, `_syncRequestedWhileRunning = true` ensures one immediate follow-up pass runs after the current pass finishes, preventing duplicate HTTP submissions or race conditions.
2. **Startup Crash Recovery:** Before querying pending ops (and once at app launch), execute:
   `UPDATE sync_queue SET status = 'pending' WHERE status = 'in_flight'`
   and reconcile any `contacts.sync_status = 'in_flight'` back to `'pending'`. This guarantees termination mid-sync never strands an operation in `in_flight`.
3. **Connectivity Trigger:** Listen to `connectivity_plus` `onConnectivityChanged`. When transitioning from `none` to any non-`none` transport (and on app resume), call `syncPendingOperations()`. Never assume connectivity means internet works — rely on actual Dio response/error handling.

### 7.2 Processing Loop (Per Pass)
1. Recover stale `in_flight` rows if called on startup.
2. Query `sync_queue` ordered by `sequence_no ASC`.
3. Track `blockedContacts = <String>{}` (contacts whose earlier queue item is not yet eligible due to `next_retry_at > now` or failed earlier in this pass).
4. Iterate candidate ops in `sequence_no ASC`:
   - If `op.contactLocalId` is in `blockedContacts`, skip (preserves per-contact causal ordering).
   - If `!ignoreBackoff && op.nextRetryAt > now`, add `op.contactLocalId` to `blockedContacts` and continue.
   - **Claim Atomically:** In a short transaction, update `op.status = 'in_flight'` and `contact.sync_status = 'in_flight'`.
   - **Execute Remote Call:**
     - `CREATE` → `POST /users/add` with allowlisted payload.
     - `UPDATE` →
       - If `contact.remoteId == null`: cannot `PUT` without remote ID (invariant guard — mark failed / shouldn't happen due to FIFO barrier behind `CREATE`).
       - Else `PUT /users/${contact.remoteId}` (note: if `contact.origin == 'local'` and `remoteId == 209`, DummyJSON still returns `200` for `/users/209`? **Wait: let's verify in Phase 1** whether DummyJSON `PUT /users/209` returns 404 since max real user is 208! If `PUT /users/209` returns 404 on DummyJSON, we MUST handle simulated local creates carefully or verify `/users/209` behavior first! Marked in Section 14 to verify immediately).
     - `DELETE` → `DELETE /users/${contact.remoteId}` (if `remoteId != null`; if never synced, coalescing already purged it).
   - **On Success (2xx):**
     - Inside DB transaction:
       - Delete `op` from `sync_queue`.
       - If `CREATE`: set `contact.remoteId = response.id` (when `origin == 'local'`, non-unique).
       - Check if any **newer** queued ops remain for `contact.localId`:
         - If yes (e.g., an `UPDATE` or `DELETE` arrived while `CREATE` was `in_flight`), leave `contact.sync_status = 'pending'`.
         - If no: set `contact.sync_status = 'synced'`, `last_sync_error = null`.
   - **On Failure:**
     - Classify failure:
       - **Transport / Offline / Timeout / DNS (`connectionError`, `connectionTimeout`, `receiveTimeout`, `sendTimeout`):** Mark `op` back to `'failed'` (with backoff), `contact.sync_status = 'failed'`, and **abort the rest of the sync pass** immediately (avoids hammering dead network and burning retry counts for queued items behind it).
       - **HTTP 5xx / 429 (Transient Server Error):** Increment `retryCount`, compute backoff, set `op.status = 'failed'`, `contact.sync_status = 'failed'`, add `contact.localId` to `blockedContacts`, continue to other independent contacts.
       - **HTTP 400 / 404 / 422 (Permanent Client/Contract Error):** Cap/surface clear error message (`sync_status = 'failed'`, manual retry/edit needed), add `contact.localId` to `blockedContacts`, continue to other contacts.

### 7.3 Exponential Backoff Schedule
- Formula: `delaySeconds = min(baseSeconds * pow(2, retryCount), maxSeconds) + jitterSeconds`
  - `baseSeconds = 2` (2s, 4s, 8s, 16s, 32s, 64s, 128s, 256s, capped at `maxSeconds = 300s` = 5 minutes).
  - `jitterSeconds`: deterministic/bounded `[0, 2]` seconds to avoid thundering herd.
- Automatic retry timer: After a pass completes with scheduled future retries, `SyncEngine` schedules a single Dart `Timer` for the earliest `next_retry_at` while the app is foregrounded; connectivity changes or manual "Sync Now" / per-row "Retry" also wake it up (`ignoreBackoff: true` for explicit user retry).
- After `retryCount >= 5`, UI surfaces a prominent actionable failure banner ("Sync failed after multiple attempts — tap to retry or inspect").

---

## 8. Conflict Resolution Strategy & Offline Mutation Coalescing

All local mutations execute inside a single SQLite `db.transaction` so `contacts` and `sync_queue` can never diverge.

### 8.1 Offline Coalescing Matrix
| Existing Queue State for `contact_local_id` | New User Action | Transactional Action |
|---------------------------------------------|-----------------|----------------------|
| None | `CREATE` | Insert `contacts` (`sync_status='pending'`, `origin='local'`, `has_local_override=1`); insert `CREATE` op in `sync_queue`. |
| `CREATE` (`pending` or `failed`) | `UPDATE` | Update `contacts` row; **update existing `CREATE` op's `payload_json`** in-place, reset `retry_count=0`, `status='pending'`, `next_retry_at=now`. (No duplicate op, no `UPDATE` before `CREATE`.) |
| `CREATE` (`in_flight`) | `UPDATE` | Update `contacts` row (`sync_status='pending'`); insert new `UPDATE` op in `sync_queue` (blocked behind `in_flight` `CREATE` by `sequence_no`). |
| `CREATE` (`pending` or `failed`) | `DELETE` | **Cancel `CREATE`:** Delete `CREATE` (and any `UPDATE`) ops for `contact_local_id` from `sync_queue`; delete `contacts` row (or mark `is_deleted=1, sync_status='synced'`). Zero network calls needed! |
| `CREATE` (`in_flight`) | `DELETE` | Mark `contacts.is_deleted=1, sync_status='pending'`; enqueue `DELETE` op behind the `in_flight` `CREATE`. |
| `UPDATE` (`pending` or `failed`) | `UPDATE` | Update `contacts` row; **merge into existing `UPDATE` op's `payload_json`**, reset `retry_count=0`, `status='pending'`. |
| `UPDATE` (`in_flight`) | `UPDATE` | Update `contacts` row (`sync_status='pending'`); enqueue new `UPDATE` op behind `in_flight` `UPDATE`. |
| `UPDATE` (`pending` or `failed`) | `DELETE` | Mark `contacts.is_deleted=1, sync_status='pending'`; **delete pending/failed `UPDATE` ops** for `contact_local_id`; enqueue `DELETE` op. |
| `UPDATE` (`in_flight`) | `DELETE` | Mark `contacts.is_deleted=1, sync_status='pending'`; enqueue `DELETE` op behind `in_flight` `UPDATE`. |

### 8.2 Walk-Through: Create → Edit → Delete Offline Scenario
1. User is offline and creates `"Alice"` (`local_id = uuid-1`).
   - `contacts`: `uuid-1` (`firstName: Alice`, `sync_status: pending`, `is_deleted: 0`).
   - `sync_queue`: `[op-1: CREATE uuid-1 {Alice}]`.
2. Still offline, user edits `"Alice"` → `"Alice Cooper"`.
   - `contacts`: `uuid-1` updated (`firstName: Alice Cooper`, `sync_status: pending`).
   - `sync_queue`: `op-1` payload is coalesced in-place to `{Alice Cooper}` (still 1 op).
3. Still offline, user deletes `"Alice Cooper"`.
   - `contacts`: `uuid-1` removed (or tombstoned `is_deleted: 1, sync_status: synced`).
   - `sync_queue`: `op-1` is deleted because the contact never reached the server.
4. Connectivity returns: queue is clean; zero wasted `POST`/`PUT`/`DELETE` requests are sent; UI never flickers.

### 8.3 Remote vs Local Precedence (DummyJSON Non-Persistence)
Because DummyJSON does not persist `PUT`/`DELETE` server-side, `has_local_override = 1` and `is_deleted = 1` ensure pull-to-refresh or remote search never silently overwrites or resurrects a locally mutated contact. (Trade-off documented in Section 14 and README.)

---

## 9. Input Validation Strategy

Validation lives in `domain/validation/contact_validator.dart` (pure Dart, unit-tested) and is enforced at **two boundaries**:
1. **UI Form Boundary** (inline error messages on submit / field change).
2. **Repository / UseCase Boundary** (rejects invalid `ContactDraft` before writing to SQLite, preventing programmatic/buggy bypasses).

### 9.1 Validation & Normalization Rules
| Field | Normalization | Validation Rules |
|-------|---------------|------------------|
| **First Name** (`firstName`) | Trim outer whitespace; collapse internal multi-spaces; strip ASCII control chars (`\x00-\x1F`, `\x7F`). | Required (`>= 1` char after trim); max `100` chars; must contain at least one Unicode letter/digit (`RegExp(r'[\p{L}\p{N}]', unicode: true)` — allows international names, rejects pure punctuation/whitespace). |
| **Last Name** (`lastName`) | Same trim/control-char strip. | Optional (`0–100` chars); if non-empty, must contain at least one Unicode letter/digit. |
| **Email** (`email`) | Trim + lowercase. | Required; max `254` chars; RFC-practical regex `^[^\s@]+@[^\s@]+\.[^\s@]{2,}$`; no spaces or control characters. |
| **Phone** (`phone`) | Trim; strip control chars. | Required; allowed chars `^[+\d\s\-().]+$`; after stripping formatting chars, digit count must be `7–15` digits (rejects `"abc"`, `"123"`, `"---"`, or 40-char strings). |
| **Optional Text** (`companyName`, `jobTitle`, `city`, `country`) | Trim; strip control chars. | Max `120` chars each. |
| **Search Query** (`query`) | Trim; strip control chars; cap at `100` chars. | Escape SQL `LIKE` metacharacters (`\`, `%`, `_`) using `ESCAPE '\'` when querying SQLite. |
| **Remote Image URL** (`image`) | Trim. | Accept only valid `Uri` with `scheme == 'https'` and non-empty `host`; otherwise store `null` (fallback to initials). |

### 9.2 Double-Tap / Duplicate Submission Guard
- `ContactFormController` maintains an `isSubmitting` state lock (ignored if already submitting) AND disables the Save button while `saveContact` transaction is running.
- Navigation pops immediately on successful local commit so a second tap cannot fire.

---

## 10. Security Threat Model

### 10.1 Assets & Trust Boundaries
- **Assets:** Cached contact records (names, emails, phones, addresses), pending sync queue integrity, user device storage.
- **Trust Boundaries:**
  1. User Input → Presentation/Domain validation.
  2. Remote API (`dummyjson.com`) → TLS transport + DTO allowlist/parsing.
  3. Local Storage (SQLite) ↔ Device OS / Backup / Logs.

### 10.2 Threats & Mitigations
| Threat | Risk | Concrete Mitigation |
|--------|------|---------------------|
| **SQL Injection** | High | Exclusively use Drift's parameterized queries and typed expressions; explicitly escape `%`, `_`, `\` in `LIKE` search patterns; no raw string-interpolated SQL. |
| **Malicious / Invalid User Input** | Medium | Pure-Dart `ContactValidator` at both UI and Repository boundaries; strip control characters; length caps; UI uses `TextOverflow.ellipsis`, `maxLines`, and `Flexible`/`Expanded` to prevent layout/DoS overflows from long strings. |
| **Malformed / Unexpected API Responses** | Medium | Defensive DTO parsing with explicit type checks and safe defaults/skipping of corrupt items; validate `https://` scheme on `image` URLs; `users` JSON envelope checks (`limit`/`skip`/`total` bounds); map Dio/FormatException to typed `AppFailure`. |
| **Sensitive Info in Logs & Over-Collection** | Medium | Use `?select=firstName,lastName,email,phone,image,company,address` on DummyJSON requests and allowlist only needed DTO fields (never fetch/store `password`, `ssn`, `ein`, `bank`, `crypto`, `ip`, `macAddress`). Custom Dio logger logs method, path, status code, and latency **only in debug mode**, never PII bodies or emails/phones. |
| **Insecure Network Communication** | High | Enforce `https://dummyjson.com` base URL; reject non-HTTPS URLs; configure explicit `connectTimeout` (10s), `receiveTimeout` (15s), `sendTimeout` (10s); disable cleartext traffic in Android manifest (`usesCleartextTraffic="false"` — pending owner review in Phase 1). |
| **Race Conditions & Concurrent Sync** | High | `SyncEngine` single-flight mutex + re-run flag; atomic SQLite transactions for all `contacts` + `sync_queue` updates; per-contact `sequence_no` FIFO barrier; `CancelToken` + monotonic request ID for search. |
| **Data Corruption / Silent Data Loss** | High | Startup recovery of `in_flight` ops; coalescing only when op is `pending`/`failed` (never mutating `in_flight`); non-overwriting remote merge for locally modified/deleted rows; stop sync batch on network-down errors. |
| **Duplicate Form Submissions** | Medium | Controller `isSubmitting` guard + disabled button state + immediate pop after atomic local write. |
| **Connectivity Spoofing / False Online State** | Medium | `connectivity_plus` treated solely as a wakeup hint; network failures handled via Dio timeouts/exceptions and backoff. |
| **Dependency Vulnerabilities** | Low–Med | Minimal, reputable OSS dependencies only; pin compatible versions in `pubspec.yaml` + commit `pubspec.lock`; run `dart pub outdated` / review licenses. |

### 10.3 Database Encryption (SQLCipher) Evaluation
- **What SQLCipher offers:** AES-256 encryption of the SQLite database file on disk, protecting cached contact PII if an attacker extracts app data via root access, physical forensics, or adb/cloud backups.
- **Complexity & Risks:**
  1. Requires `sqlcipher_flutter_libs` (native C shared libraries per ABI), increasing APK size (~2–4 MB), build time, and risk of native linker/NDK incompatibilities on `android-36` and Windows unit test runners.
  2. Requires an encryption key stored via `flutter_secure_storage` (Android Keystore), introducing Keystore backup-restore invalidation edge cases, lock-screen state issues, and extra error-recovery paths.
  3. Data source (`dummyjson.com`) contains synthetic public mock data with no authentication tokens, passwords, or real PII (and we already exclude `password`/`ssn`/`bank`/`crypto` fields).
- **Decision:** **Do NOT implement SQLCipher** for this take-home assignment (explicitly aligns with "do not over-engineer" and avoids unverified native build complexity). Instead, apply data minimization + set `android:allowBackup="false"` in `AndroidManifest.xml` (in Phase 1, with owner approval) and document SQLCipher + Android Keystore as the recommended production hardening path for real CRM PII.

---

## 11. Testing Strategy

All tests must run with a single command: `flutter test` (or `flutter test --coverage`).

### 11.1 Unit Tests (`test/unit/`)
1. **`contact_validator_test.dart`:**
   - Valid inputs (international Unicode names, `+` country codes, formatted phones).
   - Rejections: empty/whitespace name, control characters, >100 char name, malformed emails, too-short/alpha phones, non-HTTPS avatar URLs, `LIKE` wildcard escaping (`%`, `_`, `\`).
2. **`contacts_dao_test.dart` (in-memory Drift `NativeDatabase.memory()`):**
   - CRUD + parameterized search escaping (`%`, `_`).
   - Remote upsert skips rows with `sync_status != 'synced'`, `is_deleted = 1`, or `has_local_override = 1`.
   - Partial unique index allows multiple `origin = 'local'` rows with `remote_id = 209` without constraint failure.
   - Coalescing in transactions: `CREATE → UPDATE`, `CREATE → DELETE`, `UPDATE → UPDATE`, `UPDATE → DELETE`, and non-mutation when `in_flight`.
3. **`contact_repository_impl_test.dart` (mocked RemoteDataSource via `mocktail`):**
   - Pagination tracks `remote_next_skip` independently of locally created contacts.
   - Pull-to-refresh preserves local pending edits and deleted tombstones.
   - Offline fallback: `fetchNextPage` / `searchRemoteAndCache` fail cleanly with typed `AppFailure` while local DB stream still returns cached/created contacts.
   - Stale search cancellation (`CancelToken` / ignored stale response).
4. **`sync_engine_test.dart` (mocked RemoteDataSource + Connectivity + injectable Clock):**
   - Happy path: flushes `CREATE`, `UPDATE`, `DELETE` in `sequence_no` order.
   - Exponential backoff math & cap (2s → 4s → 8s ... max 300s) + `next_retry_at` gating.
   - Network drop mid-sync stops remaining batch and preserves queue state.
   - App restart recovery resets `in_flight` → `pending` and completes sync.
   - Concurrency guard: concurrent `syncPendingOperations()` calls do not send duplicate HTTP requests.
   - Offline `CREATE → UPDATE → DELETE` scenario produces zero HTTP calls.

### 11.2 Widget Tests (`test/widget/`)
1. **`contacts_list_screen_test.dart`:**
   - Initial loading → loaded list → infinite-scroll loading footer.
   - Offline first-run empty state (friendly empty/offline UI, not crash or infinite spinner).
   - Error state with working Retry button.
   - Debounced search (350ms) triggers search once after typing stops, not per keystroke.
   - Very long names / small screen / `textScaler` `2.0` render without overflow errors.
2. **`contact_form_screen_test.dart`:**
   - Inline validation errors on invalid name/email/phone.
   - Double-tap Save submits only once.

### 11.3 Security Verification Plan
- Verify static analysis (`flutter analyze`) reports 0 warnings/errors.
- Verify no `http://` endpoints, hardcoded secrets, or PII in debug logs via test/code audit.
- Verify `LIKE` wildcard characters (`%`, `_`, `'`) in search do not match unrelated rows.
- Verify oversized inputs (>500 chars) are rejected at validator/repository boundaries and truncated safely in UI.

### 11.4 Target Coverage
- Domain + Data layers: **≥ 85% line coverage** (reported via `flutter test --coverage` + summary script/lcov check).

---

## 12. Dependency List with Justification

### Runtime Dependencies
| Package | Purpose | Justification |
|---------|---------|---------------|
| `flutter_riverpod` | State management & DI | Eliminates widget singletons, cleanly binds reactive Drift streams, supports test overrides. |
| `drift` | Type-safe SQLite ORM | Compile-time checked SQL, parameterized queries by default, reactive `watch()` streams, transactions. |
| `sqlite3_flutter_libs` | Native SQLite runtime | Ensures consistent modern SQLite binary on Android (and `sqlite3` support for tests). |
| `path_provider` + `path` | DB file location | Standard Flutter path resolution for persistent SQLite storage across restarts. |
| `dio` | HTTP client | Built-in timeouts, `CancelToken` for stale-search cancellation, typed `DioException` handling, interceptors. |
| `go_router` | Declarative routing | Deep-link/type-safe routes instead of ad-hoc `Navigator.push` strings. |
| `connectivity_plus` | Network interface events | Triggers automatic sync wakeup when connectivity returns. |
| `uuid` | Local ID generation | RFC 4122 UUID v4 for offline-created `local_id` and `op_id`. |
| `json_annotation` | JSON mapping annotations | Pairs with `json_serializable` for immutable API DTOs & sync payloads. |
| `equatable` | Value equality | Clean, zero-codegen equality on immutable domain entities for Riverpod rebuild optimization and tests. |

### Dev Dependencies
| Package | Purpose | Justification |
|---------|---------|---------------|
| `build_runner` | Codegen runner | Runs `drift_dev` and `json_serializable`. |
| `drift_dev` | Drift code generator | Generates type-safe tables, DAOs, and migrations. |
| `json_serializable` | JSON codegen | Generates safe `fromJson`/`toJson` for DTOs and queue payloads. |
| `mocktail` | Unit test mocking | Null-safe mocking without extra codegen. |
| `flutter_lints` | Static analysis | Enforces Flutter/Dart lint hygiene. |

*Explicitly excluded:* `cached_network_image` (unnecessary cache DB overhead; standard `Image.network` + initials fallback suffices), `freezed` (avoids redundant codegen when `json_serializable` + `equatable` covers DTOs/entities cleanly), `sqlcipher_flutter_libs` (not justified per Section 10.3).

---

## 13. Development Phases & Estimated Effort

Total estimated effort: **~11–13 hours** (aligned with the assignment's 10–14 hour budget).

| Phase | Scope | Key Deliverables | Est. Effort |
|-------|-------|------------------|-------------|
| **Phase 1** | Project Bootstrap & Foundation | `flutter create`, Git init, `pubspec.yaml`, folder structure, `app_failure.dart`, `dio_client.dart`, `go_router` skeleton, `flutter doctor --android-licenses` verification. | 1.0–1.5h |
| **Phase 2** | Domain Layer & Validation | Entities (`Contact`, `SyncOperation`), `ContactValidator`, repository interfaces, use cases + `contact_validator_test.dart`. | 1.5h |
| **Phase 3** | Local Database (Drift) | `contacts`, `sync_queue`, `sync_metadata` tables, DAOs, coalescing transactions, `LIKE` escaping + `contacts_dao_test.dart`. | 2.0–2.5h |
| **Phase 4** | Remote API & Repository | DummyJSON DTOs (`select` allowlist), `ContactsRemoteDataSource`, `ContactRepositoryImpl` (pagination, merge rules, stale-search cancel) + `contact_repository_impl_test.dart`. | 2.0h |
| **Phase 5** | Sync Engine & Connectivity | `SyncEngine` (mutex, startup `in_flight` recovery, backoff + jitter, error classification), `connectivity_plus` listener + `sync_engine_test.dart`. | 2.0h |
| **Phase 6** | Presentation UI & Edge Cases | List/Search/Detail/Form screens, debounced search, double-tap lock, optimistic delete + confirm dialog, responsive layouts + widget tests (`contacts_list_screen_test.dart`, `contact_form_screen_test.dart`). | 2.5–3.0h |
| **Phase 7** | Hardening, APK Build & README | `flutter analyze`, `flutter test --coverage`, `flutter build apk --debug`, Android emulator E2E verification (including offline→online), final `README.md`. | 1.0–1.5h |

---

## 14. Risks, Limitations & Unresolved Decisions

### 14.1 Technical Risks & Mitigations
1. **DummyJSON `PUT /users/209` or `DELETE /users/209` behavior for locally created contacts:**
   - DummyJSON `POST /users/add` returns simulated `id: 209`. We have not yet verified whether `PUT /users/209` or `DELETE /users/209` returns `200 OK` or `404 Not Found` (since server max user ID is `208`).
   - **Action in Phase 1/4:** Test `PUT /users/209` and `DELETE /users/209` early. If `404` is returned for simulated IDs (`> 208` or `origin == 'local'`), handle simulated local-origin update/delete either by marking local-origin synced items appropriately or documenting the server mock constraint cleanly.
2. **Android License Acceptance & Emulator Boot:**
   - `flutter doctor --android-licenses` must be accepted before building the debug APK; emulator `AlgoVerse_API36` has not been booted/tested yet.
3. **Windows Test Runner SQLite Native Library:**
   - Drift's `NativeDatabase.memory()` in `flutter test` on Windows requires `sqlite3.dll` resolution (either via `sqlite3_flutter_libs` or `sqlite3` dev lookup). Verified early in Phase 3.
4. **Background Sync When App Is Terminated:**
   - Without WorkManager/Android background services, sync runs automatically while the app is running (on connectivity return / resume) and immediately upon next app launch (surviving restarts via SQLite `sync_queue`). Using `workmanager` adds heavy platform setup and battery-optimization quirks; foreground/resume + startup flush satisfies the assignment cleanly without over-engineering.

### 14.2 Unresolved Decisions Requiring Owner Confirmation
1. **Android `AndroidManifest.xml` hardening (`android:allowBackup="false"`, `android:usesCleartextTraffic="false"`):** Confirm whether we should apply these two manifest flags in Phase 1 (recommended, minimal risk, directly supports security threat model).
2. **DummyJSON `has_local_override` behavior on Pull-to-Refresh:** Confirm our decision that pull-to-refresh preserves local edits and tombstones (`has_local_override = 1` / `is_deleted = 1`) rather than letting DummyJSON's non-persistent mock API revert user changes.
3. **Bonus Features:** Confirm we should defer all §6 bonus items (theme toggle, GitHub Actions CI, sort options, golden tests) until all must-have features, tests, and APK verification are 100% complete.

