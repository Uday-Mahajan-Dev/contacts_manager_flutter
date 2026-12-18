import 'dart:async';

import 'package:contacts_manager/app/app.dart';
import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockRemoteDataSource extends Mock implements ContactsRemoteDataSource {}

class _MockConnectivityService extends Mock implements ConnectivityService {}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    registerFallbackValue(
      const RemoteUserWritePayload(
        firstName: 'Fallback',
        lastName: 'User',
        email: 'fallback@example.com',
        phone: '+1 555-0000',
      ),
    );
  });

  testWidgets(
    'full app end-to-end flow: hydrate -> offline create/edit/search -> connectivity sync -> delete & tombstone',
    (WidgetTester tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final remote = _MockRemoteDataSource();
      final connectivity = _MockConnectivityService();
      final connectivityController = StreamController<bool>.broadcast();
      var online = true;

      addTearDown(() async {
        await connectivityController.close();
        await db.close();
      });

      when(
        () => connectivity.hasNetworkTransport(),
      ).thenAnswer((_) async => online);
      when(
        () => connectivity.onConnectivityChanged,
      ).thenAnswer((_) => connectivityController.stream);

      when(
        () => remote.fetchUsers(
          limit: any(named: 'limit'),
          skip: any(named: 'skip'),
          cancelToken: any(named: 'cancelToken'),
        ),
      ).thenAnswer(
        (_) async => const Success(
          UsersPageDto(
            users: [
              RemoteUserDto(
                id: 1,
                firstName: 'Alice',
                lastName: 'Remote',
                email: 'alice.remote@example.com',
                phone: '+1 555-0101',
              ),
            ],
            total: 1,
            skip: 0,
            limit: 20,
          ),
        ),
      );

      when(() => remote.createUser(any())).thenAnswer(
        (_) async => const Success(
          RemoteCreateResult(
            user: RemoteUserDto(
              id: 209,
              firstName: 'Bob',
              lastName: 'Updated',
              email: 'bob@example.com',
              phone: '+1 555-0202',
            ),
            isSimulatedResponse: true,
          ),
        ),
      );

      when(() => remote.deleteUser(remoteId: 1)).thenAnswer(
        (_) async => const Success(
          RemoteDeleteResult(
            remoteId: 1,
            isDeleted: true,
            deletedOn: '2026-12-17T12:00:00.000Z',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            contactsRemoteDataSourceProvider.overrideWithValue(remote),
            connectivityServiceProvider.overrideWithValue(connectivity),
          ],
          child: const ContactsManagerApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. App launches into ContactsListScreen hydrated from SQLite with Synced badge.
      expect(find.text('Contacts Manager'), findsOneWidget);
      expect(find.text('Alice Remote'), findsOneWidget);
      expect(find.text('Synced'), findsOneWidget);

      // 2. Go offline -> create a new contact via FAB -> returns to list with Pending badge.
      online = false;
      connectivityController.add(false);
      await tester.pump();

      await tester.tap(find.byTooltip('Add contact'));
      await tester.pumpAndSettle();
      expect(find.text('New Contact'), findsOneWidget);

      final formFields = find.byType(TextFormField);
      await tester.enterText(formFields.at(0), 'Bob');
      await tester.enterText(formFields.at(1), 'Offline');
      await tester.enterText(formFields.at(2), 'bob@example.com');
      await tester.enterText(formFields.at(3), '+1 555-0202');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Contacts Manager'), findsOneWidget);
      expect(find.text('Bob Offline'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);

      // 3. Open Bob -> Edit contact offline -> detail reflects updated name & Pending badge.
      await tester.tap(find.text('Bob Offline'));
      await tester.pumpAndSettle();
      expect(find.text('Contact Details'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);

      await tester.tap(find.byTooltip('Edit contact'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Contact'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField).at(1), 'Updated');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Contact Details'), findsOneWidget);
      expect(find.text('Bob Updated'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);

      // 4. Restore connectivity -> SyncEngine drains coalesced CREATE -> badge becomes Local only.
      online = true;
      connectivityController.add(true);
      await tester.pumpAndSettle();

      expect(find.text('Local only'), findsOneWidget);
      final capturedCreatePayloads = verify(
        () => remote.createUser(captureAny()),
      ).captured;
      expect(capturedCreatePayloads, hasLength(1));
      final sentPayload =
          capturedCreatePayloads.single as RemoteUserWritePayload;
      expect(sentPayload.firstName, 'Bob');
      expect(sentPayload.lastName, 'Updated');
      expect(sentPayload.email, 'bob@example.com');
      expect(sentPayload.phone, '+1 555-0202');

      // 5. Return to list -> search offline by email -> clear search -> delete Alice.
      await tester.pageBack();
      await tester.pumpAndSettle();

      online = false;
      connectivityController.add(false);
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'alice.remote');
      await tester.pump();
      expect(find.text('Alice Remote'), findsOneWidget);
      expect(find.text('Bob Updated'), findsNothing);

      await tester.tap(find.text('Alice Remote'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete contact'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      // Returned to list with search preserved, Alice removed.
      expect(find.text('Contacts Manager'), findsOneWidget);
      expect(find.text('Alice Remote'), findsNothing);

      // Clear search -> Bob Updated still visible; Alice remains tombstoned.
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(find.text('Bob Updated'), findsOneWidget);
      expect(find.text('Alice Remote'), findsNothing);

      // Restore connectivity -> pending DELETE for Alice drains; remote refresh doesn't resurrect her.
      online = true;
      connectivityController.add(true);
      await tester.pumpAndSettle();

      verify(() => remote.deleteUser(remoteId: 1)).called(1);
      expect(find.text('Alice Remote'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(Duration.zero);
      await tester.runAsync(db.close);
    },
  );
}
