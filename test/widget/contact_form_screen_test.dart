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
import 'package:contacts_manager/presentation/screens/contact_form_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

Contact _makeContact({
  required String localId,
  int? remoteId,
  ContactOrigin origin = ContactOrigin.local,
  String firstName = 'Ada',
  String lastName = 'Lovelace',
  String email = 'ada@example.com',
  String phone = '+44 20 7946 0958',
  String? companyName = 'Analytical Engines',
  String? jobTitle = 'Mathematician',
  String? city = 'London',
  String? country = 'United Kingdom',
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
    companyName: companyName,
    jobTitle: jobTitle,
    city: city,
    country: country,
    syncStatus: origin == ContactOrigin.local
        ? SyncStatus.pending
        : SyncStatus.synced,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const ContactDraft(
        firstName: 'Fallback',
        email: 'fallback@example.com',
        phone: '+1 555-0100',
      ),
    );
  });

  late _MockContactRepository mockContactRepo;
  late _MockSyncRepository mockSyncRepo;
  late _MockConnectivityService mockConnectivity;
  late StreamController<List<Contact>> listStream;
  late StreamController<Contact?> detailStream;

  setUp(() {
    mockContactRepo = _MockContactRepository();
    mockSyncRepo = _MockSyncRepository();
    mockConnectivity = _MockConnectivityService();
    listStream = StreamController<List<Contact>>.broadcast();
    detailStream = StreamController<Contact?>.broadcast();

    when(
      () => mockContactRepo.watchContacts(query: any(named: 'query')),
    ).thenAnswer((_) => listStream.stream);
    when(
      () => mockContactRepo.watchContactById(any()),
    ).thenAnswer((_) => detailStream.stream);
    when(
      () =>
          mockContactRepo.refreshFirstPage(limit: AppConstants.defaultPageSize),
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
    await listStream.close();
    await detailStream.close();
  });

  Widget buildIsolatedForm({
    String? contactLocalId,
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
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScaleFactor)),
          child: ContactFormScreen(contactLocalId: contactLocalId),
        ),
      ),
    );
  }

  group('ContactFormScreen widget tests', () {
    testWidgets(
      'renders New Contact form, validates required/email/phone fields without losing inputs',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildIsolatedForm());
        await tester.pumpAndSettle();

        expect(find.text('New Contact'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Save'), findsOneWidget);
        expect(find.widgetWithText(OutlinedButton, 'Cancel'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextFormField, 'Email'),
          'not-an-email',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Phone'),
          '123',
        );
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(find.text('Name is required.'), findsOneWidget);
        expect(find.text('Enter a valid email address.'), findsOneWidget);
        expect(
          find.text('Phone number must contain 7 to 15 digits.'),
          findsOneWidget,
        );
        expect(find.text('not-an-email'), findsOneWidget);
        expect(find.text('123'), findsOneWidget);
        verifyNever(() => mockContactRepo.createContact(any()));
      },
    );

    testWidgets('shows saving indicator and blocks double tap submission', (
      WidgetTester tester,
    ) async {
      final completer = Completer<Result<Contact>>();
      when(
        () => mockContactRepo.createContact(any()),
      ).thenAnswer((_) => completer.future);

      await tester.pumpWidget(buildIsolatedForm());
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'First name *'),
        'Ada',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Email'),
        'ada@example.com',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone'),
        '+44 20 7946 0958',
      );

      final saveFinder = find.widgetWithText(FilledButton, 'Save');
      await tester.ensureVisible(saveFinder);
      await tester.tap(saveFinder);
      await tester.pump();

      expect(find.text('Saving...'), findsOneWidget);
      final savingButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Saving...'),
      );
      expect(savingButton.onPressed, isNull);
      await tester.tap(find.widgetWithText(FilledButton, 'Saving...'));
      await tester.pump();

      verify(() => mockContactRepo.createContact(any())).called(1);

      completer.complete(Success(_makeContact(localId: 'uuid-1')));
      await tester.pumpAndSettle();
    });

    testWidgets(
      'stays on form with preserved inputs on local storage failure',
      (WidgetTester tester) async {
        when(
          () => mockContactRepo.createContact(any()),
        ).thenAnswer((_) async => const FailureResult(StorageFailure()));

        await tester.pumpWidget(buildIsolatedForm());
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextFormField, 'First name *'),
          'Grace',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Email'),
          'grace@example.com',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Phone'),
          '+1 555-0199',
        );

        final saveFinder = find.widgetWithText(FilledButton, 'Save');
        await tester.ensureVisible(saveFinder);
        await tester.tap(saveFinder);
        await tester.pumpAndSettle();

        expect(find.text('New Contact'), findsOneWidget);
        expect(find.text(const StorageFailure().userMessage), findsOneWidget);
        expect(find.text('Grace'), findsOneWidget);
        expect(find.text('grace@example.com'), findsOneWidget);
      },
    );

    testWidgets(
      'prefills Edit Contact from SQLite and handles missing contact safely',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildIsolatedForm(contactLocalId: 'uuid-1'));
        expect(find.text('Loading contact...'), findsOneWidget);

        detailStream.add(_makeContact(localId: 'uuid-1'));
        await tester.pumpAndSettle();

        expect(find.text('Edit Contact'), findsOneWidget);
        expect(find.text('Ada'), findsOneWidget);
        expect(find.text('Lovelace'), findsOneWidget);
        expect(find.text('Analytical Engines'), findsOneWidget);
        expect(find.text('London'), findsOneWidget);

        // Contact deleted externally during edit -> surfaces safe missing state.
        detailStream.add(null);
        await tester.pumpAndSettle();
        expect(find.text('Contact not found'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Back'), findsOneWidget);
      },
    );

    testWidgets(
      'renders Unicode names cleanly on 320px width and 2.0x text scale without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          buildIsolatedForm(contactLocalId: 'uuid-uni', textScaleFactor: 2.0),
        );
        detailStream.add(
          _makeContact(
            localId: 'uuid-uni',
            firstName: 'आदित्य',
            lastName: 'अत्यंतलंबानिमंत्रणनाम',
            email: 'aditya.unicode@subdomain.example.com',
            phone: '+91 98765-43210',
            companyName: '株式会社テストコーポレーション東京本社',
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('आदित्य'), findsOneWidget);
      },
    );

    testWidgets(
      'allows creating and editing a contact with no email and no phone when firstName is provided',
      (WidgetTester tester) async {
        final createdNoOptional = _makeContact(
          localId: 'uuid-min',
          firstName: 'Mononym',
          lastName: '',
          email: '',
          phone: '',
        );
        when(
          () => mockContactRepo.createContact(any()),
        ).thenAnswer((_) async => Success(createdNoOptional));
        when(
          () => mockContactRepo.updateContact('uuid-min', any()),
        ).thenAnswer((_) async => Success(createdNoOptional));

        await tester.pumpWidget(buildIsolatedForm());
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextFormField, 'First name *'),
          'Mononym',
        );
        final saveFinder = find.widgetWithText(FilledButton, 'Save');
        await tester.ensureVisible(saveFinder);
        await tester.tap(saveFinder);
        await tester.pumpAndSettle();

        final capturedCreate =
            verify(
                  () => mockContactRepo.createContact(captureAny()),
                ).captured.single
                as ContactDraft;
        expect(capturedCreate.firstName, 'Mononym');
        expect(capturedCreate.email, isNull);
        expect(capturedCreate.phone, isNull);

        // Edit with blank email and phone also succeeds.
        await tester.pumpWidget(buildIsolatedForm(contactLocalId: 'uuid-min'));
        detailStream.add(createdNoOptional);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextFormField, 'First name *'),
          'MononymEdited',
        );
        final editSaveFinder = find.widgetWithText(FilledButton, 'Save');
        await tester.ensureVisible(editSaveFinder);
        await tester.tap(editSaveFinder);
        await tester.pumpAndSettle();

        final capturedUpdate =
            verify(
                  () => mockContactRepo.updateContact('uuid-min', captureAny()),
                ).captured.single
                as ContactDraft;
        expect(capturedUpdate.firstName, 'MononymEdited');
        expect(capturedUpdate.email, isNull);
        expect(capturedUpdate.phone, isNull);
      },
    );
  });

  group('Phase 7.5 navigation integration tests', () {
    testWidgets(
      'list FAB opens New Contact, local save pops back without waiting for sync and preserves search state',
      (WidgetTester tester) async {
        final existing = _makeContact(
          localId: 'c1',
          firstName: 'Emily',
          lastName: 'Stone',
          email: 'emily@example.com',
          phone: '+1 555-0101',
        );
        final created = _makeContact(
          localId: 'c2',
          firstName: 'Emily',
          lastName: 'Created',
          email: 'emily.created@example.com',
          phone: '+1 555-0102',
        );
        final emilyStream = StreamController<List<Contact>>.broadcast();
        addTearDown(emilyStream.close);

        when(
          () => mockContactRepo.watchContacts(query: 'emily'),
        ).thenAnswer((_) => emilyStream.stream);
        when(
          () => mockContactRepo.searchRemoteAndCache('emily'),
        ).thenAnswer((_) async => const Success<void>(null));
        when(
          () => mockContactRepo.createContact(any()),
        ).thenAnswer((_) async => Success(created));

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
        listStream.add([existing]);
        await tester.pumpAndSettle();

        // Filter list first.
        await tester.enterText(find.byType(TextField), 'emily');
        await tester.pump();
        emilyStream.add([existing]);
        await tester.pump(AppConstants.searchDebounceDuration);
        await tester.pumpAndSettle();

        // Tap Create FAB -> opens New Contact.
        await tester.tap(find.byTooltip('Add contact'));
        await tester.pumpAndSettle();
        expect(find.text('New Contact'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextFormField, 'First name *'),
          'Emily',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Last name'),
          'Created',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Email'),
          'emily.created@example.com',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Phone'),
          '+1 555-0102',
        );

        final saveFinder = find.widgetWithText(FilledButton, 'Save');
        await tester.ensureVisible(saveFinder);
        await tester.tap(saveFinder);
        await tester.pump();
        emilyStream.add([created, existing]);
        await tester.pumpAndSettle();

        expect(find.text('Contacts Manager'), findsOneWidget);
        expect(find.text('Synced successfully'), findsNothing);
        expect(find.text('emily'), findsOneWidget);
        expect(find.text('Emily Created'), findsOneWidget);
      },
    );

    testWidgets(
      'detail edit action opens Edit Contact and save returns to updated Contact Details; Cancel aborts without saving',
      (WidgetTester tester) async {
        final initial = _makeContact(
          localId: 'remote_7',
          remoteId: 7,
          origin: ContactOrigin.remote,
          firstName: 'Liam',
          lastName: 'Chen',
          email: 'liam@example.com',
          phone: '+1 555-0107',
        );
        final updated = _makeContact(
          localId: 'remote_7',
          remoteId: 7,
          origin: ContactOrigin.remote,
          firstName: 'Liam',
          lastName: 'Chen-Updated',
          email: 'liam.new@example.com',
          phone: '+1 555-0107',
        );

        when(
          () => mockContactRepo.updateContact('remote_7', any()),
        ).thenAnswer((_) async => Success(updated));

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
        listStream.add([initial]);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Liam Chen'));
        await tester.pump();
        detailStream.add(initial);
        await tester.pumpAndSettle();

        expect(find.text('Contact Details'), findsOneWidget);
        await tester.tap(find.byTooltip('Edit contact'));
        await tester.pump();
        detailStream.add(initial);
        await tester.pumpAndSettle();

        expect(find.text('Edit Contact'), findsOneWidget);

        // Cancel returns cleanly without mutating repository.
        final cancelFinder = find.widgetWithText(OutlinedButton, 'Cancel');
        await tester.ensureVisible(cancelFinder);
        await tester.tap(cancelFinder);
        await tester.pump();
        detailStream.add(initial);
        await tester.pumpAndSettle();
        verifyNever(() => mockContactRepo.updateContact(any(), any()));
        expect(find.text('Contact Details'), findsOneWidget);

        // Re-open edit and save updated contact.
        await tester.tap(find.byTooltip('Edit contact'));
        await tester.pump();
        detailStream.add(initial);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextFormField, 'Last name'),
          'Chen-Updated',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Email'),
          'liam.new@example.com',
        );
        final saveFinder = find.widgetWithText(FilledButton, 'Save');
        await tester.ensureVisible(saveFinder);
        await tester.tap(saveFinder);
        await tester.pump();
        detailStream.add(updated);
        await tester.pumpAndSettle();

        expect(find.text('Contact Details'), findsOneWidget);
        expect(find.text('Liam Chen-Updated'), findsOneWidget);
        expect(find.text('liam.new@example.com'), findsOneWidget);
      },
    );

    testWidgets(
      'direct navigation to missing edit route shows safe Contact not found state',
      (WidgetTester tester) async {
        final router = GoRouter(
          initialLocation: AppRoutes.contactEditPath('missing-id'),
          routes: createAppRouter().configuration.routes,
        );
        addTearDown(router.dispose);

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
        await tester.pump();
        detailStream.add(null);
        await tester.pumpAndSettle();

        expect(find.text('Contact not found'), findsOneWidget);
      },
    );

    testWidgets(
      'groups fields into Identity, Contact, and Work & Location cards and constrains width to 680px on 1024x768',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(buildIsolatedForm());
        await tester.pumpAndSettle();

        expect(find.text('Identity'), findsOneWidget);
        expect(find.text('Contact'), findsOneWidget);
        expect(find.text('Work & Location'), findsOneWidget);
        expect(find.byType(Card), findsNWidgets(3));

        final scrollView = tester.widget<SingleChildScrollView>(
          find.byType(SingleChildScrollView),
        );
        expect(
          scrollView.keyboardDismissBehavior,
          ScrollViewKeyboardDismissBehavior.onDrag,
        );

        final cardRect = tester.getRect(find.byType(Card).first);
        expect(cardRect.width, lessThanOrEqualTo(680));
        expect(cardRect.left, greaterThan(150));
      },
    );

    testWidgets(
      'unsaved-changes guard: clean exits immediately, dirty prompts Keep editing / Discard on Back and Cancel',
      (WidgetTester tester) async {
        final router = GoRouter(
          initialLocation: AppRoutes.home,
          routes: [
            GoRoute(
              path: AppRoutes.home,
              builder: (context, _) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () =>
                        GoRouter.of(context).push(AppRoutes.contactNew),
                    child: const Text('Open New'),
                  ),
                ),
              ),
            ),
            GoRoute(
              path: AppRoutes.contactNew,
              builder: (_, _) => const ContactFormScreen(),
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

        // 1. Clean form -> Back exits immediately with no dialog.
        await tester.tap(find.text('Open New'));
        await tester.pumpAndSettle();
        expect(find.text('New Contact'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsNothing);
        expect(find.text('Open New'), findsOneWidget);

        // 2. Dirty form -> Back shows Discard dialog -> Keep editing stays on form.
        await tester.tap(find.text('Open New'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).at(0), 'Maya');
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tester.tap(find.text('Keep editing'));
        await tester.pumpAndSettle();
        expect(find.text('New Contact'), findsOneWidget);
        expect(find.text('Maya'), findsOneWidget);

        // 3. Dirty form -> Cancel shows Discard dialog -> Discard exits.
        await tester.ensureVisible(find.text('Cancel'));
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(find.text('Open New'), findsOneWidget);
      },
    );

    testWidgets(
      'edit mode ignores unchanged prefilled values on Back and prompts only when modified',
      (WidgetTester tester) async {
        final existing = _makeContact(
          localId: 'uuid-edit-guard',
          firstName: 'Ada',
          lastName: 'Lovelace',
          email: 'ada@example.com',
          phone: '+1 555-0101',
        );
        when(
          () => mockContactRepo.watchContactById('uuid-edit-guard'),
        ).thenAnswer((_) => Stream.value(existing));

        final router = GoRouter(
          initialLocation: AppRoutes.home,
          routes: [
            GoRoute(
              path: AppRoutes.home,
              builder: (context, _) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => GoRouter.of(
                      context,
                    ).push(AppRoutes.contactEditPath('uuid-edit-guard')),
                    child: const Text('Open Edit'),
                  ),
                ),
              ),
            ),
            GoRoute(
              path: AppRoutes.contactEdit,
              builder: (_, state) => ContactFormScreen(
                contactLocalId: state.pathParameters['localId'],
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

        // Unchanged prefilled edit form -> Back exits immediately.
        await tester.tap(find.text('Open Edit'));
        await tester.pumpAndSettle();
        expect(find.text('Edit Contact'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsNothing);
        expect(find.text('Open Edit'), findsOneWidget);

        // Modified edit form -> Back prompts Discard changes?.
        await tester.tap(find.text('Open Edit'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextFormField).at(0),
          'Ada Modified',
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(find.text('Open Edit'), findsOneWidget);
      },
    );
  });
}
