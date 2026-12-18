import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/tables/contacts_table.dart';
import 'package:contacts_manager/data/local/tables/sync_queue_table.dart';
import 'package:drift/drift.dart';

part 'sync_queue_dao.g.dart';

/// Data-access primitives for the persistent offline synchronization queue.
@DriftAccessor(tables: [SyncQueueTable, ContactsTable])
class SyncQueueDao extends DatabaseAccessor<AppDatabase>
    with _$SyncQueueDaoMixin {
  SyncQueueDao(super.attachedDatabase);

  /// Enqueues an operation with a strictly monotonic [sequenceNo].
  Future<SyncQueueRow> enqueueOperation({
    required String opId,
    required String contactLocalId,
    required String operationType,
    required String payloadJson,
    required int nextRetryAtMillis,
    required int createdAtMillis,
    String status = 'pending',
  }) {
    return attachedDatabase.transaction(() async {
      final maxSeqExp = syncQueueTable.sequenceNo.max();
      final maxRow = await (selectOnly(
        syncQueueTable,
      )..addColumns([maxSeqExp])).getSingle();
      final nextSeq = (maxRow.read(maxSeqExp) ?? 0) + 1;

      final companion = SyncQueueTableCompanion.insert(
        opId: opId,
        sequenceNo: nextSeq,
        contactLocalId: contactLocalId,
        operationType: operationType,
        payloadJson: payloadJson,
        status: Value(status),
        retryCount: const Value(0),
        nextRetryAt: nextRetryAtMillis,
        createdAt: createdAtMillis,
        updatedAt: createdAtMillis,
      );
      await into(syncQueueTable).insert(companion);
      return (select(
        syncQueueTable,
      )..where((tbl) => tbl.opId.equals(opId))).getSingle();
    });
  }

  Future<SyncQueueRow?> findByOpId(String opId) {
    return (select(
      syncQueueTable,
    )..where((tbl) => tbl.opId.equals(opId))).getSingleOrNull();
  }

  Future<List<SyncQueueRow>> getOperationsForContact(String contactLocalId) {
    return (select(syncQueueTable)
          ..where((tbl) => tbl.contactLocalId.equals(contactLocalId))
          ..orderBy([(tbl) => OrderingTerm.asc(tbl.sequenceNo)]))
        .get();
  }

  Future<List<SyncQueueRow>> getPendingOperationsOrdered() {
    return (select(
      syncQueueTable,
    )..orderBy([(tbl) => OrderingTerm.asc(tbl.sequenceNo)])).get();
  }

  /// Returns up to [limit] per-contact head operations ordered by `sequenceNo`.
  Future<List<SyncQueueRow>> getCandidateHeadOperations({
    Set<String> excludedContactIds = const <String>{},
    int limit = 20,
  }) {
    if (limit <= 0) {
      return Future<List<SyncQueueRow>>.value(const <SyncQueueRow>[]);
    }
    final minSeqSubquery = selectOnly(syncQueueTable)
      ..addColumns([syncQueueTable.sequenceNo.min()])
      ..groupBy([syncQueueTable.contactLocalId]);
    if (excludedContactIds.isNotEmpty) {
      minSeqSubquery.where(
        syncQueueTable.contactLocalId.isNotIn(excludedContactIds),
      );
    }

    return (select(syncQueueTable)
          ..where((tbl) => tbl.sequenceNo.isInQuery(minSeqSubquery))
          ..orderBy([(tbl) => OrderingTerm.asc(tbl.sequenceNo)])
          ..limit(limit))
        .get();
  }

  Future<List<SyncQueueRow>> getEligibleOperations(int nowMillis) {
    return (select(syncQueueTable)
          ..where((tbl) => tbl.nextRetryAt.isSmallerOrEqualValue(nowMillis))
          ..orderBy([(tbl) => OrderingTerm.asc(tbl.sequenceNo)]))
        .get();
  }

  Future<int> updateOperationStatus(
    String opId, {
    required String status,
    required int updatedAtMillis,
  }) {
    return (update(
      syncQueueTable,
    )..where((tbl) => tbl.opId.equals(opId))).write(
      SyncQueueTableCompanion(
        status: Value(status),
        updatedAt: Value(updatedAtMillis),
      ),
    );
  }

  Future<int> updatePayloadAndReset(
    String opId, {
    required String payloadJson,
    required int nextRetryAtMillis,
    required int updatedAtMillis,
  }) {
    return (update(
      syncQueueTable,
    )..where((tbl) => tbl.opId.equals(opId))).write(
      SyncQueueTableCompanion(
        payloadJson: Value(payloadJson),
        status: const Value('pending'),
        retryCount: const Value(0),
        nextRetryAt: Value(nextRetryAtMillis),
        lastError: const Value(null),
        updatedAt: Value(updatedAtMillis),
      ),
    );
  }

  /// Updates an operation's serialized payload while preserving its current
  /// retry status, retry count, backoff deadline, and last error metadata.
  Future<int> updatePayloadPreservingRetryState(
    String opId, {
    required String payloadJson,
    required int updatedAtMillis,
  }) {
    return (update(
      syncQueueTable,
    )..where((tbl) => tbl.opId.equals(opId))).write(
      SyncQueueTableCompanion(
        payloadJson: Value(payloadJson),
        updatedAt: Value(updatedAtMillis),
      ),
    );
  }

  Future<int> updateRetryMetadata(
    String opId, {
    required String status,
    required int retryCount,
    required int nextRetryAtMillis,
    String? lastError,
    required int updatedAtMillis,
  }) {
    return (update(
      syncQueueTable,
    )..where((tbl) => tbl.opId.equals(opId))).write(
      SyncQueueTableCompanion(
        status: Value(status),
        retryCount: Value(retryCount),
        nextRetryAt: Value(nextRetryAtMillis),
        lastError: Value(lastError),
        updatedAt: Value(updatedAtMillis),
      ),
    );
  }

  Future<int> resetOperationForManualRetry(
    String opId, {
    required int nextRetryAtMillis,
    required int updatedAtMillis,
  }) {
    return (update(
      syncQueueTable,
    )..where((tbl) => tbl.opId.equals(opId))).write(
      SyncQueueTableCompanion(
        status: const Value('pending'),
        retryCount: const Value(0),
        nextRetryAt: Value(nextRetryAtMillis),
        lastError: const Value(null),
        updatedAt: Value(updatedAtMillis),
      ),
    );
  }

  Future<int> deleteOperation(String opId) {
    return (delete(syncQueueTable)..where((tbl) => tbl.opId.equals(opId))).go();
  }

  Future<int> deleteOperationsForContactByStatuses(
    String contactLocalId,
    List<String> statuses,
  ) {
    if (statuses.isEmpty) return Future.value(0);
    return (delete(syncQueueTable)..where(
          (tbl) =>
              tbl.contactLocalId.equals(contactLocalId) &
              tbl.status.isIn(statuses),
        ))
        .go();
  }

  /// Recovers any operations left `in_flight` after an unexpected process termination.
  Future<void> recoverInterruptedInFlight({required int updatedAtMillis}) {
    return attachedDatabase.transaction(() async {
      await (update(
        syncQueueTable,
      )..where((tbl) => tbl.status.equals('in_flight'))).write(
        SyncQueueTableCompanion(
          status: const Value('pending'),
          updatedAt: Value(updatedAtMillis),
        ),
      );
      await (update(
        contactsTable,
      )..where((tbl) => tbl.syncStatus.equals('in_flight'))).write(
        ContactsTableCompanion(
          syncStatus: const Value('pending'),
          updatedAt: Value(updatedAtMillis),
        ),
      );
    });
  }

  Stream<int> watchOperationCount() {
    final countExp = syncQueueTable.opId.count();
    final query = selectOnly(syncQueueTable)..addColumns([countExp]);
    return query.watchSingle().map((row) => row.read(countExp) ?? 0);
  }
}
