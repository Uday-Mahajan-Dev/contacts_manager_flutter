import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 17, 10, 0, 0);

  group('Contact entity', () {
    test(
      'computes fullName and initials gracefully for missing lastName or Unicode',
      () {
        final full = Contact(
          localId: 'uuid-1',
          remoteId: null,
          origin: ContactOrigin.local,
          firstName: 'Emily',
          lastName: 'Johnson',
          email: 'emily@example.com',
          phone: '+1 555-0100',
          syncStatus: SyncStatus.pending,
          createdAt: now,
          updatedAt: now,
        );
        expect(full.fullName, 'Emily Johnson');
        expect(full.initials, 'EJ');

        final singleName = full.copyWith(firstName: 'Cher', lastName: '');
        expect(singleName.fullName, 'Cher');
        expect(singleName.initials, 'C');

        final unicodeName = full.copyWith(
          firstName: 'José',
          lastName: 'Álvarez',
        );
        expect(unicodeName.fullName, 'José Álvarez');
        expect(unicodeName.initials, 'JÁ');

        final blankNames = full.copyWith(
          firstName: '   ',
          lastName: '',
          email: 'fallback@example.com',
        );
        expect(blankNames.fullName, 'fallback@example.com');
        expect(blankNames.initials, '?');

        final surrogateSafe = full.copyWith(
          firstName: '😀Alice',
          lastName: 'Bob',
        );
        expect(surrogateSafe.initials, '😀B');
      },
    );

    test(
      'supports value equality by localId and fields while allowing same remoteId',
      () {
        final firstLocal = Contact(
          localId: 'uuid-a',
          remoteId: 209,
          origin: ContactOrigin.local,
          firstName: 'Alice',
          lastName: '',
          email: 'alice@example.com',
          phone: '5551112222',
          syncStatus: SyncStatus.synced,
          createdAt: now,
          updatedAt: now,
        );
        final secondLocal = firstLocal.copyWith(localId: 'uuid-b');

        expect(firstLocal, isNot(equals(secondLocal)));
        expect(firstLocal.remoteId, secondLocal.remoteId);
        expect(firstLocal, equals(firstLocal.copyWith()));
      },
    );

    test('copyWith can explicitly clear nullable fields', () {
      final withError = Contact(
        localId: 'uuid-1',
        remoteId: 1,
        origin: ContactOrigin.remote,
        firstName: 'Emily',
        lastName: 'Johnson',
        email: 'emily@example.com',
        phone: '+1 555-0100',
        imageUrl: 'https://dummyjson.com/icon/emilys/128',
        syncStatus: SyncStatus.failed,
        lastSyncError: 'Network error',
        createdAt: now,
        updatedAt: now,
      );

      final cleared = withError.copyWith(
        syncStatus: SyncStatus.synced,
        clearLastSyncError: true,
        clearImageUrl: true,
      );

      expect(cleared.syncStatus, SyncStatus.synced);
      expect(cleared.lastSyncError, isNull);
      expect(cleared.imageUrl, isNull);
    });
  });

  group('SyncOperation & PageFetchInfo', () {
    test('SyncOperation value equality and immutable fields', () {
      final op1 = SyncOperation(
        opId: 'op-1',
        sequenceNo: 1,
        contactLocalId: 'uuid-1',
        operationType: SyncOpType.create,
        payloadJson: '{"firstName":"Alice"}',
        status: SyncOpStatus.pending,
        retryCount: 0,
        nextRetryAt: now,
        createdAt: now,
        updatedAt: now,
      );
      final op2 = SyncOperation(
        opId: 'op-1',
        sequenceNo: 1,
        contactLocalId: 'uuid-1',
        operationType: SyncOpType.create,
        payloadJson: '{"firstName":"Alice"}',
        status: SyncOpStatus.pending,
        retryCount: 0,
        nextRetryAt: now,
        createdAt: now,
        updatedAt: now,
      );

      expect(op1, equals(op2));
    });

    test('PageFetchInfo equality', () {
      const pageA = PageFetchInfo(
        fetchedCount: 20,
        totalRemote: 208,
        nextSkip: 20,
        hasMore: true,
      );
      const pageB = PageFetchInfo(
        fetchedCount: 20,
        totalRemote: 208,
        nextSkip: 20,
        hasMore: true,
      );

      expect(pageA, equals(pageB));
    });
  });
}
