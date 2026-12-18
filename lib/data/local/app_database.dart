import 'dart:io';

import 'package:contacts_manager/data/local/daos/contacts_dao.dart';
import 'package:contacts_manager/data/local/daos/sync_queue_dao.dart';
import 'package:contacts_manager/data/local/tables/contacts_table.dart';
import 'package:contacts_manager/data/local/tables/sync_metadata_table.dart';
import 'package:contacts_manager/data/local/tables/sync_queue_table.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

/// Application SQLite database managed via Drift.
///
/// Always injected via Riverpod rather than accessed as a global singleton.
@DriftDatabase(
  tables: [ContactsTable, SyncQueueTable, SyncMetadataTable],
  daos: [ContactsDao, SyncQueueDao],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? _openProductionExecutor());

  AppDatabase.forTesting(super.executor);

  static const int currentSchemaVersion = 1;

  @override
  int get schemaVersion => currentSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    onUpgrade: (Migrator m, int from, int to) async {
      if (from > to) {
        throw StateError(
          'Unsupported database downgrade from schema v$from to v$to.',
        );
      }
      // Schema v1 is the initial version; future v1 -> v2+ migrations belong
      // here as incremental non-destructive schema transformations.
    },
    beforeOpen: (OpeningDetails details) async {
      await customStatement('PRAGMA foreign_keys = ON;');
    },
  );

  /// Exposes a database-level atomic transaction boundary for repository and
  /// sync engine orchestration in later phases.
  Future<T> runInTransaction<T>(Future<T> Function() action) {
    return transaction(action);
  }

  /// Creates a background-isolate [QueryExecutor] with SQLite foreign-key
  /// enforcement configured at connection setup time.
  static QueryExecutor openBackgroundExecutor(File dbFile) {
    return NativeDatabase.createInBackground(
      dbFile,
      setup: (database) {
        database.execute('PRAGMA foreign_keys = ON;');
      },
    );
  }
}

LazyDatabase _openProductionExecutor() {
  return LazyDatabase(() async {
    final supportDir = await getApplicationSupportDirectory();
    if (!await supportDir.exists()) {
      await supportDir.create(recursive: true);
    }
    final dbFile = File(p.join(supportDir.path, 'contacts_manager.sqlite'));
    return AppDatabase.openBackgroundExecutor(dbFile);
  });
}
