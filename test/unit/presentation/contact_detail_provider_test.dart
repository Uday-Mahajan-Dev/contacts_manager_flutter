import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/repositories/contact_repository_impl.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:contacts_manager/presentation/controllers/contact_detail_provider.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockContactRepository extends Mock implements ContactRepository {}

class _MockRemoteDataSource extends Mock implements ContactsRemoteDataSource {}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('contactDetailProvider - real SQLite integration', () {
    late AppDatabase db;
    late _MockRemoteDataSource mockRemote;
    late ContactRepositoryImpl repo;
    late ProviderContainer container;
    var idCounter = 0;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      mockRemote = _MockRemoteDataSource();
      idCounter = 0;
      repo = ContactRepositoryImpl(
        database: db,
        contactsDao: db.contactsDao,
        syncQueueDao: db.syncQueueDao,
        validator: const ContactValidator(),
        generateId: () => 'uuid-${++idCounter}',
        remoteDataSource: mockRemote,
      );
      container = ProviderContainer(
        overrides: [contactRepositoryProvider.overrideWithValue(repo)],
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test(
      'emits local contact, reflects SQLite updates, hides tombstones, and makes zero network calls',
      () async {
        await db.contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: 'remote_15',
            remoteId: const Value(15),
            origin: 'remote',
            firstName: 'Maya',
            lastName: const Value('Lin'),
            email: 'maya@example.com',
            phone: '+1 555-0115',
            companyName: const Value('Studio North'),
            jobTitle: const Value('Architect'),
            city: const Value('Seattle'),
            country: const Value('USA'),
            syncStatus: const Value('synced'),
            createdAt: 1000,
            updatedAt: 1000,
          ),
        );

        final emitted = <AsyncValue<Contact?>>[];
        final sub = container.listen<AsyncValue<Contact?>>(
          contactDetailProvider('remote_15'),
          (_, next) => emitted.add(next),
          fireImmediately: true,
        );
        addTearDown(sub.close);

        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(emitted.last.requireValue?.fullName, 'Maya Lin');
        expect(emitted.last.requireValue?.companyName, 'Studio North');

        // Local update in SQLite triggers reactive detail update.
        await repo.updateContact(
          'remote_15',
          const ContactDraft(
            firstName: 'Maya',
            lastName: 'Lin-Updated',
            email: 'maya.updated@example.com',
            phone: '+1 555-0199',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(emitted.last.requireValue?.fullName, 'Maya Lin-Updated');
        expect(emitted.last.requireValue?.email, 'maya.updated@example.com');

        // Soft-delete / tombstone causes detail stream to emit null.
        await repo.deleteContact('remote_15');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(emitted.last.hasValue, isTrue);
        expect(emitted.last.requireValue, isNull);

        // Zero remote API calls required for cached contact details.
        verifyZeroInteractions(mockRemote);
      },
    );

    test('missing ID emits AsyncData(null) cleanly', () async {
      final emitted = <AsyncValue<Contact?>>[];
      final sub = container.listen<AsyncValue<Contact?>>(
        contactDetailProvider('does-not-exist'),
        (_, next) => emitted.add(next),
        fireImmediately: true,
      );
      addTearDown(sub.close);

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(emitted.last.hasValue, isTrue);
      expect(emitted.last.requireValue, isNull);
    });
  });

  group('contactDetailProvider - error handling & stream disposal', () {
    test(
      'surfaces stream errors safely and cancels subscription on autoDispose',
      () async {
        final mockRepo = _MockContactRepository();
        var cancelled = false;
        final controller = StreamController<Contact?>.broadcast(
          onCancel: () {
            cancelled = true;
          },
        );
        when(
          () => mockRepo.watchContactById('uuid-err'),
        ).thenAnswer((_) => controller.stream);

        final container = ProviderContainer(
          overrides: [contactRepositoryProvider.overrideWithValue(mockRepo)],
        );

        final values = <AsyncValue<Contact?>>[];
        final sub = container.listen<AsyncValue<Contact?>>(
          contactDetailProvider('uuid-err'),
          (_, next) => values.add(next),
          fireImmediately: true,
        );

        expect(values.first.isLoading, isTrue);

        controller.addError(const StorageFailure());
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(values.last.hasError, isTrue);
        expect(values.last.error, isA<StorageFailure>());

        sub.close();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cancelled, isTrue);

        container.dispose();
        await controller.close();
      },
    );
  });
}
