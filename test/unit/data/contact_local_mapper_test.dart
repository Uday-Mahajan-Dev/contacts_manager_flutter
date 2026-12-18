import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/mappers/contact_local_mapper.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ContactLocalMapper', () {
    ContactRow buildRow({required String syncStatus}) {
      return ContactRow(
        localId: 'uuid-1',
        remoteId: 12,
        origin: 'remote',
        firstName: 'Emily',
        lastName: 'Johnson',
        email: 'emily@example.com',
        phone: '+1 555-0100',
        imageUrl: 'https://dummyjson.com/icon/emilys/128',
        companyName: 'Acme',
        jobTitle: 'Engineer',
        city: 'Phoenix',
        country: 'USA',
        syncStatus: syncStatus,
        lastSyncError: null,
        isDeleted: false,
        hasLocalOverride: true,
        createdAt: 1000,
        updatedAt: 2000,
      );
    }

    test(
      'maps ContactRow to Contact domain entity including in_flight and local_only',
      () {
        final inFlight = ContactLocalMapper.toDomain(
          buildRow(syncStatus: 'in_flight'),
        );
        expect(inFlight.syncStatus, SyncStatus.inFlight);
        expect(inFlight.hasLocalOverride, isTrue);
        expect(
          inFlight.createdAt,
          DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true),
        );

        final localOnly = ContactLocalMapper.toDomain(
          buildRow(syncStatus: 'local_only'),
        );
        expect(localOnly.syncStatus, SyncStatus.localOnly);
        expect(
          ContactLocalMapper.syncStatusToDb(SyncStatus.localOnly),
          'local_only',
        );
      },
    );

    test(
      'does not silently map unknown contact or queue status to success',
      () {
        final unknownContact = ContactLocalMapper.toDomain(
          buildRow(syncStatus: 'corrupt_value'),
        );
        expect(unknownContact.syncStatus, SyncStatus.failed);

        const unknownOpRow = SyncQueueRow(
          opId: 'op-unk',
          sequenceNo: 1,
          contactLocalId: 'uuid-1',
          operationType: 'UPDATE',
          payloadJson: '{}',
          status: 'unexpected_status',
          retryCount: 0,
          nextRetryAt: 5000,
          lastError: null,
          createdAt: 1000,
          updatedAt: 1000,
        );
        final unknownOp = ContactLocalMapper.syncOpToDomain(unknownOpRow);
        expect(unknownOp.status, SyncOpStatus.failed);
      },
    );

    test(
      'maps SyncQueueRow including failed and permanent_failed statuses',
      () {
        const failedRow = SyncQueueRow(
          opId: 'op-1',
          sequenceNo: 3,
          contactLocalId: 'uuid-1',
          operationType: 'DELETE',
          payloadJson: '{}',
          status: 'failed',
          retryCount: 2,
          nextRetryAt: 5000,
          lastError: 'Timeout',
          createdAt: 1000,
          updatedAt: 4000,
        );
        final op = ContactLocalMapper.syncOpToDomain(failedRow);
        expect(op.operationType, SyncOpType.delete);
        expect(op.status, SyncOpStatus.failed);

        const permRow = SyncQueueRow(
          opId: 'op-2',
          sequenceNo: 4,
          contactLocalId: 'uuid-1',
          operationType: 'UPDATE',
          payloadJson: '{}',
          status: 'permanent_failed',
          retryCount: 1,
          nextRetryAt: 5000,
          lastError: 'HTTP 400',
          createdAt: 1000,
          updatedAt: 4000,
        );
        final permOp = ContactLocalMapper.syncOpToDomain(permRow);
        expect(permOp.status, SyncOpStatus.permanentFailed);
        expect(
          ContactLocalMapper.opStatusToDb(SyncOpStatus.permanentFailed),
          'permanent_failed',
        );
      },
    );

    test(
      'derives effective syncStatus deterministically from contact and queue precedence',
      () {
        SyncQueueRow makeOp(String opId, int seq, String status) =>
            SyncQueueRow(
              opId: opId,
              sequenceNo: seq,
              contactLocalId: 'uuid-1',
              operationType: 'UPDATE',
              payloadJson: '{}',
              status: status,
              retryCount: 0,
              nextRetryAt: 5000,
              lastError: null,
              createdAt: 1000,
              updatedAt: 1000,
            );

        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'synced'),
            const [],
          ).syncStatus,
          SyncStatus.synced,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'local_only'),
            const [],
          ).syncStatus,
          SyncStatus.localOnly,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(buildRow(syncStatus: 'synced'), [
            makeOp('op1', 1, 'pending'),
          ]).syncStatus,
          SyncStatus.pending,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'in_flight')],
          ).syncStatus,
          SyncStatus.inFlight,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'failed')],
          ).syncStatus,
          SyncStatus.failed,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'permanent_failed')],
          ).syncStatus,
          SyncStatus.failed,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'in_flight'), makeOp('op2', 2, 'pending')],
          ).syncStatus,
          SyncStatus.inFlight,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'failed'), makeOp('op2', 2, 'pending')],
          ).syncStatus,
          SyncStatus.failed,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'permanent_failed'), makeOp('op2', 2, 'pending')],
          ).syncStatus,
          SyncStatus.failed,
        );
        expect(
          ContactLocalMapper.toDomainWithQueue(
            buildRow(syncStatus: 'pending'),
            [makeOp('op1', 1, 'in_flight'), makeOp('op2', 2, 'failed')],
          ).syncStatus,
          SyncStatus.inFlight,
        );
      },
    );
  });
}
