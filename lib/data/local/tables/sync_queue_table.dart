import 'package:contacts_manager/data/local/tables/contacts_table.dart';
import 'package:drift/drift.dart';

/// Durable queue of pending offline mutations waiting for synchronization.
///
/// Uses `ON DELETE RESTRICT` referencing [ContactsTable.localId] so deleting
/// a contact cannot silently erase a pending remote DELETE operation; normal
/// deletions mark `contacts.is_deleted = 1` until synchronization completes.
@DataClassName('SyncQueueRow')
@TableIndex(
  name: 'idx_sync_queue_ready',
  columns: {#status, #nextRetryAt, #sequenceNo},
)
@TableIndex(
  name: 'idx_sync_queue_contact',
  columns: {#contactLocalId, #sequenceNo},
)
class SyncQueueTable extends Table {
  @override
  String get tableName => 'sync_queue';

  @override
  Set<Column<Object>> get primaryKey => {opId};

  TextColumn get opId => text()();
  IntColumn get sequenceNo => integer().unique()();
  TextColumn get contactLocalId => text().references(
    ContactsTable,
    #localId,
    onDelete: KeyAction.restrict,
  )();
  TextColumn get operationType => text()();
  TextColumn get payloadJson => text()();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  IntColumn get nextRetryAt => integer()();
  TextColumn get lastError => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}
