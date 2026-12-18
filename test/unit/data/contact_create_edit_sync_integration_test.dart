import 'dart:async';
import 'dart:io';

import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/data/sync/sync_engine.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/usecases/save_contact_usecase.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockRemoteDataSource extends Mock implements ContactsRemoteDataSource {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

class _MutableClock implements Clock {
  _MutableClock(this.currentUtc);

  DateTime currentUtc;

  @override
  DateTime nowUtc() => currentUtc;
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const RemoteUserWritePayload(
        firstName: 'Fallback',
        lastName: '',
        email: 'fallback@example.com',
        phone: '+1 555-0100',
      ),
    );
  });

  late AppDatabase db;
  late _MockRemoteDataSource remote;
  late _MockConnectivityService connectivity;
  late _MutableClock clock;
  late ContactRepositoryImpl repository;
  late SaveContactUseCase saveUseCase;
  late SyncEngine syncEngine;
  var nextSeqId = 0;

  setUp(() {
    nextSeqId = 0;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    remote = _MockRemoteDataSource();
    connectivity = _MockConnectivityService();
    clock = _MutableClock(DateTime.utc(2026, 12, 17, 12, 0));

    when(
      () => connectivity.onConnectivityChanged,
    ).thenAnswer((_) => const Stream<bool>.empty());
    when(
      () => connectivity.hasNetworkTransport(),
    ).thenAnswer((_) async => false);

    repository = ContactRepositoryImpl(
      database: db,
      contactsDao: db.contactsDao,
      syncQueueDao: db.syncQueueDao,
      validator: const ContactValidator(),
      clock: clock,
      generateId: () => 'uuid-${++nextSeqId}',
      remoteDataSource: remote,
    );
    saveUseCase = SaveContactUseCase(repository, const ContactValidator());
    syncEngine = SyncEngine(
      database: db,
      contactsDao: db.contactsDao,
      syncQueueDao: db.syncQueueDao,
      remoteDataSource: remote,
      connectivityService: connectivity,
      clock: clock,
      jitterSecondsGenerator: () => 0,
    );
  });

  tearDown(() async {
    await syncEngine.dispose();
    await db.close();
  });

  group('Phase 7.5 offline create/edit & sync integration', () {
    test(
      'creates and edits offline without network, updates streams, preserves localId, and coalesces queue',
      () async {
        final listIterator = StreamIterator(repository.watchContacts());
        addTearDown(listIterator.cancel);

        final createResult = await saveUseCase.create(
          const ContactDraft(
            firstName: '  Ada ',
            lastName: 'Lovelace',
            email: 'ADA@example.com',
            phone: '+44 20 7946 0958',
            companyName: 'Analytical Engines',
          ),
        );

        final created = (createResult as Success<Contact>).value;
        expect(created.origin, ContactOrigin.local);
        expect(created.remoteId, isNull);
        expect(created.syncStatus, SyncStatus.pending);
        expect(created.hasLocalOverride, isTrue);

        final detailIterator = StreamIterator(
          repository.watchContactById(created.localId),
        );
        addTearDown(detailIterator.cancel);

        expect(await listIterator.moveNext(), isTrue);
        while (!listIterator.current.any((c) => c.localId == created.localId)) {
          expect(await listIterator.moveNext(), isTrue);
        }
        expect(await detailIterator.moveNext(), isTrue);
        expect(detailIterator.current?.firstName, 'Ada');

        // Edit offline twice before any sync runs -> coalesces into single CREATE op.
        clock.currentUtc = clock.currentUtc.add(const Duration(seconds: 5));
        final firstEdit = await saveUseCase.update(
          created.localId,
          const ContactDraft(
            firstName: 'Augusta Ada',
            lastName: 'King',
            email: 'ada@example.com',
            phone: '+44 20 7946 0958',
            companyName: 'Analytical Engines',
          ),
        );
        expect(firstEdit, isA<Success<Contact>>());

        clock.currentUtc = clock.currentUtc.add(const Duration(seconds: 5));
        final secondEdit = await saveUseCase.update(
          created.localId,
          const ContactDraft(
            firstName: 'Ada',
            lastName: 'Byron',
            email: 'ada.byron@example.com',
            phone: '+44 20 7946 0958',
            city: 'London',
          ),
        );
        final updated = (secondEdit as Success<Contact>).value;
        expect(updated.localId, created.localId);
        expect(updated.lastName, 'Byron');
        expect(updated.city, 'London');

        while (detailIterator.current?.lastName != 'Byron') {
          expect(await detailIterator.moveNext(), isTrue);
        }
        while (listIterator.current.single.email != 'ada.byron@example.com') {
          expect(await listIterator.moveNext(), isTrue);
        }

        final queueRows = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(queueRows, hasLength(1));
        expect(queueRows.single.operationType, 'CREATE');
        expect(queueRows.single.payloadJson, contains('Ada'));
        expect(queueRows.single.payloadJson, contains('Byron'));
      },
    );

    test(
      'preserves in-flight CREATE followed by edit ordering and completes without calling PUT on null remoteId',
      () async {
        final createResult = await saveUseCase.create(
          const ContactDraft(
            firstName: 'Grace',
            lastName: 'Hopper',
            email: 'grace@example.com',
            phone: '+1 555-0199',
          ),
        );
        final created = (createResult as Success<Contact>).value;

        when(
          () => connectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);

        final enteredCreate = Completer<void>();
        final remoteCreateGate = Completer<Result<RemoteCreateResult>>();
        when(() => remote.createUser(any())).thenAnswer((_) {
          if (!enteredCreate.isCompleted) {
            enteredCreate.complete();
          }
          return remoteCreateGate.future;
        });

        final syncFuture = syncEngine.syncPendingOperations();
        await enteredCreate.future;

        // Edit while CREATE is in-flight -> must append UPDATE behind CREATE.
        final editResult = await saveUseCase.update(
          created.localId,
          const ContactDraft(
            firstName: 'Rear Admiral Grace',
            lastName: 'Hopper',
            email: 'grace@example.com',
            phone: '+1 555-0199',
            jobTitle: 'Compiler Pioneer',
          ),
        );
        expect(editResult, isA<Success<Contact>>());

        final midOps = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(midOps.map((op) => op.operationType).toList(), [
          'CREATE',
          'UPDATE',
        ]);
        expect(midOps[0].sequenceNo, lessThan(midOps[1].sequenceNo));

        remoteCreateGate.complete(
          const Success(
            RemoteCreateResult(
              user: RemoteUserDto(
                id: 209,
                firstName: 'Grace',
                lastName: 'Hopper',
                email: 'grace@example.com',
                phone: '+1 555-0199',
              ),
              isSimulatedResponse: true,
            ),
          ),
        );

        final summary = await syncFuture;
        expect(summary.succeededCount, 2);
        expect(
          await db.syncQueueDao.getOperationsForContact(created.localId),
          isEmpty,
        );
        final finalContact = await db.contactsDao.findByLocalId(
          created.localId,
        );
        expect(finalContact?.firstName, 'Rear Admiral Grace');
        expect(finalContact?.remoteId, isNull);
        expect(finalContact?.syncStatus, 'local_only');
        verifyNever(
          () => remote.updateUser(
            remoteId: any(named: 'remoteId'),
            payload: any(named: 'payload'),
          ),
        );
      },
    );

    test(
      'preserves local edits on remote failure and protects hasLocalOverride across remote refresh',
      () async {
        when(() => remote.fetchUsers(limit: 20, skip: 0)).thenAnswer(
          (_) async => const Success(
            UsersPageDto(
              users: [
                RemoteUserDto(
                  id: 42,
                  firstName: 'Server',
                  lastName: 'Original',
                  email: 'server@example.com',
                  phone: '+1 555-0142',
                ),
              ],
              total: 1,
              skip: 0,
              limit: 20,
            ),
          ),
        );
        await repository.refreshFirstPage(limit: 20);
        final seeded = (await db.contactsDao.findByRemoteId(42))!;

        // Repeated offline edits coalesce to a single UPDATE.
        await saveUseCase.update(
          seeded.localId,
          const ContactDraft(
            firstName: 'Edited First',
            lastName: 'User',
            email: 'edited@example.com',
            phone: '+1 555-0142',
          ),
        );
        await saveUseCase.update(
          seeded.localId,
          const ContactDraft(
            firstName: 'Edited Final',
            lastName: 'User',
            email: 'edited.final@example.com',
            phone: '+1 555-0142',
          ),
        );
        final opsBeforeSync = await db.syncQueueDao.getOperationsForContact(
          seeded.localId,
        );
        expect(opsBeforeSync, hasLength(1));
        expect(opsBeforeSync.single.operationType, 'UPDATE');

        // Remote failure does NOT erase local edits.
        when(
          () => remote.updateUser(remoteId: 42, payload: any(named: 'payload')),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));
        final syncResult = await syncEngine.syncPendingOperations();
        expect(syncResult.abortedDueToNetwork, isTrue);

        final afterFailure = await db.contactsDao.findByLocalId(seeded.localId);
        expect(afterFailure?.firstName, 'Edited Final');
        expect(afterFailure?.hasLocalOverride, isTrue);

        // Subsequent remote refresh preserves local override.
        await repository.refreshFirstPage(limit: 20);
        final afterRefresh = await db.contactsDao.findByLocalId(seeded.localId);
        expect(afterRefresh?.firstName, 'Edited Final');
        expect(afterRefresh?.email, 'edited.final@example.com');
      },
    );

    test(
      'reactive streams derive Syncing while in-flight even after queued edit, Failed on error, Pending on restart recovery, and hide tombstones',
      () async {
        when(
          () => connectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);

        final created =
            (await saveUseCase.create(
                      const ContactDraft(
                        firstName: 'Status',
                        lastName: 'Flow',
                        email: 'status@example.com',
                        phone: '+1 555-0188',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final listIterator = StreamIterator(repository.watchContacts());
        addTearDown(listIterator.cancel);
        final detailIterator = StreamIterator(
          repository.watchContactById(created.localId),
        );
        addTearDown(detailIterator.cancel);

        expect(await listIterator.moveNext(), isTrue);
        expect(listIterator.current.single.syncStatus, SyncStatus.pending);
        expect(await detailIterator.moveNext(), isTrue);
        expect(detailIterator.current?.syncStatus, SyncStatus.pending);

        // Start CREATE -> enters in_flight.
        final enteredCreate = Completer<void>();
        final releaseCreate = Completer<Result<RemoteCreateResult>>();
        when(() => remote.createUser(any())).thenAnswer((_) {
          if (!enteredCreate.isCompleted) {
            enteredCreate.complete();
          }
          return releaseCreate.future;
        });

        final syncFuture = syncEngine.syncPendingOperations();
        await enteredCreate.future;

        while (listIterator.current.single.syncStatus != SyncStatus.inFlight) {
          expect(await listIterator.moveNext(), isTrue);
        }

        // Edit while CREATE is in_flight: contact row writes 'pending', but
        // queue-derived status MUST stay SyncStatus.inFlight because CREATE is still in_flight!
        await saveUseCase.update(
          created.localId,
          const ContactDraft(
            firstName: 'StatusEdited',
            lastName: 'Flow',
            email: 'status@example.com',
            phone: '+1 555-0188',
          ),
        );
        while (detailIterator.current?.firstName != 'StatusEdited') {
          expect(await detailIterator.moveNext(), isTrue);
        }
        expect(detailIterator.current?.syncStatus, SyncStatus.inFlight);

        // Fail CREATE transiently -> status transitions to SyncStatus.failed.
        releaseCreate.complete(
          const FailureResult(
            ServerFailure(
              userMessage: 'Temporary error',
              code: 'server_503',
              isRetryable: true,
            ),
          ),
        );
        await syncFuture;
        while (listIterator.current.single.syncStatus != SyncStatus.failed) {
          expect(await listIterator.moveNext(), isTrue);
        }

        // Retry -> succeeds -> SyncStatus.localOnly (no remaining ops).
        when(() => remote.createUser(any())).thenAnswer(
          (_) async => const Success(
            RemoteCreateResult(
              user: RemoteUserDto(
                id: 209,
                firstName: 'Status',
                lastName: 'Flow',
                email: 'status@example.com',
                phone: '+1 555-0188',
              ),
              isSimulatedResponse: true,
            ),
          ),
        );
        await syncEngine.retryContactSync(created.localId);
        while (listIterator.current.single.syncStatus != SyncStatus.localOnly) {
          expect(await listIterator.moveNext(), isTrue);
        }

        // Simulate restart recovery of an in_flight UPDATE on a remote contact.
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_99',
            remoteId: const Value(99),
            origin: 'remote',
            firstName: 'Remote',
            email: 'r99@example.com',
            phone: '+1 555-0199',
            syncStatus: const Value('in_flight'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );
        await db.syncQueueDao.enqueueOperation(
          opId: 'op-rec-99',
          contactLocalId: 'remote_99',
          operationType: 'UPDATE',
          payloadJson:
              '{"firstName":"Remote","lastName":"","email":"r99@example.com","phone":"+1 555-0199"}',
          nextRetryAtMillis: 0,
          createdAtMillis: 1000,
          status: 'in_flight',
        );
        await db.syncQueueDao.recoverInterruptedInFlight(updatedAtMillis: 2000);
        while (!listIterator.current.any(
          (c) => c.localId == 'remote_99' && c.syncStatus == SyncStatus.pending,
        )) {
          expect(await listIterator.moveNext(), isTrue);
        }

        // Delete remote_99 -> tombstoned and excluded from active list even with pending DELETE.
        await repository.deleteContact('remote_99');
        while (listIterator.current.any((c) => c.localId == 'remote_99')) {
          expect(await listIterator.moveNext(), isTrue);
        }
      },
    );

    test(
      'persists offline mutations, tombstones, and interrupted in_flight queue across file-backed DB recreation and drains per-contact FIFO on recovery',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'contacts_restart_integ_',
        );
        final dbFile = File('${tempDir.path}/contacts_test.sqlite');
        addTearDown(() async {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final remote = _MockRemoteDataSource();
        final connectivity = _MockConnectivityService();
        final connectivityController = StreamController<bool>.broadcast();
        var online = false;
        when(
          () => connectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => online);
        when(
          () => connectivity.onConnectivityChanged,
        ).thenAnswer((_) => connectivityController.stream);

        // Session 1: file-backed SQLite DB.
        final db1 = AppDatabase.forTesting(NativeDatabase(dbFile));
        var seq1 = 0;
        final repo1 = ContactRepositoryImpl(
          database: db1,
          contactsDao: db1.contactsDao,
          syncQueueDao: db1.syncQueueDao,
          validator: const ContactValidator(),
          clock: _MutableClock(DateTime.utc(2026, 12, 17, 10, 0)),
          generateId: () => 's1-id-${++seq1}',
          remoteDataSource: remote,
        );

        // 1. Seed a synced remote contact (id=77) and delete it offline (queued DELETE).
        await db1.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_77',
            remoteId: const Value(77),
            origin: 'remote',
            firstName: 'Archived',
            lastName: const Value('User'),
            email: 'archived@example.com',
            phone: '+1 555-0077',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );
        await repo1.deleteContact('remote_77');

        // 2. Create a contact offline, mark its CREATE in_flight, then enqueue a
        //    successor UPDATE on that SAME contact so both ops persist across restart.
        final created = await repo1.createContact(
          const ContactDraft(
            firstName: 'Persisted',
            lastName: 'Offline',
            email: 'persisted@example.com',
            phone: '+1 555-0088',
          ),
        );
        final createdId = (created as Success<Contact>).value.localId;
        final qBeforeClose = await db1.syncQueueDao.getOperationsForContact(
          createdId,
        );
        expect(qBeforeClose, hasLength(1));
        await db1.syncQueueDao.updateRetryMetadata(
          qBeforeClose.single.opId,
          status: 'in_flight',
          retryCount: 0,
          nextRetryAtMillis: 0,
          updatedAtMillis: 1500,
        );

        await repo1.updateContact(
          createdId,
          const ContactDraft(
            firstName: 'PersistedV2',
            lastName: 'Offline',
            email: 'persisted.v2@example.com',
            phone: '+1 555-0088',
          ),
        );
        final opsBeforeClose = await db1.syncQueueDao.getOperationsForContact(
          createdId,
        );
        expect(opsBeforeClose.map((o) => o.operationType), [
          'CREATE',
          'UPDATE',
        ]);

        await db1.close();

        // Session 2: reopen fresh AppDatabase, repository, and SyncEngine on same file.
        final db2 = AppDatabase.forTesting(NativeDatabase(dbFile));
        addTearDown(() async {
          await connectivityController.close();
          await db2.close();
        });

        var seq2 = 0;
        final repo2 = ContactRepositoryImpl(
          database: db2,
          contactsDao: db2.contactsDao,
          syncQueueDao: db2.syncQueueDao,
          validator: const ContactValidator(),
          clock: _MutableClock(DateTime.utc(2026, 12, 17, 11, 0)),
          generateId: () => 's2-id-${++seq2}',
          remoteDataSource: remote,
        );
        final engine2 = SyncEngine(
          database: db2,
          contactsDao: db2.contactsDao,
          syncQueueDao: db2.syncQueueDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: _MutableClock(DateTime.utc(2026, 12, 17, 11, 0)),
        );
        addTearDown(engine2.dispose);

        // Tombstone remains hidden; interrupted CREATE + successor UPDATE survive.
        final activeBeforeSync = await repo2.getLocalContactsPage(
          limit: 20,
          offset: 0,
        );
        final activeList = (activeBeforeSync as Success<List<Contact>>).value;
        expect(activeList.map((c) => c.localId), [createdId]);
        expect(activeList.single.syncStatus, SyncStatus.inFlight);

        final callLog = <String>[];
        when(() => remote.deleteUser(remoteId: 77)).thenAnswer((_) async {
          callLog.add('delete:77');
          return const Success(
            RemoteDeleteResult(
              remoteId: 77,
              isDeleted: true,
              deletedOn: '2026-12-17T11:00:00.000Z',
            ),
          );
        });
        when(() => remote.createUser(any())).thenAnswer((invocation) async {
          final payload =
              invocation.positionalArguments.single as RemoteUserWritePayload;
          callLog.add('create:${payload.firstName}');
          return Success(
            RemoteCreateResult(
              user: RemoteUserDto(
                id: 209,
                firstName: payload.firstName,
                lastName: payload.lastName,
                email: payload.email,
                phone: payload.phone,
              ),
              isSimulatedResponse: false,
            ),
          );
        });
        when(
          () =>
              remote.updateUser(remoteId: 209, payload: any(named: 'payload')),
        ).thenAnswer((invocation) async {
          final payload =
              invocation.namedArguments[#payload] as RemoteUserWritePayload;
          callLog.add('update:209:${payload.firstName}');
          return Success(
            RemoteUserDto(
              id: 209,
              firstName: payload.firstName,
              lastName: payload.lastName,
              email: payload.email,
              phone: payload.phone,
            ),
          );
        });
        when(
          () => remote.fetchUsers(
            limit: any(named: 'limit'),
            skip: any(named: 'skip'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => const Success(
            UsersPageDto(
              users: [
                RemoteUserDto(
                  id: 77,
                  firstName: 'Archived',
                  lastName: 'User',
                  email: 'archived@example.com',
                  phone: '+1 555-0077',
                ),
              ],
              total: 1,
              skip: 0,
              limit: 20,
            ),
          ),
        );

        online = true;
        final summary = await engine2.syncPendingOperations();
        expect(summary.attemptedCount, 3);
        expect(summary.succeededCount, 3);
        expect(summary.failedCount, 0);

        // Per-contact FIFO on createdId: CREATE precedes successor UPDATE on id=209.
        expect(callLog, [
          'delete:77',
          'create:Persisted',
          'update:209:PersistedV2',
        ]);

        // Refresh from remote after restart must NOT resurrect tombstoned id=77.
        final refreshRes = await repo2.refreshFirstPage(limit: 20);
        expect(refreshRes, isA<Success<PageFetchInfo>>());

        final activeAfter = await repo2.getLocalContactsPage(
          limit: 20,
          offset: 0,
        );
        final afterList = (activeAfter as Success<List<Contact>>).value;
        expect(afterList.map((c) => c.localId), [createdId]);
        expect(afterList.single.firstName, 'PersistedV2');
        expect(afterList.single.syncStatus, SyncStatus.localOnly);
      },
    );
  });
}
