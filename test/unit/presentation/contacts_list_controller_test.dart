import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:contacts_manager/presentation/controllers/contacts_list_controller.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockRemoteDataSource extends Mock implements ContactsRemoteDataSource {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

Contact _makeContact(int index, {ContactOrigin origin = ContactOrigin.remote}) {
  final now = DateTime.utc(2026, 12, 17, 12, 0);
  return Contact(
    localId: origin == ContactOrigin.local ? 'local-$index' : 'remote_$index',
    remoteId: origin == ContactOrigin.local ? null : index,
    origin: origin,
    firstName: 'Contact$index',
    lastName: 'User',
    email: 'contact$index@example.com',
    phone: '+1 555-010$index',
    syncStatus: origin == ContactOrigin.local
        ? SyncStatus.localOnly
        : SyncStatus.synced,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  late _MockContactRepository mockContactRepo;
  late _MockSyncRepository mockSyncRepo;
  late _MockConnectivityService mockConnectivity;
  late StreamController<List<Contact>> contactsStreamController;

  setUp(() {
    mockContactRepo = _MockContactRepository();
    mockSyncRepo = _MockSyncRepository();
    mockConnectivity = _MockConnectivityService();
    contactsStreamController = StreamController<List<Contact>>.broadcast();

    when(
      () => mockContactRepo.watchContacts(query: any(named: 'query')),
    ).thenAnswer((_) => contactsStreamController.stream);
    when(
      () => mockConnectivity.onConnectivityChanged,
    ).thenAnswer((_) => const Stream<bool>.empty());
    when(
      () => mockConnectivity.hasNetworkTransport(),
    ).thenAnswer((_) async => true);
    when(
      () => mockSyncRepo.syncPendingOperations(
        ignoreBackoff: any(named: 'ignoreBackoff'),
      ),
    ).thenAnswer(
      (_) async => const SyncRunSummary(
        attemptedCount: 0,
        succeededCount: 0,
        failedCount: 0,
        skippedBackoffCount: 0,
        abortedDueToNetwork: false,
      ),
    );
  });

  tearDown(() async {
    await contactsStreamController.close();
  });

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      overrides: [
        contactRepositoryProvider.overrideWithValue(mockContactRepo),
        syncRepositoryProvider.overrideWithValue(mockSyncRepo),
        connectivityServiceProvider.overrideWithValue(mockConnectivity),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('ContactsListController', () {
    test('initializes from local stream and loads first page', () async {
      final refreshCompleter = Completer<Result<PageFetchInfo>>();
      when(
        () => mockContactRepo.refreshFirstPage(
          limit: AppConstants.defaultPageSize,
        ),
      ).thenAnswer((_) => refreshCompleter.future);

      final container = createContainer();
      final states = <ContactsListState>[];
      container.listen<ContactsListState>(
        contactsListControllerProvider,
        (_, next) => states.add(next),
        fireImmediately: true,
      );

      expect(
        container.read(contactsListControllerProvider).isInitialLoading,
        isTrue,
      );

      contactsStreamController.add(const []);
      await Future<void>.delayed(Duration.zero);

      final pageContacts = [_makeContact(1), _makeContact(2)];
      contactsStreamController.add(pageContacts);
      refreshCompleter.complete(
        const Success(
          PageFetchInfo(
            fetchedCount: 2,
            totalRemote: 40,
            nextSkip: 2,
            hasMore: true,
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final finalState = container.read(contactsListControllerProvider);
      expect(states.first.isInitialLoading, isTrue);
      expect(states.last, finalState);
      expect(finalState.isInitialLoading, isFalse);
      expect(finalState.hasLocalSnapshot, isTrue);
      expect(finalState.contacts, pageContacts);
      expect(finalState.hasMore, isTrue);
      expect(finalState.initialLoadFailure, isNull);
      verify(
        () => mockContactRepo.refreshFirstPage(
          limit: AppConstants.defaultPageSize,
        ),
      ).called(1);
    });

    test(
      'loads subsequent pages, prevents concurrent duplicates, and stops when hasMore is false',
      () async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 20,
              totalRemote: 30,
              nextSkip: 20,
              hasMore: true,
            ),
          ),
        );

        final nextPageCompleter = Completer<Result<PageFetchInfo>>();
        when(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) => nextPageCompleter.future);

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        contactsStreamController.add([
          _makeContact(0, origin: ContactOrigin.local),
          ...List.generate(20, (i) => _makeContact(i + 1)),
        ]);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );

        // Fire two concurrent loadNextPage calls -> only one repository call executes.
        final f1 = controller.loadNextPage();
        final f2 = controller.loadNextPage();
        expect(
          container.read(contactsListControllerProvider).isLoadingMore,
          isTrue,
        );

        nextPageCompleter.complete(
          const Success(
            PageFetchInfo(
              fetchedCount: 10,
              totalRemote: 30,
              nextSkip: 30,
              hasMore: false,
            ),
          ),
        );
        await Future.wait([f1, f2]);

        verify(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).called(1);
        final afterSecondPage = container.read(contactsListControllerProvider);
        expect(afterSecondPage.isLoadingMore, isFalse);
        expect(afterSecondPage.hasMore, isFalse);

        // Calling loadNextPage again after hasMore == false is a no-op.
        await controller.loadNextPage();
        verify(() => mockContactRepo.watchContacts(query: '')).called(1);
        verify(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).called(1);
        verifyNoMoreInteractions(mockContactRepo);
      },
    );

    test(
      'handles pagination failure while preserving cached contacts and supports retry',
      () async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 20,
              totalRemote: 40,
              nextSkip: 20,
              hasMore: true,
            ),
          ),
        );
        when(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        final initialContacts = List.generate(20, (i) => _makeContact(i + 1));
        contactsStreamController.add(initialContacts);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );
        await controller.loadNextPage();

        final failedState = container.read(contactsListControllerProvider);
        expect(failedState.isLoadingMore, isFalse);
        expect(failedState.contacts, initialContacts);
        expect(failedState.paginationFailure, isA<NetworkFailure>());

        // Subsequent automatic scroll calls are suppressed until explicit retry.
        await controller.loadNextPage();
        verify(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).called(1);

        // Explicit retry succeeds.
        when(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 20,
              totalRemote: 40,
              nextSkip: 40,
              hasMore: false,
            ),
          ),
        );

        await controller.retryNextPage();
        final recovered = container.read(contactsListControllerProvider);
        expect(recovered.paginationFailure, isNull);
        expect(recovered.hasMore, isFalse);
        verify(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).called(1);
      },
    );

    test(
      'refresh failure preserves cached contacts and sets refreshFailure',
      () async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 1,
              totalRemote: 1,
              nextSkip: 1,
              hasMore: false,
            ),
          ),
        );

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        final cached = [_makeContact(1)];
        contactsStreamController.add(cached);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async => const FailureResult(TimeoutFailure()));

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );
        await controller.refresh();

        final state = container.read(contactsListControllerProvider);
        expect(state.isRefreshing, isFalse);
        expect(state.contacts, cached);
        expect(state.initialLoadFailure, isNull);
        expect(state.refreshFailure, isA<TimeoutFailure>());
      },
    );

    test(
      'cancels local stream subscription on container disposal without throwing',
      () async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 0,
              totalRemote: 0,
              nextSkip: 0,
              hasMore: false,
            ),
          ),
        );

        var cancelled = false;
        final trackedController = StreamController<List<Contact>>.broadcast(
          onCancel: () {
            cancelled = true;
          },
        );
        when(
          () => mockContactRepo.watchContacts(query: any(named: 'query')),
        ).thenAnswer((_) => trackedController.stream);

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        await Future<void>.delayed(const Duration(milliseconds: 20));

        container.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cancelled, isTrue);

        await trackedController.close();
      },
    );
  });

  group('ContactsListController - Search', () {
    setUpAll(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    });

    testWidgets(
      'debounces remote search by 350ms, collapses rapid inputs, ignores stale responses, and clears cleanly',
      (WidgetTester tester) async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 1,
              totalRemote: 20,
              nextSkip: 1,
              hasMore: true,
            ),
          ),
        );

        final firstCompleter = Completer<Result<void>>();
        when(
          () => mockContactRepo.searchRemoteAndCache('al'),
        ).thenAnswer((_) => firstCompleter.future);
        when(
          () => mockContactRepo.searchRemoteAndCache('alice'),
        ).thenAnswer((_) async => const Success<void>(null));

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        contactsStreamController.add([_makeContact(1)]);
        await tester.pump();

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );

        // Rapid typing: 'a' -> 'al' -> only 'al' is requested after 350ms.
        controller.onSearchChanged('a');
        expect(container.read(contactsListControllerProvider).searchQuery, 'a');
        verify(() => mockContactRepo.watchContacts(query: 'a')).called(1);

        await tester.pump(const Duration(milliseconds: 200));
        controller.onSearchChanged('  al  ');
        expect(
          container.read(contactsListControllerProvider).searchQuery,
          'al',
        );
        verify(() => mockContactRepo.watchContacts(query: 'al')).called(1);

        await tester.pump(const Duration(milliseconds: 349));
        verifyNever(() => mockContactRepo.searchRemoteAndCache(any()));

        await tester.pump(const Duration(milliseconds: 1));
        verify(() => mockContactRepo.searchRemoteAndCache('al')).called(1);
        verifyNever(() => mockContactRepo.searchRemoteAndCache('a'));
        expect(
          container.read(contactsListControllerProvider).isSearchingRemote,
          isTrue,
        );

        // While 'al' is still in flight, user types 'alice' -> supersedes 'al'.
        controller.onSearchChanged('alice');
        expect(
          container.read(contactsListControllerProvider).isSearchingRemote,
          isFalse,
        );

        // Old 'al' request fails late -> must be ignored as stale (no error surfaced).
        firstCompleter.complete(const FailureResult(NetworkFailure()));
        await tester.pump();
        expect(
          container.read(contactsListControllerProvider).searchFailure,
          isNull,
        );

        await tester.pump(AppConstants.searchDebounceDuration);
        verify(() => mockContactRepo.searchRemoteAndCache('alice')).called(1);

        // Normal pagination must stay suppressed while search is active.
        await controller.loadNextPage();
        verifyNever(
          () => mockContactRepo.fetchNextPage(limit: any(named: 'limit')),
        );

        // Clearing search restores empty query stream and re-enables pagination.
        controller.clearSearch();
        expect(container.read(contactsListControllerProvider).searchQuery, '');
        expect(
          container.read(contactsListControllerProvider).isSearchActive,
          isFalse,
        );
        verify(() => mockContactRepo.watchContacts(query: '')).called(2);
      },
    );

    testWidgets(
      'offline search queries local stream without calling remote search, and remote failure preserves local results',
      (WidgetTester tester) async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => false);
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        final localHit = _makeContact(1, origin: ContactOrigin.local);
        contactsStreamController.add([localHit]);
        await tester.pump();

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );
        controller.onSearchChanged('Contact1');
        await tester.pump(AppConstants.searchDebounceDuration);

        verifyNever(() => mockContactRepo.searchRemoteAndCache(any()));
        expect(container.read(contactsListControllerProvider).contacts, [
          localHit,
        ]);

        // Now simulate transport present, but remote search fails -> local hit remains.
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);
        when(
          () => mockContactRepo.searchRemoteAndCache('Contact1'),
        ).thenAnswer((_) async => const FailureResult(TimeoutFailure()));

        controller.onSearchChanged('Contact1');
        // Normalized query identical -> force different normalized query to re-debounce:
        controller.onSearchChanged('Contact');
        when(
          () => mockContactRepo.searchRemoteAndCache('Contact'),
        ).thenAnswer((_) async => const FailureResult(TimeoutFailure()));
        await tester.pump(AppConstants.searchDebounceDuration);

        final state = container.read(contactsListControllerProvider);
        expect(state.contacts, [localHit]);
        expect(state.isSearchingRemote, isFalse);
        expect(state.searchFailure, isA<TimeoutFailure>());
      },
    );

    testWidgets(
      'clearing query cancels pending debounce and invalidates in-flight remote response',
      (WidgetTester tester) async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 1,
              totalRemote: 1,
              nextSkip: 1,
              hasMore: false,
            ),
          ),
        );

        final inFlightCompleter = Completer<Result<void>>();
        when(
          () => mockContactRepo.searchRemoteAndCache('pending'),
        ).thenAnswer((_) => inFlightCompleter.future);

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        contactsStreamController.add([_makeContact(1)]);
        await tester.pump();

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );

        // Clear before debounce fires -> remote search never invoked.
        controller.onSearchChanged('draft');
        await tester.pump(const Duration(milliseconds: 100));
        controller.clearSearch();
        await tester.pump(const Duration(milliseconds: 400));
        verifyNever(() => mockContactRepo.searchRemoteAndCache('draft'));

        // Clear while in-flight -> late failure does not pollute restored state.
        controller.onSearchChanged('pending');
        await tester.pump(AppConstants.searchDebounceDuration);
        verify(() => mockContactRepo.searchRemoteAndCache('pending')).called(1);

        controller.clearSearch();
        inFlightCompleter.complete(const FailureResult(NetworkFailure()));
        await tester.pump();

        final restored = container.read(contactsListControllerProvider);
        expect(restored.searchQuery, '');
        expect(restored.searchFailure, isNull);
        expect(restored.isSearchingRemote, isFalse);
      },
    );

    testWidgets(
      'disposal cancels active debounce timer and local subscription cleanly',
      (WidgetTester tester) async {
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 0,
              totalRemote: 0,
              nextSkip: 0,
              hasMore: false,
            ),
          ),
        );

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        await tester.pump();

        container
            .read(contactsListControllerProvider.notifier)
            .onSearchChanged('orphan');
        container.dispose();
        await tester.pump(const Duration(milliseconds: 500));

        verifyNever(() => mockContactRepo.searchRemoteAndCache(any()));
      },
    );

    test(
      'integrates with SQLite for name, email, case-insensitive, whitespace-normalized, local-created, and remote-merged search',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        final mockRemote = _MockRemoteDataSource();
        var idCounter = 0;

        when(
          () => mockRemote.fetchUsers(
            limit: any(named: 'limit'),
            skip: any(named: 'skip'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => const Success(
            UsersPageDto(users: [], total: 0, skip: 0, limit: 20),
          ),
        );
        when(
          () => mockRemote.searchUsers(
            query: 'remote.hit',
            limit: any(named: 'limit'),
            skip: any(named: 'skip'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => const Success(
            UsersPageDto(
              users: [
                RemoteUserDto(
                  id: 42,
                  firstName: 'Remote',
                  lastName: 'Discovery',
                  email: 'remote.hit@example.com',
                  phone: '+1 555-0042',
                ),
              ],
              total: 1,
              skip: 0,
              limit: 30,
            ),
          ),
        );

        final repo = ContactRepositoryImpl(
          database: db,
          contactsDao: db.contactsDao,
          syncQueueDao: db.syncQueueDao,
          validator: const ContactValidator(),
          generateId: () => 'id-${++idCounter}',
          remoteDataSource: mockRemote,
        );

        await repo.createContact(
          const ContactDraft(
            firstName: 'Priya',
            lastName: 'Verma',
            email: 'priya.verma@example.com',
            phone: '+91 98000-11111',
          ),
        );
        await repo.createContact(
          const ContactDraft(
            firstName: 'Daniel',
            lastName: 'Stone',
            email: 'dan.stone@example.com',
            phone: '+1 555-0200',
          ),
        );

        final container = ProviderContainer(
          overrides: [
            contactRepositoryProvider.overrideWithValue(repo),
            syncRepositoryProvider.overrideWithValue(mockSyncRepo),
            connectivityServiceProvider.overrideWithValue(mockConnectivity),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });

        container.listen(contactsListControllerProvider, (_, _) {});
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final controller = container.read(
          contactsListControllerProvider.notifier,
        );
        expect(
          container.read(contactsListControllerProvider).contacts,
          hasLength(2),
        );

        // Case-insensitive name match with extra whitespace.
        controller.onSearchChanged('  pRiYa  ');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          container
              .read(contactsListControllerProvider)
              .contacts
              .map((c) => c.firstName),
          ['Priya'],
        );

        // Case-insensitive email match.
        controller.onSearchChanged('DAN.STONE@');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          container
              .read(contactsListControllerProvider)
              .contacts
              .map((c) => c.firstName),
          ['Daniel'],
        );

        // Remote search merges into SQLite -> UI observes SQLite stream update.
        controller.onSearchChanged('remote.hit');
        await Future<void>.delayed(const Duration(milliseconds: 420));
        expect(
          container
              .read(contactsListControllerProvider)
              .contacts
              .map((c) => c.email),
          ['remote.hit@example.com'],
        );

        // Clear restores all contacts including local + merged remote records.
        controller.clearSearch();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          container.read(contactsListControllerProvider).contacts,
          hasLength(3),
        );
      },
    );

    test(
      'refresh superseding in-flight loadNextPage ignores CancelledFailure and preserves refresh hasMore state',
      () async {
        final nextPageGate = Completer<Result<PageFetchInfo>>();
        var refreshCount = 0;

        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async {
          refreshCount++;
          return Success(
            PageFetchInfo(
              fetchedCount: 20,
              totalRemote: 40,
              nextSkip: 20,
              hasMore: refreshCount >= 1,
            ),
          );
        });
        when(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) => nextPageGate.future);

        final container = createContainer();
        container.listen(contactsListControllerProvider, (_, _) {});
        contactsStreamController.add([_makeContact(1)]);
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        final notifier = container.read(
          contactsListControllerProvider.notifier,
        );
        final nextPageFuture = notifier.loadNextPage();
        expect(
          container.read(contactsListControllerProvider).isLoadingMore,
          isTrue,
        );

        // User triggers pull-to-refresh before loadNextPage completes.
        await notifier.refresh();
        expect(container.read(contactsListControllerProvider).hasMore, isTrue);
        expect(
          container.read(contactsListControllerProvider).isRefreshing,
          isFalse,
        );

        // Superseded pagination resolves with CancelledFailure.
        nextPageGate.complete(const FailureResult(CancelledFailure()));
        await nextPageFuture;

        final state = container.read(contactsListControllerProvider);
        expect(state.isLoadingMore, isFalse);
        expect(state.paginationFailure, isNull);
        expect(state.hasMore, isTrue);
      },
    );
  });
}
