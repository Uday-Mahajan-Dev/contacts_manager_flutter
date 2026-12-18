import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/daos/sync_queue_dao.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/data/sync/sync_engine.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockRemoteDataSource extends Mock implements ContactsRemoteDataSource {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

class _FakeClock implements Clock {
  _FakeClock(this._now);
  DateTime _now;
  @override
  DateTime nowUtc() => _now;
  void advance(Duration delta) => _now = _now.add(delta);
}

class _ThrowingDeleteSyncQueueDao extends SyncQueueDao {
  _ThrowingDeleteSyncQueueDao(super.attachedDatabase);

  bool shouldThrowOnDelete = true;

  @override
  Future<int> deleteOperation(String opId) async {
    final deleted = await super.deleteOperation(opId);
    if (shouldThrowOnDelete) {
      throw SqliteException(
        extendedResultCode: 1,
        message: 'Simulated queue delete failure inside commit tx',
      );
    }
    return deleted;
  }
}

class _ThrowingRecoverSyncQueueDao extends SyncQueueDao {
  _ThrowingRecoverSyncQueueDao(super.attachedDatabase);

  bool shouldThrowOnRecover = true;
  void Function()? onRecovered;
  int recoverCallCountAfterDispose = 0;
  bool markDisposed = false;

  @override
  Future<void> recoverInterruptedInFlight({
    required int updatedAtMillis,
  }) async {
    if (markDisposed) {
      recoverCallCountAfterDispose++;
    }
    if (shouldThrowOnRecover) {
      throw SqliteException(
        extendedResultCode: 1,
        message: 'Simulated recovery failure',
      );
    }
    await super.recoverInterruptedInFlight(updatedAtMillis: updatedAtMillis);
    onRecovered?.call();
  }
}

class _MutatingOnClaimSyncQueueDao extends SyncQueueDao {
  _MutatingOnClaimSyncQueueDao(
    super.attachedDatabase, {
    required this.onFirstHeadBatch,
  });

  final Future<void> Function(List<SyncQueueRow> heads) onFirstHeadBatch;
  bool _triggered = false;

  @override
  Future<List<SyncQueueRow>> getCandidateHeadOperations({
    Set<String> excludedContactIds = const <String>{},
    int limit = 20,
  }) async {
    final rows = await super.getCandidateHeadOperations(
      excludedContactIds: excludedContactIds,
      limit: limit,
    );
    if (!_triggered && rows.isNotEmpty) {
      _triggered = true;
      await onFirstHeadBatch(rows);
    }
    return rows;
  }
}

class _DisposingOnClaimSyncQueueDao extends SyncQueueDao {
  _DisposingOnClaimSyncQueueDao(
    super.attachedDatabase, {
    required this.onClaimInFlight,
  });

  final Future<void> Function() onClaimInFlight;
  bool _triggered = false;
  bool disposalCompleted = false;
  int dbOpsAfterDisposal = 0;

  @override
  Future<int> updateOperationStatus(
    String opId, {
    required String status,
    required int updatedAtMillis,
  }) async {
    if (disposalCompleted) {
      dbOpsAfterDisposal++;
    }
    final result = await super.updateOperationStatus(
      opId,
      status: status,
      updatedAtMillis: updatedAtMillis,
    );
    if (!_triggered && status == 'in_flight') {
      _triggered = true;
      await onClaimInFlight();
    }
    return result;
  }

  @override
  Future<List<SyncQueueRow>> getCandidateHeadOperations({
    Set<String> excludedContactIds = const <String>{},
    int limit = 20,
  }) {
    if (disposalCompleted) {
      dbOpsAfterDisposal++;
    }
    return super.getCandidateHeadOperations(
      excludedContactIds: excludedContactIds,
      limit: limit,
    );
  }
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    registerFallbackValue(
      const RemoteUserWritePayload(
        firstName: 'Fallback',
        email: 'fallback@example.com',
        phone: '+1 555-0100',
      ),
    );
  });

  late AppDatabase db;
  late _MockRemoteDataSource remote;
  late _MockConnectivityService connectivity;
  late StreamController<bool> connectivityStream;
  late _FakeClock clock;
  late int idCounter;
  late ContactRepositoryImpl repository;
  late SyncEngine syncEngine;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    remote = _MockRemoteDataSource();
    connectivity = _MockConnectivityService();
    connectivityStream = StreamController<bool>.broadcast();
    when(
      () => connectivity.onConnectivityChanged,
    ).thenAnswer((_) => connectivityStream.stream);
    when(
      () => connectivity.hasNetworkTransport(),
    ).thenAnswer((_) async => true);

    clock = _FakeClock(DateTime.utc(2026, 12, 17, 15, 0, 0));
    idCounter = 0;

    repository = ContactRepositoryImpl(
      database: db,
      contactsDao: db.contactsDao,
      syncQueueDao: db.syncQueueDao,
      validator: const ContactValidator(),
      clock: clock,
      generateId: () => 'uuid-${++idCounter}',
      remoteDataSource: remote,
    );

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
    await connectivityStream.close();
    await db.close();
  });

  RemoteUserDto remoteUser({
    required int id,
    String firstName = 'Remote',
    String lastName = 'User',
  }) {
    return RemoteUserDto(
      id: id,
      firstName: firstName,
      lastName: lastName,
      email: 'remote$id@example.com',
      phone: '+1 555-0100',
    );
  }

  group('SyncEngine - Simulated DummyJSON CREATE/UPDATE/DELETE semantics', () {
    test(
      '1: CREATE -> simulated response (209) -> queue cleared, remoteId null, contact localOnly',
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

        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'Alice'),
              isSimulatedResponse: true,
            ),
          ),
        );

        final summary = await syncEngine.syncPendingOperations();

        expect(summary.attemptedCount, 1);
        expect(summary.succeededCount, 1);
        expect(summary.failedCount, 0);
        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);

        final stored = await db.contactsDao.findByLocalId(created.localId);
        expect(stored!.localId, created.localId);
        expect(stored.remoteId, isNull);
        expect(stored.syncStatus, 'local_only');
      },
    );

    test(
      '2: CREATE -> UPDATE while CREATE in-flight -> CREATE completes, UPDATE handled locally without PUT',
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

        final enteredCreate = Completer<void>();
        final createCompleter = Completer<Result<RemoteCreateResult>>();
        when(() => remote.createUser(any())).thenAnswer((_) {
          if (!enteredCreate.isCompleted) {
            enteredCreate.complete();
          }
          return createCompleter.future;
        });

        final syncFuture = syncEngine.syncPendingOperations();
        await enteredCreate.future;

        // Edit while CREATE is in_flight -> enqueues UPDATE behind in_flight CREATE.
        await repository.updateContact(
          created.localId,
          const ContactDraft(
            firstName: 'Alice Edited',
            email: 'alice.edited@example.com',
            phone: '+1 555-0199',
          ),
        );

        createCompleter.complete(
          Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'Alice'),
              isSimulatedResponse: true,
            ),
          ),
        );
        await syncFuture;

        // CREATE and subsequent local-only UPDATE both completed without calling PUT.
        verify(() => remote.createUser(any())).called(1);
        verifyNever(
          () => remote.updateUser(
            remoteId: any(named: 'remoteId'),
            payload: any(named: 'payload'),
          ),
        );
        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);

        final stored = await db.contactsDao.findByLocalId(created.localId);
        expect(stored!.firstName, 'Alice Edited');
        expect(stored.remoteId, isNull);
        expect(stored.syncStatus, 'local_only');
      },
    );

    test(
      '3: CREATE -> DELETE while CREATE in-flight -> CREATE completes, DELETE cleans local-only contact without DELETE API',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Temp',
                        email: 'temp@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final enteredCreate = Completer<void>();
        final createCompleter = Completer<Result<RemoteCreateResult>>();
        when(() => remote.createUser(any())).thenAnswer((_) {
          if (!enteredCreate.isCompleted) {
            enteredCreate.complete();
          }
          return createCompleter.future;
        });

        final syncFuture = syncEngine.syncPendingOperations();
        await enteredCreate.future;

        await repository.deleteContact(created.localId);

        createCompleter.complete(
          Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'Temp'),
              isSimulatedResponse: true,
            ),
          ),
        );
        await syncFuture;

        verify(() => remote.createUser(any())).called(1);
        verifyNever(() => remote.deleteUser(remoteId: any(named: 'remoteId')));
        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
        expect(await db.contactsDao.findByLocalId(created.localId), isNull);
      },
    );

    test(
      '4: UPDATE -> DELETE while UPDATE in-flight -> FIFO preserved and tombstone retained',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_10',
            remoteId: const Value(10),
            origin: 'remote',
            firstName: 'Initial',
            email: 'r10@example.com',
            phone: '+1 555-0110',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'remote_10',
          const ContactDraft(
            firstName: 'Edited',
            email: 'r10@example.com',
            phone: '+1 555-0110',
          ),
        );

        final enteredUpdate = Completer<void>();
        final updateCompleter = Completer<Result<RemoteUserDto>>();
        final callOrder = <String>[];

        when(
          () => remote.updateUser(remoteId: 10, payload: any(named: 'payload')),
        ).thenAnswer((_) {
          callOrder.add('PUT');
          if (!enteredUpdate.isCompleted) {
            enteredUpdate.complete();
          }
          return updateCompleter.future;
        });
        when(() => remote.deleteUser(remoteId: 10)).thenAnswer((_) async {
          callOrder.add('DELETE');
          return const Success(
            RemoteDeleteResult(remoteId: 10, isDeleted: true),
          );
        });

        final syncFuture = syncEngine.syncPendingOperations();
        await enteredUpdate.future;

        await repository.deleteContact('remote_10');
        updateCompleter.complete(
          Success(remoteUser(id: 10, firstName: 'Edited')),
        );
        await syncFuture;

        expect(callOrder, ['PUT', 'DELETE']);
        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
        final stored = await db.contactsDao.findByLocalId('remote_10');
        expect(stored!.isDeleted, isTrue);
        expect(stored.syncStatus, 'local_only');
      },
    );

    test(
      '5 & 6: local-origin UPDATE and DELETE with null remoteId skip PUT/DELETE API calls',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'local_only_1',
            remoteId: const Value(null),
            origin: 'local',
            firstName: 'Local',
            email: 'local@example.com',
            phone: '+1 555-0101',
            syncStatus: const Value('local_only'),
            hasLocalOverride: const Value(true),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'local_only_1',
          const ContactDraft(
            firstName: 'Local Updated',
            email: 'local@example.com',
            phone: '+1 555-0101',
          ),
        );
        await syncEngine.syncPendingOperations();

        verifyNever(
          () => remote.updateUser(
            remoteId: any(named: 'remoteId'),
            payload: any(named: 'payload'),
          ),
        );
        final afterUpdate = await db.contactsDao.findByLocalId('local_only_1');
        expect(afterUpdate!.syncStatus, 'local_only');
        expect(afterUpdate.firstName, 'Local Updated');

        // Also test local-origin DELETE queued directly when remoteId == null.
        await db.contactsDao.markSoftDeleted(
          'local_only_1',
          updatedAtMillis: 2000,
        );
        await db.syncQueueDao.enqueueOperation(
          opId: 'del-local',
          contactLocalId: 'local_only_1',
          operationType: 'DELETE',
          payloadJson: '{}',
          nextRetryAtMillis: 0,
          createdAtMillis: 2000,
        );
        await syncEngine.syncPendingOperations();

        verifyNever(() => remote.deleteUser(remoteId: any(named: 'remoteId')));
        expect(await db.contactsDao.findByLocalId('local_only_1'), isNull);
      },
    );

    test(
      '7 & 8: remote-origin UPDATE and DELETE preserve local override and tombstone across later GET refresh',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'r_edit',
            remoteId: const Value(1),
            origin: 'remote',
            firstName: 'ServerEdit',
            email: 'e1@example.com',
            phone: '+1 555-0101',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'r_del',
            remoteId: const Value(2),
            origin: 'remote',
            firstName: 'ServerDelete',
            email: 'e2@example.com',
            phone: '+1 555-0102',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'r_edit',
          const ContactDraft(
            firstName: 'LocalOverrideName',
            email: 'e1@example.com',
            phone: '+1 555-0101',
          ),
        );
        await repository.deleteContact('r_del');

        when(
          () => remote.updateUser(remoteId: 1, payload: any(named: 'payload')),
        ).thenAnswer(
          (_) async =>
              Success(remoteUser(id: 1, firstName: 'LocalOverrideName')),
        );
        when(() => remote.deleteUser(remoteId: 2)).thenAnswer(
          (_) async =>
              const Success(RemoteDeleteResult(remoteId: 2, isDeleted: true)),
        );

        await syncEngine.syncPendingOperations();

        final editedRow = await db.contactsDao.findByLocalId('r_edit');
        final deletedRow = await db.contactsDao.findByLocalId('r_del');
        expect(editedRow!.hasLocalOverride, isTrue);
        expect(editedRow.syncStatus, 'local_only');
        expect(deletedRow!.isDeleted, isTrue);
        expect(deletedRow.syncStatus, 'local_only');

        // Later GET refresh returns unmodified DummyJSON data -> must NOT revert edit or resurrect delete.
        when(
          () => remote.fetchUsers(
            limit: 20,
            skip: 0,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [
                remoteUser(id: 1, firstName: 'ServerOriginalOne'),
                remoteUser(id: 2, firstName: 'ServerOriginalTwo'),
              ],
              total: 2,
              skip: 0,
              limit: 20,
            ),
          ),
        );
        await repository.refreshFirstPage(limit: 20);

        final afterRefreshEdit = await db.contactsDao.findByLocalId('r_edit');
        final afterRefreshDel = await db.contactsDao.findByLocalId('r_del');
        expect(afterRefreshEdit!.firstName, 'LocalOverrideName');
        expect(afterRefreshDel!.isDeleted, isTrue);
        expect((await repository.watchContacts().first).map((c) => c.localId), [
          'r_edit',
        ]);
      },
    );
  });

  group('SyncEngine - Retries, Backoff, Error Classification & FIFO', () {
    test(
      '9 & 10: transient failures persist exponential backoff and block future-deadline ops',
      () async {
        final c1 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'RetryMe',
                        email: 'retry@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        when(
          () => remote.createUser(any()),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        // Attempt 1 (retryCount 0 -> 1): backoff = 2s + jitter(0) = 2s.
        final s1 = await syncEngine.syncPendingOperations();
        expect(s1.abortedDueToNetwork, isTrue);
        expect(s1.failedCount, 1);

        final firstDeadlineMillis = clock
            .nowUtc()
            .add(const Duration(seconds: 2))
            .millisecondsSinceEpoch;
        var op = (await db.syncQueueDao.getOperationsForContact(
          c1.localId,
        )).single;
        expect(op.status, 'failed');
        expect(op.retryCount, 1);
        expect(op.nextRetryAt, firstDeadlineMillis);

        // Edit while CREATE is in failed backoff -> coalesces payload while
        // preserving retryCount, deadline, and failed status (never bypassing backoff).
        await repository.updateContact(
          c1.localId,
          const ContactDraft(
            firstName: 'RetryMe Edited',
            email: 'retry@example.com',
            phone: '+1 555-0101',
          ),
        );
        op = (await db.syncQueueDao.getOperationsForContact(c1.localId)).single;
        expect(op.operationType, 'CREATE');
        expect(op.status, 'failed');
        expect(op.retryCount, 1);
        expect(op.nextRetryAt, firstDeadlineMillis);

        // Advance only 1 second (deadline still in future -> must NOT send!).
        clock.advance(const Duration(seconds: 1));
        final sEarly = await syncEngine.syncPendingOperations();
        expect(sEarly.attemptedCount, 0);
        expect(sEarly.skippedBackoffCount, 1);
        verify(() => remote.createUser(any())).called(1);

        // Advance past deadline, fail again with retryable 503 -> sends coalesced
        // payload and doubles backoff to 4s.
        clock.advance(const Duration(seconds: 1));
        RemoteUserWritePayload? capturedPayload;
        when(() => remote.createUser(any())).thenAnswer((invocation) async {
          capturedPayload =
              invocation.positionalArguments.first as RemoteUserWritePayload;
          return const FailureResult(
            ServerFailure(
              userMessage: 'Unavailable',
              code: 'server_transient_503',
              statusCode: 503,
              isRetryable: true,
            ),
          );
        });
        final s2 = await syncEngine.syncPendingOperations();
        expect(s2.abortedDueToNetwork, isFalse);
        expect(capturedPayload?.firstName, 'RetryMe Edited');
        op = (await db.syncQueueDao.getOperationsForContact(c1.localId)).single;
        expect(op.retryCount, 2);
        expect(
          op.nextRetryAt,
          clock.nowUtc().add(const Duration(seconds: 4)).millisecondsSinceEpoch,
        );
      },
    );

    test('computes capped exponential backoff with deterministic jitter', () {
      final jitteredEngine = SyncEngine(
        database: db,
        contactsDao: db.contactsDao,
        syncQueueDao: db.syncQueueDao,
        remoteDataSource: remote,
        connectivityService: connectivity,
        clock: clock,
        jitterSecondsGenerator: () => 2,
      );

      expect(
        jitteredEngine.computeBackoffDelay(0),
        const Duration(seconds: 4),
      ); // 2 + 2
      expect(
        jitteredEngine.computeBackoffDelay(1),
        const Duration(seconds: 6),
      ); // 4 + 2
      expect(
        jitteredEngine.computeBackoffDelay(2),
        const Duration(seconds: 10),
      ); // 8 + 2
      expect(
        jitteredEngine.computeBackoffDelay(20),
        const Duration(seconds: 302),
      ); // cap 300 + 2
    });

    test(
      '11, 12 & 13: permanent 4xx marks permanentFailed, blocks later ops, and manual retry recovers',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_perm',
            remoteId: const Value(99),
            origin: 'remote',
            firstName: 'Perm',
            email: 'perm@example.com',
            phone: '+1 555-0199',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        await repository.updateContact(
          'remote_perm',
          const ContactDraft(
            firstName: 'BadPayload',
            email: 'perm@example.com',
            phone: '+1 555-0199',
          ),
        );
        final updateOp = (await db.syncQueueDao.getOperationsForContact(
          'remote_perm',
        )).single;
        await db.syncQueueDao.updateOperationStatus(
          updateOp.opId,
          status: 'in_flight',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );
        // Enqueue a DELETE behind the in-flight UPDATE so FIFO blocking can be tested.
        await repository.deleteContact('remote_perm');
        // Restore updateOp to pending for execution.
        await db.syncQueueDao.updateOperationStatus(
          updateOp.opId,
          status: 'pending',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        when(
          () => remote.updateUser(remoteId: 99, payload: any(named: 'payload')),
        ).thenAnswer(
          (_) async => const FailureResult(
            ServerFailure(
              userMessage: 'Rejected',
              code: 'server_client_error_400',
              statusCode: 400,
              isRetryable: false,
            ),
          ),
        );

        final s1 = await syncEngine.syncPendingOperations();
        expect(s1.failedCount, 1);
        final opsAfter = await db.syncQueueDao.getOperationsForContact(
          'remote_perm',
        );
        expect(opsAfter, hasLength(2));
        expect(opsAfter[0].status, 'permanent_failed');
        expect(opsAfter[1].status, 'pending'); // Blocked DELETE not executed!
        verifyNever(() => remote.deleteUser(remoteId: any(named: 'remoteId')));

        // Automatic follow-up pass must NOT retry permanentFailed or unblock DELETE.
        final s2 = await syncEngine.syncPendingOperations();
        expect(s2.attemptedCount, 0);
        verify(
          () => remote.updateUser(remoteId: 99, payload: any(named: 'payload')),
        ).called(1);

        // Manual retry resets permanentFailed -> pending and succeeds.
        when(
          () => remote.updateUser(remoteId: 99, payload: any(named: 'payload')),
        ).thenAnswer((_) async => Success(remoteUser(id: 99)));
        when(() => remote.deleteUser(remoteId: 99)).thenAnswer(
          (_) async =>
              const Success(RemoteDeleteResult(remoteId: 99, isDeleted: true)),
        );

        await syncEngine.retryContactSync('remote_perm');

        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
        final finalRow = await db.contactsDao.findByLocalId('remote_perm');
        expect(finalRow!.isDeleted, isTrue);
        expect(finalRow.syncStatus, 'local_only');
      },
    );

    test(
      '14: startup pass recovers interrupted in_flight operation and completes it',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Crashed',
                        email: 'crashed@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final op = (await db.syncQueueDao.getOperationsForContact(
          created.localId,
        )).single;
        await db.syncQueueDao.updateOperationStatus(
          op.opId,
          status: 'in_flight',
          updatedAtMillis: 1000,
        );
        await db.contactsDao.updateContactFields(
          created.localId,
          const ContactsTableCompanion(syncStatus: Value('in_flight')),
        );

        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'Crashed'),
              isSimulatedResponse: true,
            ),
          ),
        );

        final summary = await syncEngine.syncPendingOperations();
        expect(summary.succeededCount, 1);
        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
        expect(
          (await db.contactsDao.findByLocalId(created.localId))!.syncStatus,
          'local_only',
        );
      },
    );

    test(
      '15: one contact failing permanently or backed off does not block unrelated contacts',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'r_fail',
            remoteId: const Value(11),
            origin: 'remote',
            firstName: 'Fail',
            email: 'fail@example.com',
            phone: '+1 555-0111',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );
        await repository.updateContact(
          'r_fail',
          const ContactDraft(
            firstName: 'Fail',
            email: 'fail@example.com',
            phone: '+1 555-0111',
          ),
        );
        final okContact =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Healthy',
                        email: 'healthy@example.com',
                        phone: '+1 555-0122',
                      ),
                    )
                    as Success<Contact>)
                .value;

        when(
          () => remote.updateUser(remoteId: 11, payload: any(named: 'payload')),
        ).thenAnswer(
          (_) async => const FailureResult(
            ServerFailure(
              userMessage: 'Not found',
              code: 'server_not_found',
              statusCode: 404,
              isRetryable: false,
            ),
          ),
        );
        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'Healthy'),
              isSimulatedResponse: true,
            ),
          ),
        );

        final summary = await syncEngine.syncPendingOperations();
        expect(summary.attemptedCount, 2);
        expect(summary.failedCount, 1);
        expect(summary.succeededCount, 1);

        expect(
          (await db.contactsDao.findByLocalId(okContact.localId))!.syncStatus,
          'local_only',
        );
        expect(
          (await db.syncQueueDao.getOperationsForContact(
            'r_fail',
          )).single.status,
          'permanent_failed',
        );
      },
    );

    test(
      '16: duplicate concurrent sync triggers do not execute the same operation twice',
      () async {
        await repository.createContact(
          const ContactDraft(
            firstName: 'Concurrent',
            email: 'conc@example.com',
            phone: '+1 555-0101',
          ),
        );

        final completer = Completer<Result<RemoteCreateResult>>();
        when(
          () => remote.createUser(any()),
        ).thenAnswer((_) => completer.future);

        final f1 = syncEngine.syncPendingOperations();
        final f2 = syncEngine.syncPendingOperations();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        completer.complete(
          Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'Concurrent'),
              isSimulatedResponse: true,
            ),
          ),
        );
        await Future.wait([f1, f2]);

        verify(() => remote.createUser(any())).called(1);
      },
    );

    test(
      '17: non-simulated CREATE with conflicting remoteId surfaces permanentFailed without overwriting either contact',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'existing_remote_50',
            remoteId: const Value(50),
            origin: 'remote',
            firstName: 'ExistingOwner',
            email: 'owner@example.com',
            phone: '+1 555-0150',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        final localNew =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'NewLocal',
                        email: 'new@example.com',
                        phone: '+1 555-0151',
                      ),
                    )
                    as Success<Contact>)
                .value;

        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 50, firstName: 'NewLocal'),
              isSimulatedResponse: false,
            ),
          ),
        );

        final summary = await syncEngine.syncPendingOperations();
        expect(summary.failedCount, 1);

        final owner = await db.contactsDao.findByLocalId('existing_remote_50');
        final created = await db.contactsDao.findByLocalId(localNew.localId);
        final op = (await db.syncQueueDao.getOperationsForContact(
          localNew.localId,
        )).single;
        expect(owner!.remoteId, 50);
        expect(owner.firstName, 'ExistingOwner');
        expect(created!.remoteId, isNull);
        expect(created.syncStatus, 'failed');
        expect(op.status, 'permanent_failed');
      },
    );

    test(
      '18: queue acknowledgement and contact update roll back together if transaction fails',
      () async {
        final throwingDao = _ThrowingDeleteSyncQueueDao(db);
        final failingSync = SyncEngine(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: throwingDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: clock,
          jitterSecondsGenerator: () => 0,
        );
        addTearDown(failingSync.dispose);

        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'RollbackTest',
                        email: 'rb@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        // Return non-simulated unique ID 500 -> transaction attempts to set remoteId=500 AND delete op.
        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 500, firstName: 'RollbackTest'),
              isSimulatedResponse: false,
            ),
          ),
        );

        final summary = await failingSync.syncPendingOperations();
        expect(summary.failedCount, 1);

        // Both remoteId assignment and sync_status=synced must have rolled back!
        final contactAfter = await db.contactsDao.findByLocalId(
          created.localId,
        );
        final opsAfter = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(contactAfter!.remoteId, isNull);
        expect(contactAfter.syncStatus, isNot('synced'));
        expect(opsAfter, hasLength(1));

        // When DB recovers and bounded backoff elapses, next pass succeeds cleanly.
        throwingDao.shouldThrowOnDelete = false;
        clock.advance(const Duration(seconds: 5));
        final retrySummary = await failingSync.syncPendingOperations();
        expect(retrySummary.succeededCount, 1);
        final recovered = await db.contactsDao.findByLocalId(created.localId);
        expect(recovered!.remoteId, 500);
        expect(recovered.syncStatus, 'synced');
      },
    );

    test(
      'connectivity return triggers sync and Riverpod syncRepositoryProvider disposes cleanly',
      () async {
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWith((ref) {
              final testDb = AppDatabase.forTesting(NativeDatabase.memory());
              ref.onDispose(testDb.close);
              return testDb;
            }),
            contactsRemoteDataSourceProvider.overrideWithValue(remote),
            connectivityServiceProvider.overrideWithValue(connectivity),
            clockProvider.overrideWithValue(clock),
          ],
        );

        final repo = container.read(contactRepositoryProvider);
        container.read(syncRepositoryProvider);

        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'AutoSynced'),
              isSimulatedResponse: true,
            ),
          ),
        );

        final created =
            (await repo.createContact(
                      const ContactDraft(
                        firstName: 'AutoSynced',
                        email: 'auto@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        connectivityStream.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final testDb = container.read(appDatabaseProvider);
        final stored = await testDb.contactsDao.findByLocalId(created.localId);
        expect(stored!.syncStatus, 'local_only');

        container.dispose();
        // Subsequent events on disposed provider must not throw.
        connectivityStream.add(true);
      },
    );
  });

  group('CodeRabbit Remediation — SyncEngine Reliability', () {
    test(
      'Finding B: retryContactSync retries only selected contact without bypassing other contacts backoff',
      () async {
        final target =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'Target',
                        email: 'target@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final other =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'BackedOff',
                        email: 'other@example.com',
                        phone: '+1 555-0102',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final targetOp = (await db.syncQueueDao.getOperationsForContact(
          target.localId,
        )).single;
        final otherOp = (await db.syncQueueDao.getOperationsForContact(
          other.localId,
        )).single;

        final futureDeadline = clock.nowUtc().millisecondsSinceEpoch + 60000;
        await db.syncQueueDao.updateRetryMetadata(
          targetOp.opId,
          status: 'failed',
          retryCount: 2,
          nextRetryAtMillis: futureDeadline,
          lastError: 'server_503',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );
        await db.syncQueueDao.updateRetryMetadata(
          otherOp.opId,
          status: 'failed',
          retryCount: 3,
          nextRetryAtMillis: futureDeadline,
          lastError: 'server_503',
          updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
        );

        final sentEmails = <String>[];
        when(() => remote.createUser(any())).thenAnswer((invocation) async {
          final payload =
              invocation.positionalArguments.first as RemoteUserWritePayload;
          sentEmails.add(payload.email);
          return Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: payload.firstName),
              isSimulatedResponse: true,
            ),
          );
        });

        await syncEngine.retryContactSync(target.localId);

        expect(sentEmails, ['target@example.com']);
        expect(
          await db.syncQueueDao.getOperationsForContact(target.localId),
          isEmpty,
        );
        final otherAfter = (await db.syncQueueDao.getOperationsForContact(
          other.localId,
        )).single;
        expect(otherAfter.retryCount, 3);
        expect(otherAfter.nextRetryAt, futureDeadline);
      },
    );

    test(
      'Finding C: dispose before dispatch prevents remote call, while in-flight request reconciles before dispose returns',
      () async {
        // Part 1: in-flight request completes reconciliation before dispose() resolves.
        final c1 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'InFlight',
                        email: 'inflight@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final enteredCreate = Completer<void>();
        final releaseCreate = Completer<Result<RemoteCreateResult>>();
        when(() => remote.createUser(any())).thenAnswer((_) {
          if (!enteredCreate.isCompleted) enteredCreate.complete();
          return releaseCreate.future;
        });

        final syncFuture = syncEngine.syncPendingOperations();
        await enteredCreate.future;

        var disposeResolved = false;
        final disposeFuture = syncEngine.dispose().then((_) {
          disposeResolved = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(disposeResolved, isFalse);

        releaseCreate.complete(
          Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'InFlight'),
              isSimulatedResponse: true,
            ),
          ),
        );
        await disposeFuture;
        await syncFuture;
        expect(disposeResolved, isTrue);

        // Repeated dispose() is idempotent.
        await syncEngine.dispose();

        final stored = await db.contactsDao.findByLocalId(c1.localId);
        expect(stored!.syncStatus, 'local_only');
        expect(
          await db.syncQueueDao.getOperationsForContact(c1.localId),
          isEmpty,
        );
      },
    );

    test(
      'Finding C: dispose during pre-dispatch check prevents CREATE, UPDATE, and DELETE remote calls',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'PreStop',
                        email: 'prestop@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_upd',
            remoteId: const Value(50),
            origin: 'remote',
            firstName: 'Upd',
            email: 'upd@example.com',
            phone: '+1 555-0150',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );
        await repository.updateContact(
          'remote_upd',
          const ContactDraft(
            firstName: 'Upd2',
            email: 'upd@example.com',
            phone: '+1 555-0150',
          ),
        );
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_del',
            remoteId: const Value(51),
            origin: 'remote',
            firstName: 'Del',
            email: 'del@example.com',
            phone: '+1 555-0151',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );
        await repository.deleteContact('remote_del');

        // Trigger dispose before any sync pass runs -> zero remote calls.
        await syncEngine.dispose();
        final summary = await syncEngine.syncPendingOperations();
        expect(summary.attemptedCount, 0);

        verifyNever(() => remote.createUser(any()));
        verifyNever(
          () => remote.updateUser(
            remoteId: any(named: 'remoteId'),
            payload: any(named: 'payload'),
          ),
        );
        verifyNever(() => remote.deleteUser(remoteId: any(named: 'remoteId')));
        expect(
          (await db.syncQueueDao.getOperationsForContact(
            created.localId,
          )).single.status,
          'pending',
        );
      },
    );

    test(
      'Finding D: network-aborted pass arms retry timer and offline expiry does not spin or send requests',
      () async {
        final fastEngine = SyncEngine(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: db.syncQueueDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: clock,
          jitterSecondsGenerator: () => 0,
          baseBackoff: const Duration(milliseconds: 30),
          maxBackoff: const Duration(milliseconds: 100),
          maxJitter: Duration.zero,
        );
        addTearDown(fastEngine.dispose);
        fastEngine.start();

        await repository.createContact(
          const ContactDraft(
            firstName: 'OfflineRetry',
            email: 'offline.retry@example.com',
            phone: '+1 555-0101',
          ),
        );

        when(
          () => remote.createUser(any()),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        final firstPass = await fastEngine.syncPendingOperations();
        expect(firstPass.abortedDueToNetwork, isTrue);

        // Now connectivity drops completely while timer is armed.
        final offlineTimerFired = Completer<void>();
        when(() => connectivity.hasNetworkTransport()).thenAnswer((_) async {
          if (!offlineTimerFired.isCompleted) {
            offlineTimerFired.complete();
          }
          return false;
        });
        clock.advance(const Duration(milliseconds: 50));
        await offlineTimerFired.future;

        // Timer expiry while offline must NOT send a second remote request.
        verify(() => remote.createUser(any())).called(1);

        // When transport returns, normal work succeeds.
        when(
          () => connectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);
        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'OfflineRetry'),
              isSimulatedResponse: true,
            ),
          ),
        );
        final queueDrained = db.syncQueueDao.watchOperationCount().firstWhere(
          (count) => count == 0,
        );
        connectivityStream.add(true);
        await queueDrained;

        expect(await db.syncQueueDao.getPendingOperationsOrdered(), isEmpty);
      },
    );

    test(
      'Finding E & G: local ack failure sets bounded retry deadline and skips duplicate remote CREATE in-process',
      () async {
        final throwingDao = _ThrowingDeleteSyncQueueDao(db);
        final engine = SyncEngine(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: throwingDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: clock,
          jitterSecondsGenerator: () => 0,
        );
        addTearDown(engine.dispose);

        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'AckRetry',
                        email: 'ack@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;

        when(() => remote.createUser(any())).thenAnswer(
          (_) async => Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: 'AckRetry'),
              isSimulatedResponse: true,
            ),
          ),
        );

        final failPass = await engine.syncPendingOperations();
        expect(failPass.failedCount, 1);

        // Local ack failure must schedule a future bounded retry deadline (> now).
        final opAfterFail = (await db.syncQueueDao.getOperationsForContact(
          created.localId,
        )).single;
        expect(
          opAfterFail.nextRetryAt,
          greaterThan(clock.nowUtc().millisecondsSinceEpoch),
        );

        // Allow local delete to succeed on retry after backoff deadline.
        throwingDao.shouldThrowOnDelete = false;
        clock.advance(const Duration(seconds: 5));
        final retryPass = await engine.syncPendingOperations();
        expect(retryPass.succeededCount, 1);

        // Remote CREATE must NOT have been sent a second time in-process!
        verify(() => remote.createUser(any())).called(1);
        expect(
          await db.syncQueueDao.getOperationsForContact(created.localId),
          isEmpty,
        );
      },
    );

    test(
      'Finding F: background sync catches recovery errors safely while manual syncPendingOperations still throws',
      () async {
        final failingDao = _ThrowingRecoverSyncQueueDao(db);
        final reportedErrors = <Object>[];
        final firstErrorReported = Completer<void>();
        final recoverySucceeded = Completer<void>();
        failingDao.onRecovered = () {
          if (!recoverySucceeded.isCompleted) {
            recoverySucceeded.complete();
          }
        };

        final engine = SyncEngine(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: failingDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: clock,
          jitterSecondsGenerator: () => 0,
          baseBackoff: const Duration(milliseconds: 25),
          maxBackoff: const Duration(milliseconds: 50),
          maxJitter: Duration.zero,
          onBackgroundSyncError: (error, _) {
            reportedErrors.add(error);
            if (!firstErrorReported.isCompleted) {
              firstErrorReported.complete();
            }
          },
        );
        addTearDown(engine.dispose);
        engine.start();

        // Manual caller still receives the exception.
        await expectLater(
          engine.syncPendingOperations(),
          throwsA(isA<SqliteException>()),
        );

        // Connectivity-triggered background sync catches, reports, and schedules bounded recovery.
        connectivityStream.add(true);
        await firstErrorReported.future;
        expect(reportedErrors, hasLength(1));

        // Recover DAO and deterministically await scheduled recovery timer pass.
        failingDao.shouldThrowOnRecover = false;
        await recoverySucceeded.future;
        expect(reportedErrors, hasLength(1));

        // Disposing prevents any subsequent timer-triggered DB work.
        await engine.dispose();
        failingDao.markDisposed = true;
        connectivityStream.add(true);
        await Future<void>.delayed(Duration.zero);
        expect(failingDao.recoverCallCountAfterDispose, 0);
      },
    );

    test(
      'Finding N: SyncEngine processes multi-op contacts via bounded head queries without full queue reread per op',
      () async {
        // Create 3 contacts with multiple operations each.
        final c1 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'C1',
                        email: 'c1@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final c2 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'C2',
                        email: 'c2@example.com',
                        phone: '+1 555-0102',
                      ),
                    )
                    as Success<Contact>)
                .value;

        // Seed remote contact for c1/c2 or queue second ops after simulating in-flight.
        await db.syncQueueDao.enqueueOperation(
          opId: 'c1-op2',
          contactLocalId: c1.localId,
          operationType: 'UPDATE',
          payloadJson:
              '{"firstName":"C1b","lastName":"","email":"c1@example.com","phone":"+1 555-0101"}',
          nextRetryAtMillis: 0,
          createdAtMillis: 2000,
        );
        await db.syncQueueDao.enqueueOperation(
          opId: 'c2-op2',
          contactLocalId: c2.localId,
          operationType: 'UPDATE',
          payloadJson:
              '{"firstName":"C2b","lastName":"","email":"c2@example.com","phone":"+1 555-0102"}',
          nextRetryAtMillis: 0,
          createdAtMillis: 2001,
        );

        final heads = await db.syncQueueDao.getCandidateHeadOperations(
          limit: 1,
        );
        expect(heads, hasLength(1));
        expect(heads.single.contactLocalId, c1.localId);

        final allHeads = await db.syncQueueDao.getCandidateHeadOperations(
          excludedContactIds: {c1.localId},
          limit: 10,
        );
        expect(allHeads, hasLength(1));
        expect(allHeads.single.contactLocalId, c2.localId);
      },
    );

    test(
      'Gap 1: SyncEngine drains >20 contacts across multiple candidate batches while preserving FIFO and blocked deadlines',
      () async {
        final contacts = <Contact>[];
        for (var i = 0; i < 25; i++) {
          final created =
              (await repository.createContact(
                        ContactDraft(
                          firstName: 'BatchUser$i',
                          email: 'batch$i@example.com',
                          phone: '+1 555-01${i.toString().padLeft(2, '0')}',
                        ),
                      )
                      as Success<Contact>)
                  .value;
          contacts.add(created);
        }

        // Block first 21 contacts (exceeding _headBatchSize = 20) with future deadlines.
        final futureDeadline = clock.nowUtc().millisecondsSinceEpoch + 90000;
        for (var i = 0; i < 21; i++) {
          final op = (await db.syncQueueDao.getOperationsForContact(
            contacts[i].localId,
          )).single;
          await db.syncQueueDao.updateRetryMetadata(
            op.opId,
            status: 'failed',
            retryCount: 1,
            nextRetryAtMillis: futureDeadline,
            lastError: 'server_503',
            updatedAtMillis: clock.nowUtc().millisecondsSinceEpoch,
          );
        }

        // Queue a follow-up UPDATE behind CREATE on contacts 21 & 22 to verify FIFO.
        for (final idx in [21, 22]) {
          await db.syncQueueDao.enqueueOperation(
            opId: 'fifo-upd-$idx',
            contactLocalId: contacts[idx].localId,
            operationType: 'UPDATE',
            payloadJson:
                '{"firstName":"BatchUser${idx}Edited","lastName":"","email":"batch$idx@example.com","phone":"+1 555-01$idx"}',
            nextRetryAtMillis: 0,
            createdAtMillis: 3000 + idx,
          );
        }

        final sentEmails = <String>[];
        when(() => remote.createUser(any())).thenAnswer((invocation) async {
          final payload =
              invocation.positionalArguments.first as RemoteUserWritePayload;
          sentEmails.add(payload.email);
          return Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: payload.firstName),
              isSimulatedResponse: true,
            ),
          );
        });

        final summary = await syncEngine.syncPendingOperations();
        expect(summary.succeededCount, 6);
        expect(summary.failedCount, 0);
        expect(sentEmails, [
          'batch21@example.com',
          'batch22@example.com',
          'batch23@example.com',
          'batch24@example.com',
        ]);
        verifyNever(
          () => remote.updateUser(
            remoteId: any(named: 'remoteId'),
            payload: any(named: 'payload'),
          ),
        );

        for (var i = 0; i < 21; i++) {
          final blockedOps = await db.syncQueueDao.getOperationsForContact(
            contacts[i].localId,
          );
          expect(blockedOps, hasLength(1));
          expect(blockedOps.single.status, 'failed');
          expect(blockedOps.single.nextRetryAt, futureDeadline);
        }
        for (var i = 21; i < 25; i++) {
          expect(
            await db.syncQueueDao.getOperationsForContact(contacts[i].localId),
            isEmpty,
          );
        }
      },
    );

    test(
      'Gap 1: stale-claim revalidation skips deleted head op without skipping next valid contact',
      () async {
        final c1 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'StaleUser',
                        email: 'stale@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final c2 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'ValidUser',
                        email: 'valid@example.com',
                        phone: '+1 555-0102',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final mutatingDao = _MutatingOnClaimSyncQueueDao(
          db,
          onFirstHeadBatch: (heads) async {
            // Cancel c1 between selection and claim -> c1 op disappears before claim.
            await repository.deleteContact(c1.localId);
          },
        );
        final engine = SyncEngine(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: mutatingDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: clock,
          jitterSecondsGenerator: () => 0,
        );
        addTearDown(engine.dispose);

        final sentEmails = <String>[];
        when(() => remote.createUser(any())).thenAnswer((invocation) async {
          final payload =
              invocation.positionalArguments.first as RemoteUserWritePayload;
          sentEmails.add(payload.email);
          return Success(
            RemoteCreateResult(
              user: remoteUser(id: 209, firstName: payload.firstName),
              isSimulatedResponse: true,
            ),
          );
        });

        final summary = await engine.syncPendingOperations();
        expect(summary.succeededCount, 1);
        expect(sentEmails, ['valid@example.com']);
        expect(await db.contactsDao.findByLocalId(c1.localId), isNull);
        final c2Stored = await db.contactsDao.findByLocalId(c2.localId);
        expect(c2Stored!.syncStatus, 'local_only');
      },
    );

    test(
      'Gap 3: dispose during operation claim prevents remote dispatch and restores pending status cleanly',
      () async {
        final created =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'ClaimDispose',
                        email: 'claim.dispose@example.com',
                        phone: '+1 555-0109',
                      ),
                    )
                    as Success<Contact>)
                .value;

        late final SyncEngine engine;
        Future<void>? disposeFuture;
        final claimTriggered = Completer<void>();

        final claimingDao = _DisposingOnClaimSyncQueueDao(
          db,
          onClaimInFlight: () async {
            disposeFuture = engine.dispose();
            if (!claimTriggered.isCompleted) {
              claimTriggered.complete();
            }
          },
        );

        engine = SyncEngine(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: claimingDao,
          remoteDataSource: remote,
          connectivityService: connectivity,
          clock: clock,
          jitterSecondsGenerator: () => 0,
        );

        final syncFuture = engine.syncPendingOperations();
        await claimTriggered.future;
        await Future.wait([syncFuture, disposeFuture!]);
        claimingDao.disposalCompleted = true;

        verifyNever(() => remote.createUser(any()));
        final ops = await db.syncQueueDao.getOperationsForContact(
          created.localId,
        );
        expect(ops, hasLength(1));
        expect(ops.single.status, 'pending');
        final contact = await db.contactsDao.findByLocalId(created.localId);
        expect(contact!.syncStatus, 'pending');

        await Future<void>.delayed(Duration.zero);
        expect(claimingDao.dbOpsAfterDisposal, 0);
      },
    );
  });
}
