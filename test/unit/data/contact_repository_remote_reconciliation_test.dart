import 'dart:async';

import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockRemoteDataSource extends Mock implements ContactsRemoteDataSource {}

class _FakeClock implements Clock {
  _FakeClock(this._now);
  DateTime _now;
  @override
  DateTime nowUtc() => _now;
  void advance(Duration delta) => _now = _now.add(delta);
}

void main() {
  late AppDatabase db;
  late _MockRemoteDataSource remoteDataSource;
  late _FakeClock clock;
  late int idCounter;
  late ContactRepositoryImpl repository;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    remoteDataSource = _MockRemoteDataSource();
    clock = _FakeClock(DateTime.utc(2026, 12, 17, 14, 0, 0));
    idCounter = 0;
    repository = ContactRepositoryImpl(
      database: db,
      contactsDao: db.contactsDao,
      syncQueueDao: db.syncQueueDao,
      validator: const ContactValidator(),
      clock: clock,
      generateId: () => 'uuid-${++idCounter}',
      remoteDataSource: remoteDataSource,
    );
  });

  tearDown(() async {
    await db.close();
  });

  RemoteUserDto remoteUser({
    required int id,
    String firstName = 'Emily',
    String lastName = 'Johnson',
    String email = 'emily@example.com',
    String phone = '+1 555-0100',
  }) {
    return RemoteUserDto(
      id: id,
      firstName: firstName,
      lastName: lastName,
      email: email,
      phone: phone,
      image: 'https://dummyjson.com/icon/$id/128',
    );
  }

  group('Remote pagination & local reconciliation', () {
    test(
      'fetchNextPage inserts remote contacts with UUID localId and updates pagination metadata',
      () async {
        when(
          () => remoteDataSource.fetchUsers(
            limit: 2,
            skip: 0,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [
                remoteUser(id: 1, firstName: 'Emily'),
                remoteUser(id: 2, firstName: 'Michael'),
              ],
              total: 4,
              skip: 0,
              limit: 2,
            ),
          ),
        );

        final page1 = await repository.fetchNextPage(limit: 2);
        expect(
          page1,
          const Success(
            PageFetchInfo(
              fetchedCount: 2,
              totalRemote: 4,
              nextSkip: 2,
              hasMore: true,
            ),
          ),
        );

        final stored = await repository.watchContacts().first;
        expect(stored, hasLength(2));
        expect(stored.every((c) => c.localId.startsWith('uuid-')), isTrue);
        expect(stored.map((c) => c.remoteId), containsAll([1, 2]));
        expect(await db.contactsDao.getMetadata('remote_next_skip'), '2');
        expect(await db.contactsDao.getMetadata('remote_total'), '4');
      },
    );

    test(
      'updates existing remote contact without changing local UUID and avoids pagination duplicates',
      () async {
        when(
          () => remoteDataSource.fetchUsers(
            limit: 2,
            skip: 0,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [remoteUser(id: 1, firstName: 'Emily', lastName: 'Old')],
              total: 2,
              skip: 0,
              limit: 2,
            ),
          ),
        );
        await repository.fetchNextPage(limit: 2);
        final originalRow = await db.contactsDao.findByRemoteId(1);
        final originalLocalId = originalRow!.localId;

        // Refresh page 1 returns updated name + duplicate id in the same payload.
        when(
          () => remoteDataSource.fetchUsers(
            limit: 2,
            skip: 0,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [
                remoteUser(id: 1, firstName: 'Emily', lastName: 'Refreshed'),
                remoteUser(id: 1, firstName: 'Emily', lastName: 'LatestInPage'),
              ],
              total: 1,
              skip: 0,
              limit: 2,
            ),
          ),
        );

        final refreshResult = await repository.refreshFirstPage(limit: 2);
        expect(refreshResult, isA<Success<PageFetchInfo>>());

        final updatedRow = await db.contactsDao.findByRemoteId(1);
        expect(updatedRow!.localId, originalLocalId);
        expect(updatedRow.lastName, 'LatestInPage');
        expect(await repository.watchContacts().first, hasLength(1));
      },
    );

    test(
      'preserves hasLocalOverride, tombstones, and pending queue ops across refresh',
      () async {
        // Seed 2 remote contacts, edit #1 locally, delete #2 locally, and create #3 locally.
        when(
          () => remoteDataSource.fetchUsers(
            limit: 10,
            skip: 0,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [
                remoteUser(id: 1, firstName: 'ServerOne'),
                remoteUser(id: 2, firstName: 'ServerTwo'),
              ],
              total: 2,
              skip: 0,
              limit: 10,
            ),
          ),
        );
        await repository.fetchNextPage(limit: 10);

        final row1 = await db.contactsDao.findByRemoteId(1);
        final row2 = await db.contactsDao.findByRemoteId(2);

        await repository.updateContact(
          row1!.localId,
          const ContactDraft(
            firstName: 'LocalOverrideName',
            email: 'local1@example.com',
            phone: '+1 555-0101',
          ),
        );
        await repository.deleteContact(row2!.localId);
        await repository.createContact(
          const ContactDraft(
            firstName: 'LocalNew',
            email: 'localnew@example.com',
            phone: '+1 555-0103',
          ),
        );

        clock.advance(const Duration(minutes: 1));
        await repository.refreshFirstPage(limit: 10);

        final afterRow1 = await db.contactsDao.findByRemoteId(1);
        final afterRow2 = await db.contactsDao.findByRemoteId(2);
        expect(afterRow1!.firstName, 'LocalOverrideName');
        expect(afterRow1.hasLocalOverride, isTrue);
        expect(afterRow2!.isDeleted, isTrue);

        final active = await repository.watchContacts().first;
        expect(active.map((c) => c.firstName), [
          'LocalNew',
          'LocalOverrideName',
        ]);
        expect(
          await db.syncQueueDao.getPendingOperationsOrdered(),
          hasLength(3),
        );
      },
    );

    test(
      'searchRemoteAndCache caches hits without deleting unrelated local contacts and cancels stale search',
      () async {
        await repository.createContact(
          const ContactDraft(
            firstName: 'OfflineFriend',
            email: 'friend@example.com',
            phone: '+1 555-0111',
          ),
        );

        final firstSearchCompleter = Completer<Result<UsersPageDto>>();
        CancelToken? capturedFirstToken;
        CancelToken? capturedSecondToken;

        when(
          () => remoteDataSource.searchUsers(
            query: 'em',
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) {
          capturedFirstToken =
              invocation.namedArguments[#cancelToken] as CancelToken?;
          return firstSearchCompleter.future;
        });

        when(
          () => remoteDataSource.searchUsers(
            query: 'emily',
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          capturedSecondToken =
              invocation.namedArguments[#cancelToken] as CancelToken?;
          return Success(
            UsersPageDto(
              users: [remoteUser(id: 1, firstName: 'Emily')],
              total: 1,
              skip: 0,
              limit: 30,
            ),
          );
        });

        final firstFuture = repository.searchRemoteAndCache('em');
        final secondResult = await repository.searchRemoteAndCache('emily');

        expect(capturedFirstToken?.isCancelled, isTrue);
        expect(capturedSecondToken?.isCancelled, isFalse);
        expect(secondResult, const Success<void>(null));

        // Late arrival of stale response must be ignored cleanly.
        firstSearchCompleter.complete(
          Success(
            UsersPageDto(
              users: [remoteUser(id: 99, firstName: 'StaleUser')],
              total: 1,
              skip: 0,
              limit: 30,
            ),
          ),
        );
        final staleResult = await firstFuture;
        expect(staleResult, isA<FailureResult<void>>());
        expect(
          (staleResult as FailureResult<void>).failure,
          isA<CancelledFailure>(),
        );
        expect(await db.contactsDao.findByRemoteId(99), isNull);

        final all = await repository.watchContacts().first;
        expect(
          all.map((c) => c.firstName),
          containsAll(['OfflineFriend', 'Emily']),
        );
      },
    );

    test(
      'preserves SQLite cache and pagination cursor when remote fetch fails',
      () async {
        when(
          () => remoteDataSource.fetchUsers(
            limit: 2,
            skip: 0,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [remoteUser(id: 1, firstName: 'CachedOne')],
              total: 10,
              skip: 0,
              limit: 2,
            ),
          ),
        );
        await repository.fetchNextPage(limit: 2);

        when(
          () => remoteDataSource.fetchUsers(
            limit: 2,
            skip: 1,
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((_) async => const FailureResult(TimeoutFailure()));

        final failResult = await repository.fetchNextPage(limit: 2);
        expect(
          failResult,
          const FailureResult<PageFetchInfo>(TimeoutFailure()),
        );
        expect(await db.contactsDao.getMetadata('remote_next_skip'), '1');
        expect(
          (await repository.watchContacts().first).single.firstName,
          'CachedOne',
        );
      },
    );
  });

  group('DummyJSON simulated create ID 209 protection', () {
    test(
      'does not assign conflicting remote_id 209 or overwrite existing remote contacts across repeated creates',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_209_existing',
            remoteId: const Value(209),
            origin: 'remote',
            firstName: 'ExistingRemote209',
            email: 'existing209@example.com',
            phone: '+1 555-0209',
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        final c1 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'LocalOne',
                        email: 'one@example.com',
                        phone: '+1 555-0101',
                      ),
                    )
                    as Success<Contact>)
                .value;
        final c2 =
            (await repository.createContact(
                      const ContactDraft(
                        firstName: 'LocalTwo',
                        email: 'two@example.com',
                        phone: '+1 555-0102',
                      ),
                    )
                    as Success<Contact>)
                .value;

        final simulatedResponse = RemoteCreateResult(
          user: remoteUser(id: 209, firstName: 'Simulated'),
          isSimulatedResponse: true,
        );

        final outcome1 = await repository.reconcileRemoteCreateResponse(
          localId: c1.localId,
          response: simulatedResponse,
        );
        final outcome2 = await repository.reconcileRemoteCreateResponse(
          localId: c2.localId,
          response: simulatedResponse,
        );

        expect(outcome1, RemoteCreateAssociation.keptLocalOnly);
        expect(outcome2, RemoteCreateAssociation.keptLocalOnly);

        final existing209 = await db.contactsDao.findByLocalId(
          'remote_209_existing',
        );
        expect(existing209, isNotNull);
        expect(existing209!.remoteId, 209);
        expect(existing209.firstName, 'ExistingRemote209');
        expect(existing209.email, 'existing209@example.com');

        final row1 = await db.contactsDao.findByLocalId(c1.localId);
        final row2 = await db.contactsDao.findByLocalId(c2.localId);
        expect(row1!.localId, c1.localId);
        expect(row2!.localId, c2.localId);
        expect(row1.remoteId, isNull);
        expect(row2.remoteId, isNull);
      },
    );
  });

  group('Finding A: Pagination vs Refresh race protection', () {
    test(
      'stale fetchNextPage completing after refreshFirstPage does not overwrite refreshed contacts or cursor',
      () async {
        // Seed initial cursor at skip=1, total=50.
        await db.contactsDao.setMetadata('remote_next_skip', '1');
        await db.contactsDao.setMetadata('remote_total', '50');

        final stalePageCompleter = Completer<Result<UsersPageDto>>();
        final refreshCompleter = Completer<Result<UsersPageDto>>();

        when(() => remoteDataSource.fetchUsers(limit: 20, skip: 1)).thenAnswer((
          _,
        ) {
          return stalePageCompleter.future;
        });
        when(() => remoteDataSource.fetchUsers(limit: 20, skip: 0)).thenAnswer((
          _,
        ) {
          return refreshCompleter.future;
        });

        // Start fetchNextPage first, then refreshFirstPage before it finishes.
        final stalePageFuture = repository.fetchNextPage(limit: 20);
        final refreshFuture = repository.refreshFirstPage(limit: 20);

        // Complete refreshFirstPage first.
        refreshCompleter.complete(
          Success(
            UsersPageDto(
              users: [remoteUser(id: 1, firstName: 'RefreshedOne')],
              total: 50,
              skip: 0,
              limit: 20,
            ),
          ),
        );
        final refreshResult = await refreshFuture;
        expect(refreshResult, isA<Success<PageFetchInfo>>());
        expect(await db.contactsDao.getMetadata('remote_next_skip'), '1');

        // Now complete the older stale fetchNextPage.
        stalePageCompleter.complete(
          Success(
            UsersPageDto(
              users: [remoteUser(id: 2, firstName: 'StaleTwo')],
              total: 200,
              skip: 1,
              limit: 20,
            ),
          ),
        );
        final staleResult = await stalePageFuture;
        expect(
          staleResult,
          const FailureResult<PageFetchInfo>(CancelledFailure()),
        );

        // Refreshed cursor and data must remain intact; StaleTwo must NOT be persisted.
        expect(await db.contactsDao.getMetadata('remote_next_skip'), '1');
        expect(await db.contactsDao.getMetadata('remote_total'), '50');
        expect(await db.contactsDao.findByRemoteId(1), isNotNull);
        expect(await db.contactsDao.findByRemoteId(2), isNull);

        // Failed refresh preserves committed cursor, and next fetch uses skip=1.
        when(
          () => remoteDataSource.fetchUsers(limit: 20, skip: 0),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));
        final failedRefresh = await repository.refreshFirstPage(limit: 20);
        expect(
          failedRefresh,
          const FailureResult<PageFetchInfo>(NetworkFailure()),
        );
        expect(await db.contactsDao.getMetadata('remote_next_skip'), '1');

        when(() => remoteDataSource.fetchUsers(limit: 20, skip: 1)).thenAnswer(
          (_) async => Success(
            UsersPageDto(
              users: [remoteUser(id: 3, firstName: 'PageTwoUser')],
              total: 50,
              skip: 1,
              limit: 20,
            ),
          ),
        );
        final nextPage = await repository.fetchNextPage(limit: 20);
        expect(nextPage, isA<Success<PageFetchInfo>>());
        expect(await db.contactsDao.getMetadata('remote_next_skip'), '2');
        expect(await db.contactsDao.findByRemoteId(3), isNotNull);
      },
    );
  });
}
