import 'dart:async';
import 'dart:convert';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/daos/contacts_dao.dart';
import 'package:contacts_manager/data/local/daos/sync_queue_dao.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/usecases/load_contacts_page_usecase.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeClock implements Clock {
  _FakeClock(this._now);

  DateTime _now;

  @override
  DateTime nowUtc() => _now;

  void advance(Duration delta) {
    _now = _now.add(delta);
  }
}

class _ThrowingEnqueueSyncQueueDao extends SyncQueueDao {
  _ThrowingEnqueueSyncQueueDao(super.attachedDatabase);

  @override
  Future<SyncQueueRow> enqueueOperation({
    required String opId,
    required String contactLocalId,
    required String operationType,
    required String payloadJson,
    required int nextRetryAtMillis,
    required int createdAtMillis,
    String status = 'pending',
  }) {
    throw SqliteException(
      extendedResultCode: 1,
      message: 'Simulated queue insert failure',
    );
  }
}

class _FailingContactsDao extends ContactsDao {
  _FailingContactsDao(super.attachedDatabase);

  @override
  Future<List<ContactRow>> getActiveContactsPage({
    required int limit,
    required int offset,
    String query = '',
  }) {
    throw SqliteException(
      extendedResultCode: 14,
      message: 'Simulated sensitive db error path=/data/user/0/secret',
    );
  }

  @override
  Future<List<ContactWithQueueRows>> getActiveContactsPageWithQueue({
    required int limit,
    required int offset,
    String query = '',
  }) {
    throw SqliteException(
      extendedResultCode: 14,
      message: 'Simulated sensitive db error path=/data/user/0/secret',
    );
  }
}

