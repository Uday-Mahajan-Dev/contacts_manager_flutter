import 'dart:async';

import 'package:contacts_manager/app/app.dart';
import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/presentation/screens/contacts_list_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

Contact _contact({
  required String localId,
  int? remoteId,
  ContactOrigin origin = ContactOrigin.remote,
  String firstName = 'Alice',
  String lastName = 'Johnson',
  String email = 'alice@example.com',
  String phone = '+1 555-0101',
  String? imageUrl,
}) {
  final now = DateTime.utc(2026, 12, 17, 12, 0);
  return Contact(
    localId: localId,
    remoteId: remoteId,
    origin: origin,
    firstName: firstName,
    lastName: lastName,
    email: email,
    phone: phone,
    imageUrl: imageUrl,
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
  late StreamController<List<Contact>> contactsController;

  setUp(() {
    mockContactRepo = _MockContactRepository();
    mockSyncRepo = _MockSyncRepository();
    mockConnectivity = _MockConnectivityService();
    contactsController = StreamController<List<Contact>>.broadcast();

    when(
      () => mockContactRepo.watchContacts(query: any(named: 'query')),
    ).thenAnswer((_) => contactsController.stream);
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
    await contactsController.close();
  });

  Widget buildSubject({double textScaleFactor = 1.0}) {
    return ProviderScope(
      overrides: [
        contactRepositoryProvider.overrideWithValue(mockContactRepo),
        syncRepositoryProvider.overrideWithValue(mockSyncRepo),
        connectivityServiceProvider.overrideWithValue(mockConnectivity),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) {
          return MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScaleFactor)),
            child: child!,
          );
        },
        home: const ContactsListScreen(),
      ),
    );
  }

  group('ContactsListScreen', () {
    testWidgets(
      'shows initial loading state then renders loaded contact rows with initials fallback',
      (WidgetTester tester) async {
        final refreshCompleter = Completer<Result<PageFetchInfo>>();
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) => refreshCompleter.future);

        await tester.pumpWidget(buildSubject());
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Loading contacts...'), findsOneWidget);

        contactsController.add([
          _contact(
            localId: 'c1',
            firstName: 'Emily',
            lastName: 'Johnson',
            email: 'emily.johnson@example.com',
            phone: '+81 965-431-3024',
          ),
          _contact(
            localId: 'c2',
            origin: ContactOrigin.local,
            firstName: 'Rohan',
            lastName: '',
            email: 'rohan@example.com',
            phone: '+91 98765-43210',
          ),
        ]);
        refreshCompleter.complete(
          const Success(
            PageFetchInfo(
              fetchedCount: 2,
              totalRemote: 2,
              nextSkip: 2,
              hasMore: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Emily Johnson'), findsOneWidget);
        expect(find.text('emily.johnson@example.com'), findsOneWidget);
        expect(find.text('+81 965-431-3024'), findsOneWidget);
        expect(find.text('EJ'), findsOneWidget);

        expect(find.text('Rohan'), findsOneWidget);
        expect(find.text('R'), findsOneWidget);
      },
    );

    testWidgets(
      'shows offline first-run state when cache is empty and transport is offline or network fails',
      (WidgetTester tester) async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => false);
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        await tester.pumpWidget(buildSubject());
        contactsController.add(const []);
        await tester.pumpAndSettle();

        expect(find.text("You're offline"), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
      },
    );

    testWidgets(
      'shows empty result state after successful load with zero contacts',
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

        await tester.pumpWidget(buildSubject());
        contactsController.add(const []);
        await tester.pumpAndSettle();

        expect(find.text('No contacts yet'), findsOneWidget);
        expect(find.widgetWithText(OutlinedButton, 'Refresh'), findsOneWidget);
      },
    );

    testWidgets('shows initial error state and retries on button tap', (
      WidgetTester tester,
    ) async {
      when(
        () => mockContactRepo.refreshFirstPage(
          limit: AppConstants.defaultPageSize,
        ),
      ).thenAnswer(
        (_) async => const FailureResult(
          ServerFailure(
            userMessage: 'Service temporarily unavailable.',
            code: 'server_503',
            statusCode: 503,
            isRetryable: true,
          ),
        ),
      );

      await tester.pumpWidget(buildSubject());
      contactsController.add(const []);
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load contacts"), findsOneWidget);
      expect(find.text('Service temporarily unavailable.'), findsOneWidget);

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

      await tester.tap(find.widgetWithText(FilledButton, 'Retry'));
      contactsController.add([_contact(localId: 'recovered')]);
      await tester.pumpAndSettle();

      expect(find.text('Alice Johnson'), findsOneWidget);
    });

    testWidgets(
      'triggers infinite scroll pagination near bottom and displays loading footer',
      (WidgetTester tester) async {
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
        final nextCompleter = Completer<Result<PageFetchInfo>>();
        when(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) => nextCompleter.future);

        await tester.pumpWidget(buildSubject());
        final initialRows = List.generate(
          20,
          (i) => _contact(
            localId: 'r_${i + 1}',
            remoteId: i + 1,
            firstName: 'Person',
            lastName: '${i + 1}',
            email: 'p${i + 1}@example.com',
          ),
        );
        contactsController.add(initialRows);
        await tester.pumpAndSettle();

        await tester.drag(find.byType(ListView), const Offset(0, -3000));
        await tester.pump();

        expect(find.text('Loading more contacts...'), findsOneWidget);
        verify(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).called(1);

        nextCompleter.complete(
          const Success(
            PageFetchInfo(
              fetchedCount: 20,
              totalRemote: 40,
              nextSkip: 40,
              hasMore: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Loading more contacts...'), findsNothing);
      },
    );

    testWidgets('supports pull-to-refresh interaction', (
      WidgetTester tester,
    ) async {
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

      await tester.pumpWidget(buildSubject());
      contactsController.add([_contact(localId: 'c1')]);
      await tester.pumpAndSettle();

      await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      verify(
        () => mockContactRepo.refreshFirstPage(
          limit: AppConstants.defaultPageSize,
        ),
      ).called(2);
    });

    testWidgets(
      'renders long Unicode names cleanly on 320px screen and 2.0x text scaling without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 3,
              totalRemote: 3,
              nextSkip: 3,
              hasMore: false,
            ),
          ),
        );

        await tester.pumpWidget(buildSubject(textScaleFactor: 2.0));
        contactsController.add([
          _contact(
            localId: 'u1',
            firstName: 'AlexandrinaVeryLongFirstNameForOverflowChecking',
            lastName: 'MontgomeryFitzwilliam',
            email:
                'very.long.email.address.testing.overflow@subdomain.example.com',
            phone: '+44 (0) 20 7946 0999',
          ),
          _contact(
            localId: 'u2',
            firstName: 'आरव',
            lastName: 'शर्मा',
            email: 'aarav@example.com',
            phone: '+91 98111-22334',
          ),
          _contact(
            localId: 'u3',
            firstName: '太郎',
            lastName: '山田',
            email: 'taro@example.com',
            phone: '+81 3-1234-5678',
          ),
        ]);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('आरव शर्मा'), findsOneWidget);
        expect(find.text('太郎 山田'), findsOneWidget);
      },
    );

    testWidgets(
      'displays search bar, filters locally while debouncing remote search, and clears back to paginated list',
      (WidgetTester tester) async {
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
          () => mockContactRepo.searchRemoteAndCache('emily'),
        ).thenAnswer((_) async => const Success<void>(null));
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

        final emilyStream = StreamController<List<Contact>>.broadcast();
        addTearDown(emilyStream.close);
        when(
          () => mockContactRepo.watchContacts(query: 'emily'),
        ).thenAnswer((_) => emilyStream.stream);

        await tester.pumpWidget(buildSubject());
        final initialRows = List.generate(
          20,
          (i) => _contact(
            localId: 'r_${i + 1}',
            remoteId: i + 1,
            firstName: i == 0 ? 'Emily' : 'Person',
            lastName: i == 0 ? 'Clark' : '${i + 1}',
            email: i == 0 ? 'emily@example.com' : 'p${i + 1}@example.com',
          ),
        );
        contactsController.add(initialRows);
        await tester.pumpAndSettle();

        final searchField = find.byType(TextField);
        expect(searchField, findsOneWidget);
        expect(find.byIcon(Icons.search), findsOneWidget);

        await tester.enterText(searchField, 'emily');
        await tester.pump();
        emilyStream.add([initialRows.first]);
        await tester.pump();

        expect(find.text('Emily Clark'), findsOneWidget);
        expect(find.text('Person 2'), findsNothing);
        expect(find.byTooltip('Clear search'), findsOneWidget);
        verifyNever(() => mockContactRepo.searchRemoteAndCache(any()));

        await tester.pump(AppConstants.searchDebounceDuration);
        await tester.pump();
        verify(() => mockContactRepo.searchRemoteAndCache('emily')).called(1);

        // Clear search restores full list and pagination remains usable.
        await tester.tap(find.byTooltip('Clear search'));
        await tester.pump();
        contactsController.add(initialRows);
        await tester.pumpAndSettle();

        expect(find.text('Person 2'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, -3000));
        await tester.pumpAndSettle();
        verify(
          () => mockContactRepo.fetchNextPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).called(1);
      },
    );

    testWidgets(
      'shows empty search results view and handles offline search without error',
      (WidgetTester tester) async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => false);
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        final emptySearchStream = StreamController<List<Contact>>.broadcast();
        addTearDown(emptySearchStream.close);
        when(
          () => mockContactRepo.watchContacts(query: 'nomatch'),
        ).thenAnswer((_) => emptySearchStream.stream);

        await tester.pumpWidget(buildSubject());
        contactsController.add([_contact(localId: 'cached-1')]);
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'nomatch');
        await tester.pump();
        emptySearchStream.add(const []);
        await tester.pump(AppConstants.searchDebounceDuration);
        await tester.pumpAndSettle();

        verifyNever(() => mockContactRepo.searchRemoteAndCache(any()));
        expect(find.text('No matching contacts'), findsOneWidget);
        expect(
          find.widgetWithText(OutlinedButton, 'Clear search'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'preserves local search hits when remote search fails and handles long Unicode query at 320px/2.0x',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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

        const unicodeQuery = 'आरव';
        final unicodeStream = StreamController<List<Contact>>.broadcast();
        addTearDown(unicodeStream.close);
        when(
          () => mockContactRepo.watchContacts(query: unicodeQuery),
        ).thenAnswer((_) => unicodeStream.stream);
        when(
          () => mockContactRepo.searchRemoteAndCache(unicodeQuery),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        await tester.pumpWidget(buildSubject(textScaleFactor: 2.0));
        final hit = _contact(
          localId: 'u-local',
          firstName: 'आरव',
          lastName: 'शर्मा',
          email: 'aarav@example.com',
        );
        contactsController.add([hit]);
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), unicodeQuery);
        await tester.pump();
        unicodeStream.add([hit]);
        await tester.pump(AppConstants.searchDebounceDuration);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('आरव शर्मा'), findsOneWidget);
        expect(
          find.text('Unable to reach the server. Check your connection.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping a contact opens detail route via go_router and back navigation preserves search and list state',
      (WidgetTester tester) async {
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
          () => mockContactRepo.searchRemoteAndCache('emily'),
        ).thenAnswer((_) async => const Success<void>(null));

        final emilyHit = _contact(
          localId: 'remote_1',
          remoteId: 1,
          firstName: 'Emily',
          lastName: 'Johnson',
          email: 'emily.johnson@example.com',
          phone: '+81 965-431-3024',
        );
        final otherRow = _contact(
          localId: 'remote_2',
          remoteId: 2,
          firstName: 'Michael',
          lastName: 'Williams',
          email: 'michael@example.com',
        );

        final emilyListStream = StreamController<List<Contact>>.broadcast();
        final detailStream = StreamController<Contact?>.broadcast();
        addTearDown(emilyListStream.close);
        addTearDown(detailStream.close);

        when(
          () => mockContactRepo.watchContacts(query: 'emily'),
        ).thenAnswer((_) => emilyListStream.stream);
        when(
          () => mockContactRepo.watchContactById('remote_1'),
        ).thenAnswer((_) => detailStream.stream);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              contactRepositoryProvider.overrideWithValue(mockContactRepo),
              syncRepositoryProvider.overrideWithValue(mockSyncRepo),
              connectivityServiceProvider.overrideWithValue(mockConnectivity),
            ],
            child: const ContactsManagerApp(),
          ),
        );
        contactsController.add([emilyHit, otherRow]);
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'emily');
        await tester.pump();
        emilyListStream.add([emilyHit]);
        await tester.pump(AppConstants.searchDebounceDuration);
        await tester.pumpAndSettle();

        expect(find.text('Emily Johnson'), findsOneWidget);
        expect(find.text('Michael Williams'), findsNothing);

        await tester.tap(find.text('Emily Johnson'));
        await tester.pump();
        detailStream.add(emilyHit);
        await tester.pumpAndSettle();

        expect(find.text('Contact Details'), findsOneWidget);
        expect(find.text('emily.johnson@example.com'), findsOneWidget);

        // Navigate back via AppBar back button -> search query & filtered list preserved.
        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(find.text('Contacts Manager'), findsOneWidget);
        expect(find.text('emily'), findsOneWidget);
        expect(find.text('Emily Johnson'), findsOneWidget);
        expect(find.text('Michael Williams'), findsNothing);
      },
    );

    testWidgets(
      'displays reactive sync status badges on contact rows without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 5,
              totalRemote: 5,
              nextSkip: 5,
              hasMore: false,
            ),
          ),
        );

        await tester.pumpWidget(buildSubject(textScaleFactor: 2.0));
        contactsController.add([
          _contact(
            localId: 'c1',
            firstName: 'Alice',
          ).copyWith(syncStatus: SyncStatus.synced),
          _contact(
            localId: 'c2',
            firstName: 'Bob',
          ).copyWith(syncStatus: SyncStatus.localOnly),
          _contact(
            localId: 'c3',
            firstName: 'Carol',
          ).copyWith(syncStatus: SyncStatus.pending),
          _contact(
            localId: 'c4',
            firstName: 'Dave',
          ).copyWith(syncStatus: SyncStatus.inFlight),
          _contact(
            localId: 'c5',
            firstName: 'Eve',
          ).copyWith(syncStatus: SyncStatus.failed),
        ]);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Synced'), findsOneWidget);
        expect(find.text('Local only'), findsOneWidget);
        expect(find.text('Pending'), findsOneWidget);

        final listScrollable = find.byType(Scrollable).last;
        await tester.scrollUntilVisible(
          find.text('Syncing'),
          200,
          scrollable: listScrollable,
        );
        expect(find.text('Syncing'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Failed'),
          200,
          scrollable: listScrollable,
        );
        expect(find.text('Failed'), findsOneWidget);

        // Reactively update Bob from localOnly -> pending -> synced.
        contactsController.add([
          _contact(
            localId: 'c2',
            firstName: 'Bob',
          ).copyWith(syncStatus: SyncStatus.pending),
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Pending'), findsOneWidget);
        expect(find.text('Local only'), findsNothing);
      },
    );

    testWidgets(
      'shows non-intrusive Offline badge in AppBar when offline and hides it on connectivity recovery',
      (WidgetTester tester) async {
        final connectivityStream = StreamController<bool>.broadcast();
        addTearDown(connectivityStream.close);

        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => false);
        when(
          () => mockConnectivity.onConnectivityChanged,
        ).thenAnswer((_) => connectivityStream.stream);
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer((_) async => const FailureResult(NetworkFailure()));

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(buildSubject(textScaleFactor: 2.0));
        contactsController.add([_contact(localId: 'c1', firstName: 'Alice')]);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Offline'), findsOneWidget);
        expect(
          find.bySemanticsLabel('Offline mode: showing cached contacts'),
          findsOneWidget,
        );
        expect(find.text('Alice Johnson'), findsOneWidget);

        connectivityStream.add(true);
        await tester.pumpAndSettle();

        expect(find.text('Offline'), findsNothing);
      },
    );

    testWidgets(
      'constrains list and search bar width to 680px centered on 1024x768',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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

        await tester.pumpWidget(buildSubject());
        contactsController.add([_contact(localId: 'c1', firstName: 'Alice')]);
        await tester.pumpAndSettle();

        final searchRect = tester.getRect(find.byType(TextField));
        expect(searchRect.width, lessThanOrEqualTo(680));
        expect(searchRect.left, greaterThan(150));

        final cardRect = tester.getRect(find.byType(Card).first);
        expect(cardRect.width, lessThanOrEqualTo(680));
        expect(cardRect.left, greaterThan(150));
      },
    );
  });
}
