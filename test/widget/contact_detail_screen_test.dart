import 'dart:async';

import 'package:contacts_manager/app/app.dart';
import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/app/router.dart';
import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/presentation/screens/contact_detail_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

Contact _detailContact({
  String localId = 'uuid-1',
  String firstName = 'Clara',
  String lastName = 'Oswald',
  String email = 'clara@example.com',
  String phone = '+44 20 7946 0011',
  String? companyName = 'Coal Hill',
  String? jobTitle = 'Teacher',
  String? city = 'London',
  String? country = 'United Kingdom',
}) {
  final now = DateTime.utc(2026, 12, 17, 12, 0);
  return Contact(
    localId: localId,
    origin: ContactOrigin.local,
    firstName: firstName,
    lastName: lastName,
    email: email,
    phone: phone,
    companyName: companyName,
    jobTitle: jobTitle,
    city: city,
    country: country,
    syncStatus: SyncStatus.localOnly,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  late _MockContactRepository mockContactRepo;
  late _MockSyncRepository mockSyncRepo;
  late _MockConnectivityService mockConnectivity;
  late StreamController<Contact?> detailController;

  setUp(() {
    mockContactRepo = _MockContactRepository();
    mockSyncRepo = _MockSyncRepository();
    mockConnectivity = _MockConnectivityService();
    detailController = StreamController<Contact?>.broadcast();
    when(
      () => mockContactRepo.watchContactById(any()),
    ).thenAnswer((_) => detailController.stream);
    when(
      () => mockConnectivity.onConnectivityChanged,
    ).thenAnswer((_) => const Stream<bool>.empty());
    when(
      () => mockConnectivity.hasNetworkTransport(),
    ).thenAnswer((_) async => false);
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
    await detailController.close();
  });

  Widget buildSubject({
    required String contactLocalId,
    double textScaleFactor = 1.0,
  }) {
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
        home: ContactDetailScreen(contactLocalId: contactLocalId),
      ),
    );
  }

  group('ContactDetailScreen', () {
    testWidgets('shows loading state initially without flashing errors', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
      await tester.pump();

      expect(find.text('Contact Details'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Contact not found'), findsNothing);
    });

    testWidgets(
      'renders full identity, avatar initials, and contact/work/location info',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(_detailContact());
        await tester.pumpAndSettle();

        expect(find.text('CO'), findsOneWidget);
        expect(find.text('Clara Oswald'), findsOneWidget);
        expect(find.text('clara@example.com'), findsOneWidget);
        expect(find.text('+44 20 7946 0011'), findsOneWidget);
        expect(find.text('Coal Hill'), findsOneWidget);
        expect(find.text('Teacher'), findsOneWidget);
        expect(find.text('London'), findsOneWidget);
        expect(find.text('United Kingdom'), findsOneWidget);
      },
    );

    testWidgets('omits empty optional sections gracefully', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-minimal'));
      detailController.add(
        _detailContact(
          localId: 'uuid-minimal',
          lastName: '',
          email: '',
          phone: '',
          companyName: null,
          jobTitle: null,
          city: null,
          country: null,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Clara'), findsOneWidget);
      expect(find.text('C'), findsOneWidget);
      expect(find.text('Contact information'), findsNothing);
      expect(find.text('Work'), findsNothing);
      expect(find.text('Location'), findsNothing);
    });

    testWidgets('renders missing/deleted state with working Back navigation', (
      WidgetTester tester,
    ) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => context.push('/contacts/missing-id'),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/contacts/:localId',
            builder: (context, state) => ContactDetailScreen(
              contactLocalId: state.pathParameters['localId'] ?? '',
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            contactRepositoryProvider.overrideWithValue(mockContactRepo),
          ],
          child: MaterialApp.router(
            theme: AppTheme.light,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      await tester.pump();
      detailController.add(null);
      await tester.pumpAndSettle();

      expect(find.text('Contact not found'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Back to contacts'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Back to contacts'));
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
    });

    testWidgets(
      'renders user-safe database error state without raw SQLite exceptions',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-err'));
        detailController.addError(Exception('SQLITE_CORRUPT secret details'));
        await tester.pumpAndSettle();

        expect(find.text("Couldn't load contact"), findsOneWidget);
        expect(find.text(const StorageFailure().userMessage), findsOneWidget);
        expect(find.textContaining('SQLITE_CORRUPT'), findsNothing);
      },
    );

    testWidgets(
      'renders long Unicode names cleanly on 320px screen with 2.0x text scaling',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          buildSubject(contactLocalId: 'u1', textScaleFactor: 2.0),
        );
        detailController.add(
          _detailContact(
            localId: 'u1',
            firstName: 'आदित्य',
            lastName: 'अत्यंतलंबानिमंत्रणनाम',
            email: 'very.long.email.address.unicode.test@subdomain.example.com',
            phone: '+91 98765-43210',
            companyName: '株式会社テストコーポレーション東京本社',
            jobTitle: 'Principal Architecture Reviewer',
            city: '東京都渋谷区',
            country: '日本',
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('आदित्य अत्यंतलंबानिमंत्रणनाम'), findsOneWidget);
      },
    );

    testWidgets(
      'delete action is hidden during loading, error, and not-found states and visible when loaded',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        await tester.pump();
        expect(find.byTooltip('Delete contact'), findsNothing);

        detailController.add(_detailContact());
        await tester.pumpAndSettle();
        expect(find.byTooltip('Delete contact'), findsOneWidget);

        detailController.add(null);
        await tester.pumpAndSettle();
        expect(find.byTooltip('Delete contact'), findsNothing);

        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-err'));
        detailController.addError(Exception('SQLITE_ERROR'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Delete contact'), findsNothing);
      },
    );

    testWidgets(
      'confirmation dialog shows contact name and Cancel leaves contact untouched',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(_detailContact());
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Delete contact'));
        await tester.pumpAndSettle();

        expect(find.text('Delete contact?'), findsOneWidget);
        expect(find.textContaining('Clara Oswald'), findsAtLeastNWidgets(1));

        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();

        expect(find.text('Delete contact?'), findsNothing);
        expect(find.text('Contact Details'), findsOneWidget);
        verifyNever(() => mockContactRepo.deleteContact(any()));
      },
    );

    testWidgets(
      'confirming delete prevents duplicate calls, navigates back, and removes contact via SQLite stream while preserving search',
      (WidgetTester tester) async {
        final clara = _detailContact(
          localId: 'uuid-clara',
          firstName: 'Clara',
          lastName: 'Oswald',
          email: 'clara@example.com',
        );
        final clark = _detailContact(
          localId: 'uuid-clark',
          firstName: 'Clark',
          lastName: 'Kent',
          email: 'clark@example.com',
        );
        final listStream = StreamController<List<Contact>>.broadcast();
        final searchStream = StreamController<List<Contact>>.broadcast();
        addTearDown(listStream.close);
        addTearDown(searchStream.close);

        when(
          () => mockContactRepo.watchContacts(query: ''),
        ).thenAnswer((_) => listStream.stream);
        when(
          () => mockContactRepo.watchContacts(query: 'clar'),
        ).thenAnswer((_) => searchStream.stream);
        when(
          () => mockContactRepo.searchRemoteAndCache('clar'),
        ).thenAnswer((_) async => const Success<void>(null));
        when(
          () => mockContactRepo.refreshFirstPage(
            limit: AppConstants.defaultPageSize,
          ),
        ).thenAnswer(
          (_) async => const Success(
            PageFetchInfo(
              fetchedCount: 2,
              totalRemote: 2,
              nextSkip: 2,
              hasMore: false,
            ),
          ),
        );

        final deleteGate = Completer<Result<void>>();
        when(
          () => mockContactRepo.deleteContact('uuid-clara'),
        ).thenAnswer((_) => deleteGate.future);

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
        listStream.add([clara, clark]);
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'clar');
        await tester.pump();
        searchStream.add([clara, clark]);
        await tester.pump(AppConstants.searchDebounceDuration);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Clara Oswald'));
        await tester.pump();
        detailController.add(clara);
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Delete contact'));
        await tester.pumpAndSettle();

        final confirmBtn = find.widgetWithText(FilledButton, 'Delete');
        await tester.tap(confirmBtn);
        await tester.pump();
        await tester.tap(confirmBtn, warnIfMissed: false);
        await tester.pump();

        verify(() => mockContactRepo.deleteContact('uuid-clara')).called(1);

        deleteGate.complete(const Success<void>(null));
        await tester.pump();
        searchStream.add([clark]);
        await tester.pumpAndSettle();

        expect(find.text('Contacts Manager'), findsOneWidget);
        expect(find.text('clar'), findsOneWidget);
        expect(find.text('Clara Oswald'), findsNothing);
        expect(find.text('Clark Kent'), findsOneWidget);
      },
    );

    testWidgets(
      'failed deletion closes dialog, stays on detail screen, and shows sanitized error',
      (WidgetTester tester) async {
        when(
          () => mockContactRepo.deleteContact('uuid-1'),
        ).thenAnswer((_) async => const FailureResult(StorageFailure()));

        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(_detailContact());
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Delete contact'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Delete contact?'), findsNothing);
        expect(find.text('Contact Details'), findsOneWidget);
        expect(find.text(const StorageFailure().userMessage), findsOneWidget);
        expect(find.textContaining('SQLITE'), findsNothing);
      },
    );

    testWidgets(
      'confirmation dialog renders cleanly on 320px width and 2.0x text scale without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          buildSubject(contactLocalId: 'uuid-1', textScaleFactor: 2.0),
        );
        detailController.add(
          _detailContact(
            firstName: 'आदित्य',
            lastName: 'अत्यंतलंबानिमंत्रणनाम',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Delete contact'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Delete contact?'), findsOneWidget);
      },
    );

    testWidgets(
      'displays and reactively updates contact sync status badge on detail screen',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(
          _detailContact().copyWith(syncStatus: SyncStatus.pending),
        );
        await tester.pumpAndSettle();

        expect(find.text('Pending'), findsOneWidget);

        detailController.add(
          _detailContact().copyWith(syncStatus: SyncStatus.inFlight),
        );
        await tester.pumpAndSettle();
        expect(find.text('Syncing'), findsOneWidget);

        detailController.add(
          _detailContact().copyWith(syncStatus: SyncStatus.failed),
        );
        await tester.pumpAndSettle();
        expect(find.text('Failed'), findsOneWidget);

        detailController.add(
          _detailContact().copyWith(syncStatus: SyncStatus.localOnly),
        );
        await tester.pumpAndSettle();
        expect(find.text('Local only'), findsOneWidget);

        detailController.add(
          _detailContact().copyWith(syncStatus: SyncStatus.synced),
        );
        await tester.pumpAndSettle();
        expect(find.text('Synced'), findsOneWidget);
      },
    );

    testWidgets(
      'minimal contact shows No additional details added card and Add details navigates to edit route',
      (WidgetTester tester) async {
        final minimal = _detailContact(
          localId: 'uuid-min',
          firstName: 'Solo',
          lastName: '',
          email: '',
          phone: '',
          companyName: null,
          jobTitle: null,
          city: null,
          country: null,
        );
        when(
          () => mockContactRepo.watchContactById('uuid-min'),
        ).thenAnswer((_) => Stream.value(minimal));

        final router = GoRouter(
          initialLocation: AppRoutes.contactDetailPath('uuid-min'),
          routes: [
            GoRoute(
              path: AppRoutes.home,
              builder: (_, _) => const Scaffold(body: Text('Home')),
            ),
            GoRoute(
              path: AppRoutes.contactDetail,
              builder: (_, state) => ContactDetailScreen(
                contactLocalId: state.pathParameters['localId'] ?? '',
              ),
            ),
            GoRoute(
              path: AppRoutes.contactEdit,
              builder: (_, state) => Scaffold(
                body: Text('Edit route: ${state.pathParameters['localId']}'),
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              contactRepositoryProvider.overrideWithValue(mockContactRepo),
              syncRepositoryProvider.overrideWithValue(mockSyncRepo),
              connectivityServiceProvider.overrideWithValue(mockConnectivity),
            ],
            child: MaterialApp.router(
              theme: AppTheme.light,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('No additional details added'), findsOneWidget);
        expect(find.text('Add details'), findsOneWidget);

        await tester.tap(find.text('Add details'));
        await tester.pumpAndSettle();
        expect(find.text('Edit route: uuid-min'), findsOneWidget);
      },
    );

    testWidgets(
      'constrains detail cards to 680px centered on 1024x768 and renders cleanly at 320px/2.0x',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(_detailContact());
        await tester.pumpAndSettle();

        expect(find.text('No additional details added'), findsNothing);
        final cardRect = tester.getRect(find.byType(Card).first);
        expect(cardRect.width, lessThanOrEqualTo(680));
        expect(cardRect.left, greaterThan(150));

        // Re-verify 320x568 with 2.0x textScale on minimal contact.
        tester.view.physicalSize = const Size(320, 568);
        await tester.pumpWidget(
          buildSubject(contactLocalId: 'uuid-1', textScaleFactor: 2.0),
        );
        detailController.add(
          _detailContact(
            firstName: 'Minimal',
            lastName: '',
            email: '',
            phone: '',
            companyName: null,
            jobTitle: null,
            city: null,
            country: null,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('No additional details added'), findsOneWidget);
      },
    );

    testWidgets(
      'shows Retry sync only for failed contacts, prevents duplicate taps, and updates reactively on retry',
      (WidgetTester tester) async {
        for (final status in [
          SyncStatus.synced,
          SyncStatus.localOnly,
          SyncStatus.pending,
          SyncStatus.inFlight,
        ]) {
          await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
          detailController.add(_detailContact().copyWith(syncStatus: status));
          await tester.pumpAndSettle();
          expect(find.text('Retry sync'), findsNothing);
        }

        final retryGate = Completer<void>();
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);
        when(
          () => mockSyncRepo.retryContactSync('uuid-1'),
        ).thenAnswer((_) => retryGate.future);

        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(
          _detailContact().copyWith(
            syncStatus: SyncStatus.failed,
            lastSyncError: 'Server temporarily unavailable.',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Failed'), findsOneWidget);
        expect(find.text('Server temporarily unavailable.'), findsOneWidget);
        expect(find.text('Retry sync'), findsOneWidget);

        await tester.tap(find.text('Retry sync'));
        await tester.pump();
        expect(find.text('Retrying...'), findsOneWidget);

        // Duplicate tap while retrying is ignored.
        await tester.tap(find.text('Retrying...'), warnIfMissed: false);
        await tester.pump();
        verify(() => mockSyncRepo.retryContactSync('uuid-1')).called(1);

        retryGate.complete();
        detailController.add(
          _detailContact().copyWith(
            syncStatus: SyncStatus.synced,
            clearLastSyncError: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Synced'), findsOneWidget);
        expect(find.text('Retry sync'), findsNothing);
      },
    );

    testWidgets(
      'surfaces safe retry failure message without losing contact when offline',
      (WidgetTester tester) async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => false);

        await tester.pumpWidget(buildSubject(contactLocalId: 'uuid-1'));
        detailController.add(
          _detailContact().copyWith(syncStatus: SyncStatus.failed),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Retry sync'));
        await tester.pumpAndSettle();

        expect(find.text('Clara Oswald'), findsOneWidget);
        expect(find.text(const NetworkFailure().userMessage), findsOneWidget);
        verifyNever(() => mockSyncRepo.retryContactSync(any()));
      },
    );
  });
}
