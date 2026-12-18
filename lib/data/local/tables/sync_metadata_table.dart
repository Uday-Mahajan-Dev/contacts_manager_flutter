import 'package:drift/drift.dart';

/// Key-value persistence for remote pagination cursors and sync timestamps.
@DataClassName('SyncMetadataRow')
class SyncMetadataTable extends Table {
  @override
  String get tableName => 'sync_metadata';

  @override
  Set<Column<Object>> get primaryKey => {key};

  TextColumn get key => text()();
  TextColumn get value => text()();
}