void main() {
  late AppDatabase db;
  late _FakeClock clock;
  late int idCounter;
  late ContactRepositoryImpl repository;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    clock = _FakeClock(DateTime.utc(2026, 12, 17, 12, 0, 0));
    idCounter = 0;
    repository = ContactRepositoryImpl(
      database: db,
      contactsDao: db.contactsDao,
      syncQueueDao: db.syncQueueDao,
      validator: const ContactValidator(),
      clock: clock,
      generateId: () => 'uuid-${++idCounter}',
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('Create', () {
    test(
      'persists local contact with UUID identity and enqueues CREATE atomically',
      () async {
        final result = await repository.createContact(
          const ContactDraft(
            firstName: '  Alice  ',
            lastName: ' Cooper ',
            email: 'ALICE@Example.COM',
            phone: '+1 555-0101',
            companyName: 'Acme',
          ),
        );

        expect(result, isA<Success<Contact>>());
        final created = (result as Success<Contact>).value;
        expect(created.localId, 'uuid-1');
        expect(created.remoteId, isNull);
        expect(created.origin, ContactOrigin.local);
        expect(created.syncStatus, SyncStatus.pending);
        expect(created.hasLocalOverride, isTrue);
        expect(created.email, 'alice@example.com');

        final dbContact = await db.contactsDao.findByLocalId(created.localId);
        expect(dbContact, isNotNull);
        expect(dbContact!.firstName, 'Alice');

        final ops = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(ops, hasLength(1));
        expect(ops.single.operationType, 'CREATE');
        expect(ops.single.status, 'pending');
        final payload =
            jsonDecode(ops.single.payloadJson) as Map<String, dynamic>;
        expect(payload['firstName'], 'Alice');
        expect(payload['email'], 'alice@example.com');

        // Immediately visible to UI stream without any network request.
        final watched = await repository.watchContacts().first;
        expect(watched.map((c) => c.localId), [created.localId]);
        expect(await repository.watchPendingSyncCount().first, 1);
      },
    );

    test('rolls back contact creation if queue insertion fails', () async {
      final failingRepo = ContactRepositoryImpl(
        database: db,
        contactsDao: db.contactsDao,
        syncQueueDao: _ThrowingEnqueueSyncQueueDao(db),
        validator: const ContactValidator(),
        clock: clock,
        generateId: () => 'uuid-${++idCounter}',
      );

      final result = await failingRepo.createContact(
        const ContactDraft(
          firstName: 'Bob',
          email: 'bob@example.com',
          phone: '+1 555-0102',
        ),
      );

      expect(result, isA<FailureResult<Contact>>());
      expect((result as FailureResult<Contact>).failure, isA<StorageFailure>());
      expect(await db.contactsDao.findByLocalId('uuid-1'), isNull);
      expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
    });

    test(
      'rejects invalid draft at repository boundary without writing to SQLite',
      () async {
        final result = await repository.createContact(
          const ContactDraft(firstName: '   ', email: 'bad-email', phone: '12'),
        );

        expect(result, isA<FailureResult<Contact>>());
        expect(
          (result as FailureResult<Contact>).failure,
          isA<ValidationFailure>(),
        );
        expect(await repository.watchContacts().first, isEmpty);
        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
      },
    );
  });

  group('Edit & Coalescing', () {
    test(
      'edits synced remote contact, preserves UUID/remoteId/override, and enqueues UPDATE',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_1',
            remoteId: const Value(1),
            origin: 'remote',
            firstName: 'Emily',
            lastName: const Value('Johnson'),
            email: 'emily@example.com',
            phone: '+1 555-0100',
            syncStatus: const Value('synced'),
            hasLocalOverride: const Value(false),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        clock.advance(const Duration(minutes: 5));
        final result = await repository.updateContact(
          'remote_1',
          const ContactDraft(
            firstName: 'Emily',
            lastName: 'Updated',
            email: 'emily.updated@example.com',
            phone: '+1 555-0199',
          ),
        );

        expect(result, isA<Success<Contact>>());
        final updated = (result as Success<Contact>).value;
        expect(updated.localId, 'remote_1');
        expect(updated.remoteId, 1);
        expect(updated.origin, ContactOrigin.remote);
        expect(updated.hasLocalOverride, isTrue);
        expect(updated.syncStatus, SyncStatus.pending);
        expect(updated.lastName, 'Updated');

        final ops = await db.syncQueueDao.getOperationsForContact('remote_1');
        expect(ops, hasLength(1));
        expect(ops.single.operationType, 'UPDATE');
        final payload =
            jsonDecode(ops.single.payloadJson) as Map<String, dynamic>;
        expect(payload['lastName'], 'Updated');
      },
    );

    test(
      'coalesces edit into pending CREATE payload instead of adding redundant UPDATE',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Alice',
                        email: 'alice@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        clock.advance(const Duration(seconds: 30));
        final edited = await repository.updateContact(
          created.localId,
          const ContactDraft(
            firstName: 'Alice Revised',
            lastName: 'Cooper',
            email: 'alice.cooper@example.com',
            phone: '+1 555-0109',
          ),
        );

        expect(edited, isA<Success<Contact>>());
        final ops = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(ops, hasLength(1));
        expect(ops.single.operationType, 'CREATE');
        final payload =
            jsonDecode(ops.single.payloadJson) as Map<String, dynamic>;
        expect(payload['firstName'], 'Alice Revised');
        expect(payload['lastName'], 'Cooper');
        expect(payload['email'], 'alice.cooper@example.com');
      },
    );

    test(
      'coalesces repeated offline edits into a single pending UPDATE',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_5',
            remoteId: const Value(5),
            origin: 'remote',
            firstName: 'Initial',
            email: 'init@example.com',
            phone: '+1 555-0100',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'remote_5',
          const ContactDraft(
            firstName: 'Edit One',
            email: 'one@example.com',
            phone: '+1 555-0101',
          ),
        );
        clock.advance(const Duration(seconds: 10));
        await repository.updateContact(
          'remote_5',
          const ContactDraft(
            firstName: 'Edit Two',
            email: 'two@example.com',
            phone: '+1 555-0102',
          ),
        );

        final ops = await db.syncQueueDao.getOperationsForContact('remote_5');
        expect(ops, hasLength(1));
        expect(ops.single.operationType, 'UPDATE');
        final payload =
            jsonDecode(ops.single.payloadJson) as Map<String, dynamic>;
        expect(payload['firstName'], 'Edit Two');
        expect(payload['email'], 'two@example.com');
      },
    );

    test(
      'enqueues new UPDATE behind in_flight operation instead of mutating in_flight',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'InFlight',
                        email: 'inflight@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final createOp = (await db.syncQueueDao.getOperationsForContact(
          created.localId,
        )).single;
        await db.syncQueueDao.updateOperationStatus(
          createOp.opId,
          status: 'in_flight',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        await repository.updateContact(
          created.localId,
          const ContactDraft(
            firstName: 'Updated While InFlight',
            email: 'inflight@example.com',
            phone: '+1 555-0101',
          ),
        );

        final ops = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(ops, hasLength(2));
        expect(ops[0].operationType, 'CREATE');
        expect(ops[0].status, 'in_flight');
        expect(ops[1].operationType, 'UPDATE');
        expect(ops[1].status, 'pending');
      },
    );

    test(
      'returns ValidationFailure when updating a missing or deleted contact',
      () async {
        final result = await repository.updateContact(
          'non-existent-id',
          const ContactDraft(
            firstName: 'Ghost',
            email: 'ghost@example.com',
            phone: '+1 555-0100',
          ),
        );

        expect(result, isA<FailureResult<Contact>>());
        expect(
          (result as FailureResult<Contact>).failure,
          isA<ValidationFailure>(),
        );
      },
    );
  });

  group('Delete & Tombstones', () {
    test(
      'deletes unsynced local contact by cancelling pending CREATE cleanly',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'LocalOnly',
                        email: 'local@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        // Also edit once offline before deleting (create -> edit -> delete offline).
        await repository.updateContact(
          created.localId,
          const ContactDraft(
            firstName: 'LocalEdited',
            email: 'local@example.com',
            phone: '+1 555-0101',
          ),
        );

        final deleteResult = await repository.deleteContact(created.localId);
        expect(deleteResult, const Success<void>(null));

        expect(await db.contactsDao.findByLocalId(created.localId), isNull);
        expect(
          await db.syncQueueDao.getOperationsForContact(created.localId),
          isEmpty,
        );
        expect(await repository.watchPendingSyncCount().first, 0);
      },
    );

    test(
      'tombstones remote contact, drops pending UPDATE, and enqueues DELETE',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_10',
            remoteId: const Value(10),
            origin: 'remote',
            firstName: 'Remote',
            lastName: const Value('User'),
            email: 'remote@example.com',
            phone: '+1 555-0110',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'remote_10',
          const ContactDraft(
            firstName: 'Remote Edited',
            email: 'remote@example.com',
            phone: '+1 555-0110',
          ),
        );
        final deleteResult = await repository.deleteContact('remote_10');

        expect(deleteResult, const Success<void>(null));
        final row = await db.contactsDao.findByLocalId('remote_10');
        expect(row, isNotNull);
        expect(row!.isDeleted, isTrue);
        expect(row.hasLocalOverride, isTrue);
        expect(row.syncStatus, 'pending');

        // Excluded from ordinary watch and pagination queries.
        expect(await repository.watchContacts().first, isEmpty);
        expect(await repository.watchContactById('remote_10').first, isNull);

        final ops = await db.syncQueueDao.getOperationsForContact('remote_10');
        expect(ops, hasLength(1));
        expect(ops.single.operationType, 'DELETE');
        expect(ops.single.status, 'pending');
      },
    );

    test('rolls back delete tombstone if queue enqueue fails', () async {
      await db.contactsDao.insertOrReplaceContact(
        ContactsTableCompanion.insert(
          localId: 'remote_20',
          remoteId: const Value(20),
          origin: 'remote',
          firstName: 'Keep',
          email: 'keep@example.com',
          phone: '+1 555-0120',
          syncStatus: const Value('synced'),
          createdAt: 1000,
          updatedAt: 1000,
        ),
      );

      final updateResult = await repository.updateContact(
        'remote_20',
        const ContactDraft(
          firstName: 'KeepEdited',
          email: 'keep.edited@example.com',
          phone: '+1 555-0120',
        ),
      );
      expect(updateResult, isA<Success<Contact>>());

      final beforeOps = await db.syncQueueDao.getOperationsForContact(
        'remote_20',
      );
      expect(beforeOps, hasLength(1));
      final originalUpdateOp = beforeOps.single;
      expect(originalUpdateOp.operationType, 'UPDATE');
      expect(originalUpdateOp.status, 'pending');

      final failingRepo = ContactRepositoryImpl(
        database: db,
        contactsDao: db.contactsDao,
        syncQueueDao: _ThrowingEnqueueSyncQueueDao(db),
        validator: const ContactValidator(),
        clock: clock,
        generateId: () => 'uuid-${++idCounter}',
      );

      final result = await failingRepo.deleteContact('remote_20');

      expect(result, isA<FailureResult<void>>());
      expect((result as FailureResult<void>).failure, isA<StorageFailure>());
      final row = await db.contactsDao.findByLocalId('remote_20');
      expect(row!.isDeleted, isFalse);
      expect(row.syncStatus, 'pending');
      expect(row.firstName, 'KeepEdited');

      final afterOps = await db.syncQueueDao.getOperationsForContact(
        'remote_20',
      );
      expect(afterOps, hasLength(1));
      expect(afterOps.single.opId, originalUpdateOp.opId);
      expect(afterOps.single.operationType, 'UPDATE');
      expect(afterOps.single.payloadJson, originalUpdateOp.payloadJson);
      expect(afterOps.single.status, 'pending');
    });

    test('returns ValidationFailure when deleting missing contact', () async {
      final result = await repository.deleteContact('does-not-exist');
      expect(result, isA<FailureResult<void>>());
      expect((result as FailureResult<void>).failure, isA<ValidationFailure>());
    });
  });

  group('Watch, Local Pagination, Search & Error Handling', () {
    test(
      'watches, paginates deterministically, searches locally, and excludes deleted rows',
      () async {
        await repository.createContact(
          const ContactDraft(
            firstName: 'Zoe',
            lastName: 'Adams',
            email: 'zoe@example.com',
            phone: '+1 555-0101',
          ),
        );
        final bob =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Bob',
                        lastName: 'Miller',
                        email: 'bob@example.com',
                        phone: '+1 555-0102',
                      ),
                    )
                    as Success<Contact>)
                .value;
        await repository.createContact(
          const ContactDraft(
            firstName: 'Alice',
            lastName: 'Baker',
            email: 'alice@example.com',
            phone: '+1 555-0103',
          ),
        );

        // Tombstone a remote contact to ensure it stays excluded.
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_99',
            remoteId: const Value(99),
            origin: 'remote',
            firstName: 'Deleted',
            email: 'deleted@example.com',
            phone: '+1 555-0199',
            isDeleted: const Value(true),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        final allActive = await repository.watchContacts().first;
        expect(allActive.map((c) => c.firstName), ['Alice', 'Bob', 'Zoe']);

        final page1 =
            (await repository.getLocalContactsPage(limit: 2, offset: 0)
                    as Success<List<Contact>>)
                .value;
        final page2 =
            (await repository.getLocalContactsPage(limit: 2, offset: 2)
                    as Success<List<Contact>>)
                .value;
        expect(page1.map((c) => c.firstName), ['Alice', 'Bob']);
        expect(page2.map((c) => c.firstName), ['Zoe']);

        final searchBob = await repository
            .watchContacts(query: '  bob@example.com  ')
            .first;
        expect(searchBob.map((c) => c.localId), [bob.localId]);
      },
    );

    test(
      'maps storage errors to StorageFailure without leaking raw SQLite details',
      () async {
        final failingRepo = ContactRepositoryImpl(
          database: db,
          contactsDao: _FailingContactsDao(db),
          syncQueueDao: db.syncQueueDao,
          validator: const ContactValidator(),
          clock: clock,
          generateId: () => 'uuid-${++idCounter}',
        );

        final result = await failingRepo.getLocalContactsPage(
          limit: 10,
          offset: 0,
        );
        expect(result, isA<FailureResult<List<Contact>>>());
        final failure = (result as FailureResult<List<Contact>>).failure;
        expect(failure, isA<StorageFailure>());
        expect(failure.userMessage, isNot(contains('/data/user/0/secret')));
      },
    );

    test(
      'remote-only Phase 5 methods fail explicitly without returning fake empty success',
      () async {
        expect(await repository.fetchNextPage(), isA<FailureResult<dynamic>>());
        expect(
          await repository.refreshFirstPage(),
          isA<FailureResult<dynamic>>(),
        );
        expect(
          await repository.searchRemoteAndCache('alice'),
          isA<FailureResult<void>>(),
        );
      },
    );

    test('generates distinct RFC 4122 v4 UUIDs by default', () async {
      final uuidRepo = ContactRepositoryImpl(
        database: db,
        contactsDao: db.contactsDao,
        syncQueueDao: db.syncQueueDao,
        validator: const ContactValidator(),
        clock: clock,
      );

      final first =
          (await uuidRepo.createContact(
                    const ContactDraft(
                      firstName: 'First',
                      email: 'first@example.com',
                      phone: '+1 555-0101',
                    ),
                  )
                  as Success<Contact>)
              .value;
      final second =
          (await uuidRepo.createContact(
                    const ContactDraft(
                      firstName: 'Second',
                      email: 'second@example.com',
                      phone: '+1 555-0102',
                    ),
                  )
                  as Success<Contact>)
              .value;

      final uuidV4Pattern = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      expect(first.localId, matches(uuidV4Pattern));
      expect(second.localId, matches(uuidV4Pattern));
      expect(first.localId, isNot(second.localId));
    });
  });

  group('Phase 4.1 Regression Tests', () {
    test(
      'A: coalesces edit into failed CREATE while preserving retryCount, deadline, and failed status',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Initial',
                        email: 'init@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final createOp = (await db.syncQueueDao.getOperationsForContact(
          created.localId,
        )).single;
        final preservedDeadlineMillis = clock
            .nowUtc()
            .add(const Duration(minutes: 5))
            .millisecondsSinceEpoch;
        await db.syncQueueDao.updateRetryMetadata(
          createOp.opId,
          status: 'failed',
          retryCount: 3,
          nextRetryAtMillis: preservedDeadlineMillis,
          lastError: 'Temporary timeout',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        clock.advance(const Duration(minutes: 1));
        final editedResult = await repository.updateContact(
          created.localId,
          const ContactDraft(
            firstName: 'Recovered Name',
            email: 'recovered@example.com',
            phone: '+1 555-0199',
          ),
        );

        expect(
          (editedResult as Success<Contact>).value.syncStatus,
          SyncStatus.failed,
        );
        final ops = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(ops, hasLength(1));
        final coalesced = ops.single;
        expect(coalesced.opId, createOp.opId);
        expect(coalesced.sequenceNo, createOp.sequenceNo);
        expect(coalesced.operationType, 'CREATE');
        expect(coalesced.status, 'failed');
        expect(coalesced.retryCount, 3);
        expect(coalesced.lastError, 'Temporary timeout');
        expect(coalesced.nextRetryAt, preservedDeadlineMillis);
        final payload =
            jsonDecode(coalesced.payloadJson) as Map<String, dynamic>;
        expect(payload['firstName'], 'Recovered Name');
        expect(payload['email'], 'recovered@example.com');
      },
    );

    test(
      'B: coalesces edit into failed UPDATE while preserving retryCount, deadline, and failed status',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_failed_upd',
            remoteId: const Value(50),
            origin: 'remote',
            firstName: 'Original',
            email: 'orig@example.com',
            phone: '+1 555-0150',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'remote_failed_upd',
          const ContactDraft(
            firstName: 'First Edit',
            email: 'first@example.com',
            phone: '+1 555-0150',
          ),
        );
        final updateOp = (await db.syncQueueDao.getOperationsForContact(
          'remote_failed_upd',
        )).single;
        final preservedDeadlineMillis = clock
            .nowUtc()
            .add(const Duration(minutes: 2))
            .millisecondsSinceEpoch;
        await db.syncQueueDao.updateRetryMetadata(
          updateOp.opId,
          status: 'failed',
          retryCount: 2,
          nextRetryAtMillis: preservedDeadlineMillis,
          lastError: 'Server 503',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        clock.advance(const Duration(seconds: 45));
        final editedResult = await repository.updateContact(
          'remote_failed_upd',
          const ContactDraft(
            firstName: 'Second Edit',
            email: 'second@example.com',
            phone: '+1 555-0151',
          ),
        );

        expect(
          (editedResult as Success<Contact>).value.syncStatus,
          SyncStatus.failed,
        );
        final ops = await db.syncQueueDao.getOperationsForContact(
          'remote_failed_upd',
        );
        expect(ops, hasLength(1));
        final coalesced = ops.single;
        expect(coalesced.opId, updateOp.opId);
        expect(coalesced.sequenceNo, updateOp.sequenceNo);
        expect(coalesced.operationType, 'UPDATE');
        expect(coalesced.status, 'failed');
        expect(coalesced.retryCount, 2);
        expect(coalesced.lastError, 'Server 503');
        expect(coalesced.nextRetryAt, preservedDeadlineMillis);
        final payload =
            jsonDecode(coalesced.payloadJson) as Map<String, dynamic>;
        expect(payload['firstName'], 'Second Edit');
        expect(payload['email'], 'second@example.com');
      },
    );

    test(
      'C: removes obsolete pending UPDATE when coalescing into failed CREATE while isolating unrelated contacts and in_flight ops',
      () async {
        final c1 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Target',
                        email: 'target@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final unrelated =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Unrelated',
                        email: 'unrelated@example.com',
                        phone: '+1 555-0202',
                      ),
                    )
                    as Success<Contact>)
                .value;

        // Mark c1 CREATE in_flight, edit c1 (creates pending UPDATE), then fail CREATE.
        final c1Create = (await db.syncQueueDao.getOperationsForContact(
          c1.localId,
        )).single;
        await db.syncQueueDao.updateOperationStatus(
          c1Create.opId,
          status: 'in_flight',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        await repository.updateContact(
          c1.localId,
          const ContactDraft(
            firstName: 'Stale Intermediate',
            email: 'stale@example.com',
            phone: '+1 555-0101',
          ),
        );
        expect(
          await db.syncQueueDao.getOperationsForContact(c1.localId),
          hasLength(2),
        );

        final preservedDeadlineMillis = clock
            .nowUtc()
            .add(const Duration(seconds: 30))
            .millisecondsSinceEpoch;
        await db.syncQueueDao.updateRetryMetadata(
          c1Create.opId,
          status: 'failed',
          retryCount: 1,
          nextRetryAtMillis: preservedDeadlineMillis,
          lastError: 'Network dropped',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        // Edit c1 again -> must update CREATE with newest data, preserve retry state, and remove obsolete UPDATE.
        clock.advance(const Duration(seconds: 10));
        await repository.updateContact(
          c1.localId,
          const ContactDraft(
            firstName: 'Final Authoritative',
            email: 'final@example.com',
            phone: '+1 555-0199',
          ),
        );

        final c1Ops = await db.syncQueueDao.getOperationsForContact(c1.localId);
        expect(c1Ops, hasLength(1));
        expect(c1Ops.single.opId, c1Create.opId);
        expect(c1Ops.single.sequenceNo, c1Create.sequenceNo);
        expect(c1Ops.single.operationType, 'CREATE');
        expect(c1Ops.single.status, 'failed');
        expect(c1Ops.single.retryCount, 1);
        expect(c1Ops.single.nextRetryAt, preservedDeadlineMillis);
        expect(c1Ops.single.lastError, 'Network dropped');
        final payload =
            jsonDecode(c1Ops.single.payloadJson) as Map<String, dynamic>;
        expect(payload['firstName'], 'Final Authoritative');
        expect(payload['email'], 'final@example.com');

        // Unrelated contact's queue operation must remain intact.
        final unrelatedOps = await db.syncQueueDao.getOperationsForContact(
          unrelated.localId,
        );
        expect(unrelatedOps, hasLength(1));
        expect(unrelatedOps.single.operationType, 'CREATE');
        expect(unrelatedOps.single.status, 'pending');
      },
    );

    test(
      'D: in-flight CREATE followed by DELETE preserves CREATE, tombstones contact, and queues DELETE behind it',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'InFlightDelete',
                        email: 'ifd@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final createOp = (await db.syncQueueDao.getOperationsForContact(
          created.localId,
        )).single;
        await db.syncQueueDao.updateOperationStatus(
          createOp.opId,
          status: 'in_flight',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        final deleteResult = await repository.deleteContact(created.localId);
        expect(deleteResult, const Success<void>(null));

        final dbContact = await db.contactsDao.findByLocalId(created.localId);
        expect(dbContact, isNotNull);
        expect(dbContact!.isDeleted, isTrue);

        final ops = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(ops, hasLength(2));
        expect(ops[0].opId, createOp.opId);
        expect(ops[0].operationType, 'CREATE');
        expect(ops[0].status, 'in_flight');
        expect(ops[1].operationType, 'DELETE');
        expect(ops[1].status, 'pending');
        expect(ops[1].sequenceNo > ops[0].sequenceNo, isTrue);
      },
    );

    test(
      'E: deleting unsynced local contact with failed CREATE cleans queue and hard-deletes contact safely',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'FailedCreate',
                        email: 'failed@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final createOp = (await db.syncQueueDao.getOperationsForContact(
          created.localId,
        )).single;
        await db.syncQueueDao.updateRetryMetadata(
          createOp.opId,
          status: 'failed',
          retryCount: 4,
          nextRetryAtMillis: clock.nowUtc().millisecondsSinceEpoch + 10000,
          lastError: 'Server error',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        final result = await repository.deleteContact(created.localId);
        expect(result, const Success<void>(null));
        expect(await db.contactsDao.findByLocalId(created.localId), isNull);
        expect(
          await db.syncQueueDao.getOperationsForContact(created.localId),
          isEmpty,
        );
      },
    );

    test(
      'F: watchContactById emits initial contact, updated contact, then null on tombstone',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_stream_1',
            remoteId: const Value(77),
            origin: 'remote',
            firstName: 'Initial',
            email: 'stream@example.com',
            phone: '+1 555-0177',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        final iterator = StreamIterator(
          repository.watchContactById('remote_stream_1'),
        );
        addTearDown(iterator.cancel);

        expect(await iterator.moveNext(), isTrue);
        expect(iterator.current?.firstName, 'Initial');

        await repository.updateContact(
          'remote_stream_1',
          const ContactDraft(
            firstName: 'Updated',
            email: 'stream@example.com',
            phone: '+1 555-0177',
          ),
        );
        while (iterator.current?.firstName != 'Updated') {
          expect(await iterator.moveNext(), isTrue);
        }

        await repository.deleteContact('remote_stream_1');
        while (iterator.current != null) {
          expect(await iterator.moveNext(), isTrue);
        }
        expect(iterator.current, isNull);
      },
    );

    test(
      'G & Domain Pagination: resolves ContactRepository via Riverpod and paginates via LoadContactsPageUseCase',
      () async {
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWith((ref) {
              final testDb = AppDatabase.forTesting(NativeDatabase.memory());
              ref.onDispose(testDb.close);
              return testDb;
            }),
            clockProvider.overrideWithValue(clock),
          ],
        );
        addTearDown(container.dispose);

        final ContactRepository domainRepo = container.read(
          contactRepositoryProvider,
        );
        final pageUseCase = LoadContactsPageUseCase(domainRepo);

        await domainRepo.createContact(
          const ContactDraft(
            firstName: 'Charlie',
            email: 'charlie@example.com',
            phone: '+1 555-0103',
          ),
        );
        final alice =
            (await domainRepo.createContact(
                      const ContactDraft(
                        firstName: 'Alice',
                        email: 'alice@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        await domainRepo.createContact(
          const ContactDraft(
            firstName: 'Bob',
            email: 'bob@example.com',
            phone: '+1 555-0102',
          ),
        );

        final testDb = container.read(appDatabaseProvider);
        await testDb.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_tombstoned',
            remoteId: const Value(88),
            origin: 'remote',
            firstName: 'AaronDeleted',
            email: 'deleted@example.com',
            phone: '+1 555-0188',
            isDeleted: const Value(true),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        final page1 =
            (await pageUseCase.loadLocalPage(limit: 2, offset: 0)
                    as Success<List<Contact>>)
                .value;
        final page2 =
            (await pageUseCase.loadLocalPage(limit: 2, offset: 2)
                    as Success<List<Contact>>)
                .value;
        final filtered =
            (await pageUseCase.loadLocalPage(
                      limit: 10,
                      offset: 0,
                      query: 'alice',
                    )
                    as Success<List<Contact>>)
                .value;

        expect(page1.map((c) => c.firstName), ['Alice', 'Bob']);
        expect(page2.map((c) => c.firstName), ['Charlie']);
        expect(filtered.map((c) => c.localId), [alice.localId]);
      },
    );
  });
}
