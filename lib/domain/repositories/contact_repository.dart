import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';

/// Domain contract for reading and mutating contacts via the local source of truth.
abstract interface class ContactRepository {
  /// Reactive stream of active (non-deleted) contacts matching [query].
  Stream<List<Contact>> watchContacts({String query = ''});

  /// Reactive stream for a single contact detail view.
  Stream<Contact?> watchContactById(String localId);

  /// Reactive count of pending/in-flight/failed operations in the sync queue.
  Stream<int> watchPendingSyncCount();

  /// Reads a deterministic page of active (non-deleted) contacts from SQLite.
  Future<Result<List<Contact>>> getLocalContactsPage({
    required int limit,
    required int offset,
    String query = '',
  });

  /// Fetches the next remote page using persisted pagination metadata and merges into SQLite.
  Future<Result<PageFetchInfo>> fetchNextPage({int limit = 20});

  /// Re-syncs page 1 from the remote API without overwriting local overrides or tombstones.
  Future<Result<PageFetchInfo>> refreshFirstPage({int limit = 20});

  /// Queries remote search (cancelling any prior active search) and merges hits into SQLite.
  Future<Result<void>> searchRemoteAndCache(String query);

  /// Persists a validated contact locally and enqueues a CREATE operation atomically.
  Future<Result<Contact>> createContact(ContactDraft draft);

  /// Persists contact edits locally and coalesces/enqueues an UPDATE operation atomically.
  Future<Result<Contact>> updateContact(String localId, ContactDraft draft);

  /// Optimistically tombstones the contact locally and coalesces/enqueues DELETE atomically.
  Future<Result<void>> deleteContact(String localId);
}

/// Domain contract for processing the persistent offline synchronization queue.
abstract interface class SyncRepository {
  /// Recovers interrupted in-flight entries and flushes eligible queued operations.
  Future<SyncRunSummary> syncPendingOperations({bool ignoreBackoff = false});

  /// Resets retry backoff for [contactLocalId] and triggers a sync pass.
  Future<void> retryContactSync(String contactLocalId);
}
