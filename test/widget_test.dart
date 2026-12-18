import 'package:contacts_manager/app/app.dart';
import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockConnectivityService extends Mock implements ConnectivityService {}

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

const _emptySummary = SyncRunSummary(
  attemptedCount: 0,
  succeededCount: 0,
  failedCount: 0,
  skippedBackoffCount: 0,
  abortedDueToNetwork: false,
);

void main() {
  late _MockConnectivityService mockConnectivity;
  late _MockContactRepository mockContactRepo;
  late _MockSyncRepository mockSyncRepo;

  setUp(() {
    mockConnectivity = _MockConnectivityService();
    mockContactRepo = _MockContactRepository();
    mockSyncRepo = _MockSyncRepository();

    when(
      () => mockConnectivity.onConnectivityChanged,
    ).thenAnswer((_) => const Stream<bool>.empty());
    when(
      () => mockConnectivity.hasNetworkTransport(),
    ).thenAnswer((_) async => false);
    when(
      () => mockContactRepo.watchContacts(query: any(named: 'query')),
    ).thenAnswer((_) => Stream.value(const <Contact>[]));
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
      () => mockSyncRepo.syncPendingOperations(
        ignoreBackoff: any(named: 'ignoreBackoff'),
      ),
    ).thenAnswer((_) async => _emptySummary);
  });

  Widget buildSubject() => ProviderScope(
    overrides: [
      connectivityServiceProvider.overrideWithValue(mockConnectivity),
      contactRepositoryProvider.overrideWithValue(mockContactRepo),
      syncRepositoryProvider.overrideWithValue(mockSyncRepo),
    ],
    child: const ContactsManagerApp(),
  );

  testWidgets(
    'ContactsManagerApp bootstraps with ProviderScope, triggers initial sync once, and syncs on resume',
    (WidgetTester tester) async {
      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('Contacts Manager'), findsOneWidget);
      verify(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      ).called(1);

      // Re-pumping the widget tree must not trigger duplicate startup syncs.
      await tester.pump();
      verifyNever(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      );

      // Non-resumed lifecycle transitions do not trigger sync.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      verifyNever(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      );

      // Returning to resumed triggers a fresh sync pass.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      verify(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      ).called(1);
    },
  );

  testWidgets(
    'disposing ContactsManagerApp detaches lifecycle observer cleanly',
    (WidgetTester tester) async {
      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      verify(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      ).called(1);

      // Unmount the app and simulate resume -> detached observer must not fire.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      verifyNever(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      );
    },
  );

  testWidgets(
    'sync failure on startup or resume does not crash the application',
    (WidgetTester tester) async {
      when(
        () => mockSyncRepo.syncPendingOperations(
          ignoreBackoff: any(named: 'ignoreBackoff'),
        ),
      ).thenAnswer((_) async => throw StateError('Simulated sync error'));

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('Contacts Manager'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('Contacts Manager'), findsOneWidget);
      verify(
        () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
      ).called(2);
    },
  );
}
