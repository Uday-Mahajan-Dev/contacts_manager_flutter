import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';

/// Maps local Drift rows to/from pure-Dart domain entities.
abstract final class ContactLocalMapper {
  static Contact toDomain(ContactRow row) {
    return Contact(
      localId: row.localId,
      remoteId: row.remoteId,
      origin: _parseOrigin(row.origin),
      firstName: row.firstName,
      lastName: row.lastName,
      email: row.email,
      phone: row.phone,
      imageUrl: row.imageUrl,
      companyName: row.companyName,
      jobTitle: row.jobTitle,
      city: row.city,
      country: row.country,
      syncStatus: parseSyncStatus(row.syncStatus),
      lastSyncError: row.lastSyncError,
      isDeleted: row.isDeleted,
      hasLocalOverride: row.hasLocalOverride,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        row.createdAt,
        isUtc: true,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        row.updatedAt,
        isUtc: true,
      ),
    );
  }

  /// Derives the effective [SyncStatus] from both the persisted contact row and
  /// all remaining `sync_queue` rows for that contact.
  ///
  /// Precedence: `in_flight` > `failed` / `permanent_failed` / unknown >
  /// `pending` > contact row's cached `syncStatus` (`synced` / `local_only`).
  static SyncStatus deriveEffectiveSyncStatus(
    ContactRow row,
    List<SyncQueueRow> queueRows,
  ) {
    if (queueRows.isEmpty) {
      return parseSyncStatus(row.syncStatus);
    }

    final inFlightDb = opStatusToDb(SyncOpStatus.inFlight);
    if (queueRows.any((op) => op.status == inFlightDb)) {
      return SyncStatus.inFlight;
    }

    final pendingDb = opStatusToDb(SyncOpStatus.pending);
    if (queueRows.any((op) => op.status != pendingDb)) {
      // Covers 'failed', 'permanent_failed', and any unknown/corrupt status.
      return SyncStatus.failed;
    }

    return SyncStatus.pending;
  }

  /// Maps a [ContactRow] and its associated [SyncQueueRow]s into a [Contact]
  /// whose [Contact.syncStatus] reflects the combined persisted state.
  static Contact toDomainWithQueue(
    ContactRow row,
    List<SyncQueueRow> queueRows,
  ) {
    return toDomain(
      row,
    ).copyWith(syncStatus: deriveEffectiveSyncStatus(row, queueRows));
  }

  static SyncOperation syncOpToDomain(SyncQueueRow row) {
    return SyncOperation(
      opId: row.opId,
      sequenceNo: row.sequenceNo,
      contactLocalId: row.contactLocalId,
      operationType: _parseOpType(row.operationType),
      payloadJson: row.payloadJson,
      status: _parseOpStatus(row.status),
      retryCount: row.retryCount,
      nextRetryAt: DateTime.fromMillisecondsSinceEpoch(
        row.nextRetryAt,
        isUtc: true,
      ),
      lastError: row.lastError,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        row.createdAt,
        isUtc: true,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        row.updatedAt,
        isUtc: true,
      ),
    );
  }

  static String syncStatusToDb(SyncStatus status) {
    return switch (status) {
      SyncStatus.synced => 'synced',
      SyncStatus.localOnly => 'local_only',
      SyncStatus.pending => 'pending',
      SyncStatus.inFlight => 'in_flight',
      SyncStatus.failed => 'failed',
    };
  }

  static SyncStatus parseSyncStatus(String raw) {
    return switch (raw) {
      'synced' => SyncStatus.synced,
      'local_only' => SyncStatus.localOnly,
      'pending' => SyncStatus.pending,
      'in_flight' => SyncStatus.inFlight,
      'failed' => SyncStatus.failed,
      _ => SyncStatus.failed,
    };
  }

  static String opStatusToDb(SyncOpStatus status) {
    return switch (status) {
      SyncOpStatus.pending => 'pending',
      SyncOpStatus.inFlight => 'in_flight',
      SyncOpStatus.failed => 'failed',
      SyncOpStatus.permanentFailed => 'permanent_failed',
    };
  }

  static String opTypeToDb(SyncOpType type) {
    return switch (type) {
      SyncOpType.create => 'CREATE',
      SyncOpType.update => 'UPDATE',
      SyncOpType.delete => 'DELETE',
    };
  }

  static ContactOrigin _parseOrigin(String raw) {
    return raw == 'remote' ? ContactOrigin.remote : ContactOrigin.local;
  }

  static SyncOpType _parseOpType(String raw) {
    return switch (raw.toUpperCase()) {
      'CREATE' => SyncOpType.create,
      'UPDATE' => SyncOpType.update,
      'DELETE' => SyncOpType.delete,
      _ => SyncOpType.update,
    };
  }

  static SyncOpStatus _parseOpStatus(String raw) {
    return switch (raw) {
      'pending' => SyncOpStatus.pending,
      'in_flight' => SyncOpStatus.inFlight,
      'failed' => SyncOpStatus.failed,
      'permanent_failed' => SyncOpStatus.permanentFailed,
      _ => SyncOpStatus.failed,
    };
  }
}
