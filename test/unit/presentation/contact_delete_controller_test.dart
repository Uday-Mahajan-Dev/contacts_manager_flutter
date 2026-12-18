import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/presentation/controllers/contact_delete_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

void main() {
  late _MockContactRepository mockContactRepo;
  late _MockSyncRepository mockSyncRepo;
  late _MockConnectivityService mockConnectivity;

  setUp(() {
    mockContactRepo = _MockContactRepository();
    mockSyncRepo = _MockSyncRepository();
    mockConnectivity = _MockConnectivityService();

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

  group('ContactDeleteController', () {
    test(
      '1: deletes contact locally when offline without calling sync',
      () async {
        when(
          () => mockContactRepo.deleteContact('uuid-1'),
        ).thenAnswer((_) async => const Success<void>(null));

        final container = createContainer();
        final sub = container.listen(
          contactDeleteControllerProvider('uuid-1'),
          (_, _) {},
        );
        addTearDown(sub.close);

        final deleted = await container
            .read(contactDeleteControllerProvider('uuid-1').notifier)
            .deleteContact();

        expect(deleted, isTrue);
        final state = container.read(contactDeleteControllerProvider('uuid-1'));
        expect(state.isDeleting, isFalse);
        expect(state.deleteFailure, isNull);
        verify(() => mockContactRepo.deleteContact('uuid-1')).called(1);
        verifyNever(
          () => mockSyncRepo.syncPendingOperations(
            ignoreBackoff: any(named: 'ignoreBackoff'),
          ),
        );
      },
    );

    test(
      '2 & 3: online deletion wakes sync non-blockingly and returns true before sync completes',
      () async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);
        when(
          () => mockContactRepo.deleteContact('uuid-1'),
        ).thenAnswer((_) async => const Success<void>(null));

        final syncGate = Completer<SyncRunSummary>();
        final syncStarted = Completer<void>();
        when(
          () => mockSyncRepo.syncPendingOperations(
            ignoreBackoff: any(named: 'ignoreBackoff'),
          ),
        ).thenAnswer((_) {
          if (!syncStarted.isCompleted) {
            syncStarted.complete();
          }
          return syncGate.future;
        });

        final container = createContainer();
        final sub = container.listen(
          contactDeleteControllerProvider('uuid-1'),
          (_, _) {},
        );
        addTearDown(sub.close);

        // Must resolve true immediately without waiting for syncGate.
        final deleted = await container
            .read(contactDeleteControllerProvider('uuid-1').notifier)
            .deleteContact();

        expect(deleted, isTrue);
        await syncStarted.future;
        verify(
          () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
        ).called(1);

        syncGate.complete(
          const SyncRunSummary(
            attemptedCount: 1,
            succeededCount: 1,
            failedCount: 0,
            skippedBackoffCount: 0,
            abortedDueToNetwork: false,
          ),
        );
      },
    );

    test('4: prevents duplicate concurrent delete submissions', () async {
      final completer = Completer<Result<void>>();
      when(
        () => mockContactRepo.deleteContact('uuid-1'),
      ).thenAnswer((_) => completer.future);

      final container = createContainer();
      final sub = container.listen(
        contactDeleteControllerProvider('uuid-1'),
        (_, _) {},
      );
      addTearDown(sub.close);

      final notifier = container.read(
        contactDeleteControllerProvider('uuid-1').notifier,
      );

      final firstCall = notifier.deleteContact();
      expect(
        container.read(contactDeleteControllerProvider('uuid-1')).isDeleting,
        isTrue,
      );
      final secondCall = await notifier.deleteContact();
      expect(secondCall, isFalse);

      completer.complete(const Success<void>(null));
      expect(await firstCall, isTrue);
      verify(() => mockContactRepo.deleteContact('uuid-1')).called(1);
    });

    test(
      '5 & 6: surfaces StorageFailure and contact_not_found cleanly',
      () async {
        when(
          () => mockContactRepo.deleteContact('uuid-err'),
        ).thenAnswer((_) async => const FailureResult(StorageFailure()));
        when(() => mockContactRepo.deleteContact('uuid-missing')).thenAnswer(
          (_) async => const FailureResult(
            ValidationFailure(
              userMessage: 'Contact was not found.',
              code: 'contact_not_found',
            ),
          ),
        );

        final container = createContainer();
        final subErr = container.listen(
          contactDeleteControllerProvider('uuid-err'),
          (_, _) {},
        );
        final subMissing = container.listen(
          contactDeleteControllerProvider('uuid-missing'),
          (_, _) {},
        );
        addTearDown(subErr.close);
        addTearDown(subMissing.close);

        final errResult = await container
            .read(contactDeleteControllerProvider('uuid-err').notifier)
            .deleteContact();
        expect(errResult, isFalse);
        final errState = container.read(
          contactDeleteControllerProvider('uuid-err'),
        );
        expect(errState.isDeleting, isFalse);
        expect(errState.deleteFailure, isA<StorageFailure>());

        final missingResult = await container
            .read(contactDeleteControllerProvider('uuid-missing').notifier)
            .deleteContact();
        expect(missingResult, isFalse);
        final missingState = container.read(
          contactDeleteControllerProvider('uuid-missing'),
        );
        expect(missingState.isDeleting, isFalse);
        expect(missingState.deleteFailure, isA<ValidationFailure>());
        expect(missingState.deleteFailure?.code, 'contact_not_found');
      },
    );

    test(
      '7 & 8: disposal during async deletion does not throw or trigger sync',
      () async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);

        final deleteGate = Completer<Result<void>>();
        when(
          () => mockContactRepo.deleteContact('uuid-1'),
        ).thenAnswer((_) => deleteGate.future);

        final container = ProviderContainer(
          overrides: [
            contactRepositoryProvider.overrideWithValue(mockContactRepo),
            syncRepositoryProvider.overrideWithValue(mockSyncRepo),
            connectivityServiceProvider.overrideWithValue(mockConnectivity),
          ],
        );

        final sub = container.listen(
          contactDeleteControllerProvider('uuid-1'),
          (_, _) {},
        );
        final deleteFuture = container
            .read(contactDeleteControllerProvider('uuid-1').notifier)
            .deleteContact();

        // Dispose container before deleteContact completes.
        sub.close();
        container.dispose();

        deleteGate.complete(const Success<void>(null));
        expect(await deleteFuture, isFalse);
        await Future<void>.delayed(Duration.zero);
        verifyNever(
          () => mockSyncRepo.syncPendingOperations(
            ignoreBackoff: any(named: 'ignoreBackoff'),
          ),
        );
      },
    );
  });
}
