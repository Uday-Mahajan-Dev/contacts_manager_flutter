import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/usecases/delete_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/load_contacts_page_usecase.dart';
import 'package:contacts_manager/domain/usecases/save_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/search_contacts_usecase.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:contacts_manager/domain/usecases/watch_contacts_usecase.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

void main() {
  group('AppConstants', () {
    test('defines typed pagination and search debounce defaults', () {
      expect(AppConstants.defaultPageSize, 20);
      expect(
        AppConstants.searchDebounceDuration,
        const Duration(milliseconds: 350),
      );
    });
  });

  group('Use-case Riverpod providers', () {
    test(
      'wire all six domain use cases without duplicate repositories or DBs',
      () {
        final mockContactRepo = _MockContactRepository();
        final mockSyncRepo = _MockSyncRepository();

        final container = ProviderContainer(
          overrides: [
            contactRepositoryProvider.overrideWithValue(mockContactRepo),
            syncRepositoryProvider.overrideWithValue(mockSyncRepo),
          ],
        );
        addTearDown(container.dispose);

        expect(
          container.read(watchContactsUseCaseProvider),
          isA<WatchContactsUseCase>(),
        );
        expect(
          container.read(loadContactsPageUseCaseProvider),
          isA<LoadContactsPageUseCase>(),
        );
        expect(
          container.read(searchContactsUseCaseProvider),
          isA<SearchContactsUseCase>(),
        );
        expect(
          container.read(saveContactUseCaseProvider),
          isA<SaveContactUseCase>(),
        );
        expect(
          container.read(deleteContactUseCaseProvider),
          isA<DeleteContactUseCase>(),
        );
        expect(
          container.read(syncPendingOperationsUseCaseProvider),
          isA<SyncPendingOperationsUseCase>(),
        );

        // Re-reading providers resolves identical cached instances.
        expect(
          identical(
            container.read(watchContactsUseCaseProvider),
            container.read(watchContactsUseCaseProvider),
          ),
          isTrue,
        );
        expect(
          identical(
            container.read(syncPendingOperationsUseCaseProvider),
            container.read(syncPendingOperationsUseCaseProvider),
          ),
          isTrue,
        );
      },
    );

    test(
      'default syncRepositoryProvider shares single AppDatabase instance',
      () async {
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWith((ref) {
              final testDb = AppDatabase.forTesting(NativeDatabase.memory());
              ref.onDispose(testDb.close);
              return testDb;
            }),
            connectivityServiceProvider.overrideWith((ref) {
              final mockConnectivity = _MockConnectivityService();
              when(
                () => mockConnectivity.onConnectivityChanged,
              ).thenAnswer((_) => const Stream<bool>.empty());
              when(
                () => mockConnectivity.hasNetworkTransport(),
              ).thenAnswer((_) async => false);
              return mockConnectivity;
            }),
          ],
        );
        addTearDown(container.dispose);

        final db1 = container.read(appDatabaseProvider);
        final db2 = container.read(appDatabaseProvider);
        expect(identical(db1, db2), isTrue);

        final syncUseCase = container.read(
          syncPendingOperationsUseCaseProvider,
        );
        final summary = await syncUseCase.syncAll();
        expect(
          summary,
          const SyncRunSummary(
            attemptedCount: 0,
            succeededCount: 0,
            failedCount: 0,
            skippedBackoffCount: 0,
            abortedDueToNetwork: false,
          ),
        );
      },
    );
  });

  group('connectivityStatusProvider', () {
    test(
      'emits initial transport state, distinct updates, and cancels on dispose',
      () async {
        final mockConnectivity = _MockConnectivityService();
        var subscriptionCancelled = false;
        final controller = StreamController<bool>.broadcast(
          onCancel: () {
            subscriptionCancelled = true;
          },
        );

        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);
        when(
          () => mockConnectivity.onConnectivityChanged,
        ).thenAnswer((_) => controller.stream);

        final container = ProviderContainer(
          overrides: [
            connectivityServiceProvider.overrideWithValue(mockConnectivity),
          ],
        );

        final emitted = <bool>[];
        final sub = container.listen<AsyncValue<bool>>(
          connectivityStatusProvider,
          (previous, next) {
            next.whenData(emitted.add);
          },
          fireImmediately: true,
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        controller.add(true); // duplicate of initial -> deduplicated
        controller.add(false);
        controller.add(false); // duplicate -> deduplicated
        controller.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(emitted, [true, false, true]);

        sub.close();
        container.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(subscriptionCancelled, isTrue);
        await controller.close();
      },
    );

    test(
      'falls back safely to false on initial check and stream errors',
      () async {
        final mockConnectivity = _MockConnectivityService();
        final controller = StreamController<bool>.broadcast();

        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenThrow(StateError('Platform plugin unavailable'));
        when(
          () => mockConnectivity.onConnectivityChanged,
        ).thenAnswer((_) => controller.stream);

        final container = ProviderContainer(
          overrides: [
            connectivityServiceProvider.overrideWithValue(mockConnectivity),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await controller.close();
        });

        final values = <AsyncValue<bool>>[];
        container.listen<AsyncValue<bool>>(
          connectivityStatusProvider,
          (previous, next) => values.add(next),
          fireImmediately: true,
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        controller.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        controller.addError(StateError('Connectivity stream failure'));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final dataValues = values
            .where((v) => v.hasValue)
            .map((v) => v.requireValue)
            .toList();
        expect(dataValues, [false, true, false]);
        expect(values.any((v) => v.hasError), isFalse);
      },
    );
  });
}
