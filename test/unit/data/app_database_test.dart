import 'dart:io';

import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late AppDatabase db;

  setUpAll(() {
    // Tests intentionally open isolated in-memory and reopened file instances.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  ContactsTableCompanion buildContactCompanion({
    required String localId,
    int? remoteId,
    String origin = 'local',
    String firstName = 'Alice',
    String lastName = 'Smith',
    String email = 'alice@example.com',
    String phone = '+1 555-0100',
    String syncStatus = 'pending',
    bool isDeleted = false,
    bool hasLocalOverride = false,
    int createdAt = 1000,
    int updatedAt = 1000,
  }) {
    return ContactsTableCompanion.insert(
      localId: localId,
      remoteId: Value(remoteId),
      origin: origin,
      firstName: firstName,
      lastName: Value(lastName),
      email: email,
      phone: phone,
      syncStatus: Value(syncStatus),
      isDeleted: Value(isDeleted),
      hasLocalOverride: Value(hasLocalOverride),
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  group('Database lifecycle, indexes & migrations', () {
    test(
      'opens in-memory database with foreign_keys enabled, indexes, and schemaVersion 1',
      () async {
        final fkResult = await db
            .customSelect('PRAGMA foreign_keys')
            .getSingle();
        final versionResult = await db
            .customSelect('PRAGMA user_version')
            .getSingle();
        final indexes = await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'idx_%'",
            )
            .get();

        expect(fkResult.read<int>('foreign_keys'), 1);
        expect(versionResult.read<int>('user_version'), 1);
        expect(db.schemaVersion, 1);
        expect(
          indexes.map((row) => row.read<String>('name')),
          containsAll([
            'idx_contacts_remote_id',
            'idx_contacts_active_sort',
            'idx_contacts_sync_status',
            'idx_sync_queue_ready',
            'idx_sync_queue_contact',
          ]),
        );
      },
    );

    test(
      'background isolate executor configures foreign_keys = ON at connection setup and enforces ON DELETE RESTRICT',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'contacts_bg_fk_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'bg_contacts.sqlite'));
        final bgDb = AppDatabase.forTesting(
          AppDatabase.openBackgroundExecutor(dbFile),
        );
        addTearDown(bgDb.close);

        final fkResult = await bgDb
            .customSelect('PRAGMA foreign_keys')
            .getSingle();
        expect(fkResult.read<int>('foreign_keys'), 1);

        await bgDb.contactsDao.insertOrReplaceContact(
          buildContactCompanion(localId: 'uuid-bg-1', firstName: 'Bg'),
        );
        await bgDb.syncQueueDao.enqueueOperation(
          opId: 'op-bg-1',
          contactLocalId: 'uuid-bg-1',
          operationType: 'CREATE',
          payloadJson: '{"firstName":"Bg"}',
          nextRetryAtMillis: 0,
          createdAtMillis: 1000,
        );

        await expectLater(
          bgDb.contactsDao.hardDeleteContact('uuid-bg-1'),
          throwsA(
            predicate<Object>(
              (error) =>
                  error.toString().contains('FOREIGN KEY constraint failed'),
            ),
          ),
        );
      },
    );

    test(
      'reopening file-backed database preserves existing data without reset',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'contacts_db_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'test_contacts.sqlite'));
        var firstDbClosed = false;
        final firstDb = AppDatabase.forTesting(NativeDatabase(dbFile));
        addTearDown(() async {
          if (!firstDbClosed) {
            firstDbClosed = true;
            await firstDb.close();
          }
        });

        await firstDb.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'uuid-persist-1',
            firstName: 'Persisted',
          ),
        );
        firstDbClosed = true;
        await firstDb.close();

        var reopenedDbClosed = false;
        final reopenedDb = AppDatabase.forTesting(NativeDatabase(dbFile));
        addTearDown(() async {
          if (!reopenedDbClosed) {
            reopenedDbClosed = true;
            await reopenedDb.close();
          }
        });

        final row = await reopenedDb.contactsDao.findByLocalId(
          'uuid-persist-1',
        );
        expect(row, isNotNull);
        expect(row!.firstName, 'Persisted');
        reopenedDbClosed = true;
        await reopenedDb.close();
      },
    );

    test(
      'migration strategy preserves data on non-downgrade upgrade and rejects downgrades',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(localId: 'pre-upgrade-1', firstName: 'KeepMe'),
        );

        final migrator = db.createMigrator();
        await db.migration.onUpgrade(migrator, 1, 1);

        final preserved = await db.contactsDao.findByLocalId('pre-upgrade-1');
        expect(preserved, isNotNull);
        expect(preserved!.firstName, 'KeepMe');

        await expectLater(
          db.migration.onUpgrade(migrator, 2, 1),
          throwsStateError,
        );
      },
    );
  });

  group('ContactsTable, SyncMetadata & ContactsDao', () {
    test(
      'inserts and retrieves contact by UUID primary key and nullable remoteId',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'uuid-1',
            remoteId: 42,
            origin: 'remote',
            firstName: 'Emily',
            lastName: 'Johnson',
            email: 'emily@example.com',
            syncStatus: 'synced',
          ),
        );

        final byLocal = await db.contactsDao.findByLocalId('uuid-1');
        final byRemote = await db.contactsDao.findByRemoteId(42);

        expect(byLocal, isNotNull);
        expect(byLocal!.localId, 'uuid-1');
        expect(byLocal.remoteId, 42);
        expect(byRemote?.localId, 'uuid-1');
      },
    );

    test('allows multiple contacts with null remoteId', () async {
      await db.contactsDao.insertOrReplaceContact(
        buildContactCompanion(
          localId: 'local-1',
          remoteId: null,
          firstName: 'One',
        ),
      );
      await db.contactsDao.insertOrReplaceContact(
        buildContactCompanion(
          localId: 'local-2',
          remoteId: null,
          firstName: 'Two',
        ),
      );

      final page = await db.contactsDao.getActiveContactsPage(
        limit: 10,
        offset: 0,
      );
      expect(page.map((e) => e.localId), containsAll(['local-1', 'local-2']));
    });

    test('enforces unique non-null remoteId constraint', () async {
      await db.contactsDao.insertOrReplaceContact(
        buildContactCompanion(
          localId: 'remote-a',
          remoteId: 7,
          origin: 'remote',
        ),
      );

      await expectLater(
        db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'remote-b',
            remoteId: 7,
            origin: 'remote',
          ),
        ),
        throwsA(isA<SqliteException>()),
      );
    });

    test(
      'updates contact fields and persists soft-delete tombstones',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(localId: 'uuid-edit', firstName: 'Before'),
        );

        final updatedRows = await db.contactsDao.updateContactFields(
          'uuid-edit',
          const ContactsTableCompanion(
            firstName: Value('After'),
            hasLocalOverride: Value(true),
            updatedAt: Value(2000),
          ),
        );
        expect(updatedRows, 1);

        final updated = await db.contactsDao.findByLocalId('uuid-edit');
        expect(updated!.firstName, 'After');
        expect(updated.hasLocalOverride, isTrue);

        await db.contactsDao.markSoftDeleted(
          'uuid-edit',
          updatedAtMillis: 3000,
          syncStatus: SyncStatus.pending.name,
        );

        final tombstoned = await db.contactsDao.findByLocalId('uuid-edit');
        expect(tombstoned!.isDeleted, isTrue);

        final active = await db.contactsDao.getActiveContactsPage(
          limit: 10,
          offset: 0,
        );
        expect(active, isEmpty);
      },
    );

    test(
      'searches locally by name/email and escapes SQL LIKE wildcards safely',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'u1',
            firstName: 'Emily',
            lastName: 'Stone',
            email: 'emily.stone@example.com',
          ),
        );
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'u2',
            firstName: '100% Real',
            lastName: 'User_Test',
            email: 'percent_user@example.com',
          ),
        );

        final byFullName = await db.contactsDao
            .watchActiveContacts(query: 'Emily Stone')
            .first;
        expect(byFullName.map((c) => c.localId), ['u1']);

        // '%' must match literal '%' only, not act as wildcard matching 'Emily'.
        final byPercent = await db.contactsDao
            .watchActiveContacts(query: '100%')
            .first;
        expect(byPercent.map((c) => c.localId), ['u2']);

        final byUnderscore = await db.contactsDao
            .watchActiveContacts(query: 'user_test')
            .first;
        expect(byUnderscore.map((c) => c.localId), ['u2']);
      },
    );

    test(
      'paginates active contacts deterministically by firstName, lastName, localId',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'c3',
            firstName: 'Charlie',
            lastName: 'Zed',
          ),
        );
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'c1',
            firstName: 'Alice',
            lastName: 'Beta',
          ),
        );
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'c2',
            firstName: 'Alice',
            lastName: 'Alpha',
          ),
        );
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'c4',
            firstName: 'Deleted',
            lastName: 'Person',
            isDeleted: true,
          ),
        );

        final page1 = await db.contactsDao.getActiveContactsPage(
          limit: 2,
          offset: 0,
        );
        final page2 = await db.contactsDao.getActiveContactsPage(
          limit: 2,
          offset: 2,
        );

        expect(page1.map((c) => c.localId), ['c2', 'c1']);
        expect(page2.map((c) => c.localId), ['c3']);
      },
    );

    test('persists and updates sync_metadata key-value pairs', () async {
      expect(await db.contactsDao.getMetadata('remote_next_skip'), isNull);

      await db.contactsDao.setMetadata('remote_next_skip', '20');
      expect(await db.contactsDao.getMetadata('remote_next_skip'), '20');

      await db.contactsDao.setMetadata('remote_next_skip', '40');
      expect(await db.contactsDao.getMetadata('remote_next_skip'), '40');
    });
  });

  group('SyncQueueTable, Foreign Keys & Transactions', () {
    test(
      'inserts sync operations with monotonic FIFO ordering and updates retry metadata',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(localId: 'contact-1'),
        );

        await db.syncQueueDao.enqueueOperation(
          opId: 'op-1',
          contactLocalId: 'contact-1',
          operationType: 'CREATE',
          payloadJson: '{"firstName":"Alice"}',
          nextRetryAtMillis: 1000,
          createdAtMillis: 1000,
        );
        await db.syncQueueDao.enqueueOperation(
          opId: 'op-2',
          contactLocalId: 'contact-1',
          operationType: 'UPDATE',
          payloadJson: '{"firstName":"Alice 2"}',
          nextRetryAtMillis: 5000,
          createdAtMillis: 1100,
        );

        final ordered = await db.syncQueueDao.getOperationsForContact(
          'contact-1',
        );
        expect(ordered.map((op) => op.opId), ['op-1', 'op-2']);
        expect(ordered[0].sequenceNo < ordered[1].sequenceNo, isTrue);

        final eligibleAt2000 = await db.syncQueueDao.getEligibleOperations(
          2000,
        );
        expect(eligibleAt2000.map((op) => op.opId), ['op-1']);

        await db.syncQueueDao.updateRetryMetadata(
          'op-1',
          status: SyncOpStatus.failed.name,
          retryCount: 2,
          nextRetryAtMillis: 9000,
          lastError: 'Temporary server error',
          updatedAtMillis: 2500,
        );

        final updatedOp = await db.syncQueueDao.findByOpId('op-1');
        expect(updatedOp!.status, SyncOpStatus.failed.name);
        expect(updatedOp.retryCount, 2);
        expect(updatedOp.nextRetryAt, 9000);
        expect(updatedOp.lastError, 'Temporary server error');
      },
    );

    test(
      'recovers interrupted in_flight queue and contact statuses atomically',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(localId: 'c-inflight', syncStatus: 'in_flight'),
        );
        await db.syncQueueDao.enqueueOperation(
          opId: 'op-inflight',
          contactLocalId: 'c-inflight',
          operationType: 'CREATE',
          payloadJson: '{}',
          status: 'in_flight',
          nextRetryAtMillis: 1000,
          createdAtMillis: 1000,
        );

        await db.syncQueueDao.recoverInterruptedInFlight(updatedAtMillis: 5000);

        final contact = await db.contactsDao.findByLocalId('c-inflight');
        final op = await db.syncQueueDao.findByOpId('op-inflight');
        expect(contact!.syncStatus, 'pending');
        expect(op!.status, 'pending');
        expect(op.updatedAt, 5000);
      },
    );

    test(
      'rejects orphan sync operations and prevents hard-deleting contact with pending delete op',
      () async {
        await expectLater(
          db.syncQueueDao.enqueueOperation(
            opId: 'orphan-op',
            contactLocalId: 'missing-contact',
            operationType: 'CREATE',
            payloadJson: '{}',
            nextRetryAtMillis: 1000,
            createdAtMillis: 1000,
          ),
          throwsA(isA<SqliteException>()),
        );

        await db.contactsDao.insertOrReplaceContact(
          buildContactCompanion(
            localId: 'c-del',
            remoteId: 10,
            origin: 'remote',
          ),
        );
        await db.contactsDao.markSoftDeleted('c-del', updatedAtMillis: 2000);
        await db.syncQueueDao.enqueueOperation(
          opId: 'del-op',
          contactLocalId: 'c-del',
          operationType: 'DELETE',
          payloadJson: '{}',
          nextRetryAtMillis: 2000,
          createdAtMillis: 2000,
        );

        await expectLater(
          db.contactsDao.hardDeleteContact('c-del'),
          throwsA(isA<SqliteException>()),
        );
        expect(await db.syncQueueDao.findByOpId('del-op'), isNotNull);

        await db.syncQueueDao.deleteOperation('del-op');
        expect(await db.contactsDao.hardDeleteContact('c-del'), 1);
      },
    );

    test(
      'rolls back entire transaction if an operation fails mid-transaction',
      () async {
        await expectLater(
          db.runInTransaction(() async {
            await db.contactsDao.insertOrReplaceContact(
              buildContactCompanion(localId: 'tx-contact'),
            );
            throw StateError('Simulated failure after contact insert');
          }),
          throwsStateError,
        );

        expect(await db.contactsDao.findByLocalId('tx-contact'), isNull);
      },
    );
  });
}
