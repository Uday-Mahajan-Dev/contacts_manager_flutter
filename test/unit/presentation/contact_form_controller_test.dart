import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/presentation/controllers/contact_form_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

Contact _sampleContact({String localId = 'uuid-1'}) {
  final now = DateTime.utc(2026, 12, 17, 12, 0);
  return Contact(
    localId: localId,
    origin: ContactOrigin.local,
    firstName: 'Ada',
    lastName: 'Lovelace',
    email: 'ada@example.com',
    phone: '+44 20 7946 0958',
    syncStatus: SyncStatus.pending,
    hasLocalOverride: true,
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

  group('ContactFormController', () {
    test(
      'creates contact locally without awaiting network when offline',
      () async {
        final created = _sampleContact();
        when(
          () => mockContactRepo.createContact(any()),
        ).thenAnswer((_) async => Success(created));

        final container = createContainer();
        final sub = container.listen(
          contactFormControllerProvider(null),
          (_, _) {},
        );
        addTearDown(sub.close);

        final saved = await container
            .read(contactFormControllerProvider(null).notifier)
            .submit(
              const ContactDraft(
                firstName: 'Ada',
                lastName: 'Lovelace',
                email: 'ada@example.com',
                phone: '+44 20 7946 0958',
              ),
            );

        expect(saved, created);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final state = container.read(contactFormControllerProvider(null));
        expect(state.isSubmitting, isFalse);
        expect(state.submitFailure, isNull);
        expect(state.fieldErrors, isEmpty);
        verifyNever(
          () => mockSyncRepo.syncPendingOperations(
            ignoreBackoff: any(named: 'ignoreBackoff'),
          ),
        );
      },
    );

    test(
      'triggers non-blocking background sync after local save when transport is online',
      () async {
        final syncGate = Completer<SyncRunSummary>();
        when(
          () => mockConnectivity.hasNetworkTransport(),
        ).thenAnswer((_) async => true);
        when(
          () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
        ).thenAnswer((_) => syncGate.future);
        final created = _sampleContact();
        when(
          () => mockContactRepo.createContact(any()),
        ).thenAnswer((_) async => Success(created));

        final container = createContainer();
        final sub = container.listen(
          contactFormControllerProvider(null),
          (_, _) {},
        );
        addTearDown(sub.close);

        final saved = await container
            .read(contactFormControllerProvider(null).notifier)
            .submit(
              const ContactDraft(
                firstName: 'Ada',
                email: 'ada@example.com',
                phone: '+44 20 7946 0958',
              ),
            );

        expect(saved, created);
        expect(syncGate.isCompleted, isFalse);

        // Allow the background task's connectivity check microtask to reach syncAll().
        await Future<void>.delayed(Duration.zero);
        expect(syncGate.isCompleted, isFalse);
        verify(
          () => mockSyncRepo.syncPendingOperations(ignoreBackoff: false),
        ).called(1);

        syncGate.complete(
          const SyncRunSummary(
            attemptedCount: 0,
            succeededCount: 0,
            failedCount: 0,
            skippedBackoffCount: 0,
            abortedDueToNetwork: false,
          ),
        );
        await Future<void>.delayed(Duration.zero);
      },
    );

    test('prevents duplicate concurrent submissions while saving', () async {
      final completer = Completer<Result<Contact>>();
      when(
        () => mockContactRepo.updateContact('uuid-1', any()),
      ).thenAnswer((_) => completer.future);

      final container = createContainer();
      final sub = container.listen(
        contactFormControllerProvider('uuid-1'),
        (_, _) {},
      );
      addTearDown(sub.close);

      final notifier = container.read(
        contactFormControllerProvider('uuid-1').notifier,
      );
      const draft = ContactDraft(
        firstName: 'Ada',
        email: 'ada@example.com',
        phone: '+44 20 7946 0958',
      );

      final firstCall = notifier.submit(draft);
      expect(
        container.read(contactFormControllerProvider('uuid-1')).isSubmitting,
        isTrue,
      );
      final duplicateCall = await notifier.submit(draft);
      expect(duplicateCall, isNull);

      final updated = _sampleContact();
      completer.complete(Success(updated));
      expect(await firstCall, updated);
      verify(() => mockContactRepo.updateContact('uuid-1', any())).called(1);
    });

    test(
      'surfaces field errors and storage failures without dropping state safety',
      () async {
        final container = createContainer();
        final sub = container.listen(
          contactFormControllerProvider(null),
          (_, _) {},
        );
        addTearDown(sub.close);
        final notifier = container.read(
          contactFormControllerProvider(null).notifier,
        );

        final invalidSave = await notifier.submit(
          const ContactDraft(firstName: '   ', email: 'bad', phone: '12'),
        );
        expect(invalidSave, isNull);
        final validationState = container.read(
          contactFormControllerProvider(null),
        );
        expect(validationState.isSubmitting, isFalse);
        expect(validationState.submitFailure, isA<ValidationFailure>());
        expect(
          validationState.fieldErrors.keys,
          containsAll(['firstName', 'email', 'phone']),
        );

        when(
          () => mockContactRepo.createContact(any()),
        ).thenAnswer((_) async => const FailureResult(StorageFailure()));
        final storageFailSave = await notifier.submit(
          const ContactDraft(
            firstName: 'Ada',
            email: 'ada@example.com',
            phone: '+44 20 7946 0958',
          ),
        );
        expect(storageFailSave, isNull);
        final storageState = container.read(
          contactFormControllerProvider(null),
        );
        expect(storageState.submitFailure, isA<StorageFailure>());
        expect(storageState.isSubmitting, isFalse);
      },
    );
  });
}
