import 'package:drift/drift.dart';

/// Drift table backing the local single source of truth for contacts.
@DataClassName('ContactRow')
@TableIndex.sql(
  'CREATE UNIQUE INDEX IF NOT EXISTS idx_contacts_remote_id ON contacts (remote_id) WHERE remote_id IS NOT NULL',
)
@TableIndex(
  name: 'idx_contacts_active_sort',
  columns: {#isDeleted, #firstName, #lastName, #localId},
)
@TableIndex(name: 'idx_contacts_sync_status', columns: {#syncStatus})
class ContactsTable extends Table {
  @override
  String get tableName => 'contacts';

  @override
  Set<Column<Object>> get primaryKey => {localId};

  TextColumn get localId => text()();
  IntColumn get remoteId => integer().nullable()();
  TextColumn get origin => text()();
  TextColumn get firstName => text()();
  TextColumn get lastName => text().withDefault(const Constant(''))();
  TextColumn get email => text()();
  TextColumn get phone => text()();
  TextColumn get imageUrl => text().nullable()();
  TextColumn get companyName => text().nullable()();
  TextColumn get jobTitle => text().nullable()();
  TextColumn get city => text().nullable()();
  TextColumn get country => text().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get lastSyncError => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();
  BoolColumn get hasLocalOverride =>
      boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}
