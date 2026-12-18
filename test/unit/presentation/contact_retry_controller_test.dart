import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/presentation/controllers/contact_retry_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

void main() {
  late _MockSyncRepository mockSyncRepo;
  late _MockConnectivityService mockConnectivity;

  setUp(() {
    mockSyncRepo = _MockSyncRepository();
    mockConnectivity = _MockConnectivityService();
    when(
      () => mockConnectivity.hasNetworkTransport(),
    ).thenAnswer((_) async => true);
  });

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      overrides: [
        syncRepositoryProvider.overrideWithValue(mockSyncRepo),
        connectivityServiceProvider.overrideWithValue(mockConnectivity),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('ContactRetryController', () {
    test(
      'invokes retryContactSync when online and resets state on success',
      () async {
        when(
          () => mockSyncRepo.retryContactSync('uuid-1'),
        ).thenAnswer((_) async {});

        final container = createContainer();
        final sub = container.listen(
          contactRetryControllerProvider('uuid-1'),
          (_, _) {},
        );
        addTearDown(sub.close);

        final result = await container
            .read(contactRetryControllerProvider('uuid-1').notifier)
            .retrySync();

        expect(result, isTrue);
        verify(() => mockSyncRepo.retryContactSync('uuid-1')).called(1);
        final state = container.read(contactRetryControllerProvider('uuid-1'));
        expect(state.isRetrying, isFalse);
        expect(state.retryFailure, isNull);
      },
    );

    test('prevents duplicate concurrent retry submissions', () async {
      final gate = Completer<void>();
      when(
        () => mockSyncRepo.retryContactSync('uuid-1'),
      ).thenAnswer((_) => gate.future);

      final container = createContainer();
      final sub = container.listen(
        contactRetryControllerProvider('uuid-1'),
        (_, _) {},
      );
      addTearDown(sub.close);

      final notifier = container.read(
        contactRetryControllerProvider('uuid-1').notifier,
      );
      final first = notifier.retrySync();
      await Future<void>.delayed(Duration.zero);

      expect(
        container.read(contactRetryControllerProvider('uuid-1')).isRetrying,
        isTrue,
      );
      final duplicate = await notifier.retrySync();
      expect(duplicate, isFalse);

      gate.complete();
      expect(await first, isTrue);
      verify(() => mockSyncRepo.retryContactSync('uuid-1')).called(1);
    });

    test(
      'sets NetworkFailure when offline without invoking retryContactSync',
      () async {
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => false);

        final container = createContainer();
        final sub = container.listen(
          contactRetryControllerProvider('uuid-1'),
          (_, _) {},
        );
        addTearDown(sub.close);

        final result = await container
            .read(contactRetryControllerProvider('uuid-1').notifier)
            .retrySync();

        expect(result, isFalse);
        verifyNever(() => mockSyncRepo.retryContactSync(any()));
        final state = container.read(contactRetryControllerProvider('uuid-1'));
        expect(state.isRetrying, isFalse);
        expect(state.retryFailure, isA<NetworkFailure>());
      },
    );

    test('surfaces safe UnknownFailure when retryContactSync throws', () async {
      when(
        () => mockSyncRepo.retryContactSync('uuid-1'),
      ).thenThrow(Exception('SQLITE_BUSY raw internal'));

      final container = createContainer();
      final sub = container.listen(
        contactRetryControllerProvider('uuid-1'),
        (_, _) {},
      );
      addTearDown(sub.close);

      final result = await container
          .read(contactRetryControllerProvider('uuid-1').notifier)
          .retrySync();

      expect(result, isFalse);
      final state = container.read(contactRetryControllerProvider('uuid-1'));
      expect(state.isRetrying, isFalse);
      expect(state.retryFailure, isA<UnknownFailure>());
      expect(state.retryFailure!.userMessage, isNot(contains('SQLITE_BUSY')));
    });
  });
}
