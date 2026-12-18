import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/usecases/delete_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/load_contacts_page_usecase.dart';
import 'package:contacts_manager/domain/usecases/save_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/search_contacts_usecase.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:contacts_manager/domain/usecases/watch_contact_by_id_usecase.dart';
import 'package:contacts_manager/domain/usecases/watch_contacts_usecase.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockSyncRepository extends Mock implements SyncRepository {}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const ContactDraft(
        firstName: 'Fallback',
        email: 'fallback@example.com',
        phone: '5551234567',
      ),
    );
  });

  late _MockContactRepository contactRepo;
  late _MockSyncRepository syncRepo;
  const validator = ContactValidator();

  setUp(() {
    contactRepo = _MockContactRepository();
    syncRepo = _MockSyncRepository();
  });

  group('SaveContactUseCase', () {
    test('rejects invalid draft before calling repository', () async {
      final useCase = SaveContactUseCase(contactRepo, validator);

      final result = await useCase.create(
        const ContactDraft(firstName: '   ', email: 'bad-email', phone: '123'),
      );

      expect(result, isA<FailureResult<Contact>>());
      final failure = (result as FailureResult<Contact>).failure;
      expect(failure, isA<ValidationFailure>());
      expect(
        (failure as ValidationFailure).fieldErrors.keys,
        containsAll(['firstName', 'email', 'phone']),
      );
      verifyNever(() => contactRepo.createContact(any()));
    });

    test('normalizes valid draft and delegates create and update', () async {
      final useCase = SaveContactUseCase(contactRepo, validator);
      final now = DateTime.utc(2026, 12, 17);
      final saved = Contact(
        localId: 'uuid-1',
        remoteId: null,
        origin: ContactOrigin.local,
        firstName: 'Alice',
        lastName: 'Smith',
        email: 'alice@example.com',
        phone: '+1 555-0100',
        syncStatus: SyncStatus.pending,
        createdAt: now,
        updatedAt: now,
      );

      when(
        () => contactRepo.createContact(any()),
      ).thenAnswer((_) async => Success(saved));
      when(
        () => contactRepo.updateContact('uuid-1', any()),
      ).thenAnswer((_) async => Success(saved));

      final createResult = await useCase.create(
        const ContactDraft(
          firstName: '  Alice  ',
          lastName: '  Smith ',
          email: ' ALICE@Example.COM ',
          phone: ' +1 555-0100 ',
        ),
      );

      expect(createResult, Success(saved));
      final captured =
          verify(() => contactRepo.createContact(captureAny())).captured.single
              as ContactDraft;
      expect(captured.firstName, 'Alice');
      expect(captured.lastName, 'Smith');
      expect(captured.email, 'alice@example.com');

      final updateResult = await useCase.update(
        'uuid-1',
        const ContactDraft(
          firstName: 'Alice',
          email: 'alice@example.com',
          phone: '+1 555-0100',
        ),
      );
      expect(updateResult, Success(saved));

      final blankIdUpdate = await useCase.update(
        '   ',
        const ContactDraft(
          firstName: 'Alice',
          email: 'alice@example.com',
          phone: '+1 555-0100',
        ),
      );
      expect(blankIdUpdate, isA<FailureResult<Contact>>());
      verifyNever(() => contactRepo.updateContact('   ', any()));
    });

    test(
      'accepts Unicode names and trims or nulls optional fields cleanly',
      () async {
        final useCase = SaveContactUseCase(contactRepo, validator);
        final now = DateTime.utc(2026, 12, 17);
        final saved = Contact(
          localId: 'uuid-uni',
          origin: ContactOrigin.local,
          firstName: 'आदित्य',
          lastName: '田中',
          email: 'aditya@example.com',
          phone: '+81 90-1234-5678',
          companyName: 'Acme 日本',
          syncStatus: SyncStatus.pending,
          createdAt: now,
          updatedAt: now,
        );
        when(
          () => contactRepo.createContact(any()),
        ).thenAnswer((_) async => Success(saved));

        final result = await useCase.create(
          const ContactDraft(
            firstName: '  आदित्य  ',
            lastName: '  田中 ',
            email: 'Aditya@Example.COM',
            phone: ' +81 90-1234-5678 ',
            companyName: '  Acme   日本 ',
            jobTitle: '   ',
            city: '',
            country: null,
          ),
        );

        expect(result, Success(saved));
        final captured =
            verify(
                  () => contactRepo.createContact(captureAny()),
                ).captured.single
                as ContactDraft;
        expect(captured.firstName, 'आदित्य');
        expect(captured.lastName, '田中');
        expect(captured.email, 'aditya@example.com');
        expect(captured.companyName, 'Acme 日本');
        expect(captured.jobTitle, isNull);
        expect(captured.city, isNull);
        expect(captured.country, isNull);
      },
    );
  });

  group('WatchContactsUseCase & SearchContactsUseCase', () {
    test('normalizes search query before watching local contacts', () {
      final useCase = WatchContactsUseCase(contactRepo, validator);
      when(
        () => contactRepo.watchContacts(query: 'emily'),
      ).thenAnswer((_) => const Stream.empty());

      useCase(query: '  emily\x00  ');

      verify(() => contactRepo.watchContacts(query: 'emily')).called(1);
    });

    test('skips remote search when normalized query is empty', () async {
      final useCase = SearchContactsUseCase(contactRepo, validator);

      final result = await useCase('   \x00  ');

      expect(result, const Success<void>(null));
      verifyNever(() => contactRepo.searchRemoteAndCache(any()));
    });

    test('forwards normalized non-empty query to remote search', () async {
      final useCase = SearchContactsUseCase(contactRepo, validator);
      when(
        () => contactRepo.searchRemoteAndCache('john'),
      ).thenAnswer((_) async => const Success<void>(null));

      final result = await useCase('  john  ');

      expect(result, const Success<void>(null));
      verify(() => contactRepo.searchRemoteAndCache('john')).called(1);
    });
  });

  group(
    'DeleteContactUseCase, LoadContactsPageUseCase & SyncPendingOperationsUseCase',
    () {
      test(
        'DeleteContactUseCase rejects blank localId and forwards valid localId',
        () async {
          final useCase = DeleteContactUseCase(contactRepo);

          final blankResult = await useCase('   ');
          expect(blankResult, isA<FailureResult<void>>());
          verifyNever(() => contactRepo.deleteContact(any()));

          when(
            () => contactRepo.deleteContact('uuid-1'),
          ).thenAnswer((_) async => const Success<void>(null));
          final validResult = await useCase('uuid-1');
          expect(validResult, const Success<void>(null));
        },
      );

      test('LoadContactsPageUseCase delegates next page and refresh', () async {
        final useCase = LoadContactsPageUseCase(contactRepo);
        const page = PageFetchInfo(
          fetchedCount: 20,
          totalRemote: 208,
          nextSkip: 20,
          hasMore: true,
        );
        when(
          () => contactRepo.fetchNextPage(limit: 20),
        ).thenAnswer((_) async => const Success(page));
        when(
          () => contactRepo.refreshFirstPage(limit: 20),
        ).thenAnswer((_) async => const Success(page));

        expect(await useCase.loadNextPage(), const Success(page));
        expect(await useCase.refresh(), const Success(page));

        final localContacts = [
          Contact(
            localId: 'uuid-local',
            origin: ContactOrigin.local,
            firstName: 'Local',
            email: 'local@example.com',
            phone: '+1 555-0100',
            syncStatus: SyncStatus.pending,
            createdAt: DateTime.utc(2026, 12, 17),
            updatedAt: DateTime.utc(2026, 12, 17),
          ),
        ];
        when(
          () => contactRepo.getLocalContactsPage(
            limit: 10,
            offset: 0,
            query: 'loc',
          ),
        ).thenAnswer((_) async => Success(localContacts));

        expect(
          await useCase.loadLocalPage(limit: 10, offset: 0, query: 'loc'),
          Success(localContacts),
        );
      });

      test(
        'SyncPendingOperationsUseCase delegates flush and single-contact retry',
        () async {
          final useCase = SyncPendingOperationsUseCase(syncRepo);
          const summary = SyncRunSummary(
            attemptedCount: 2,
            succeededCount: 2,
            failedCount: 0,
            skippedBackoffCount: 0,
            abortedDueToNetwork: false,
          );
          when(
            () => syncRepo.syncPendingOperations(ignoreBackoff: true),
          ).thenAnswer((_) async => summary);
          when(
            () => syncRepo.retryContactSync('uuid-1'),
          ).thenAnswer((_) async {});

          expect(await useCase.syncAll(ignoreBackoff: true), summary);
          await useCase.retryContact('uuid-1');
          verify(() => syncRepo.retryContactSync('uuid-1')).called(1);
        },
      );

      test(
        'WatchContactByIdUseCase emits null for blank ID and forwards valid localId stream',
        () async {
          final useCase = WatchContactByIdUseCase(contactRepo);

          expect(await useCase('   ').first, isNull);
          verifyNever(() => contactRepo.watchContactById(any()));

          final now = DateTime.utc(2026, 12, 17);
          final contact = Contact(
            localId: 'uuid-9',
            origin: ContactOrigin.local,
            firstName: 'Nora',
            email: 'nora@example.com',
            phone: '+1 555-0199',
            syncStatus: SyncStatus.localOnly,
            createdAt: now,
            updatedAt: now,
          );
          when(
            () => contactRepo.watchContactById('uuid-9'),
          ).thenAnswer((_) => Stream<Contact?>.fromIterable([contact, null]));

          expect(await useCase('uuid-9').toList(), [contact, null]);
          verify(() => contactRepo.watchContactById('uuid-9')).called(1);
        },
      );
    },
  );
}
