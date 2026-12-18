import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/tables/contacts_table.dart';
import 'package:contacts_manager/data/local/tables/sync_metadata_table.dart';
import 'package:drift/drift.dart';

part 'contacts_dao.g.dart';

/// A persisted [ContactRow] paired with all remaining [SyncQueueRow] entries
/// referencing its `localId`.
class ContactWithQueueRows {
  const ContactWithQueueRows({required this.contact, required this.queueRows});

  final ContactRow contact;
  final List<SyncQueueRow> queueRows;
}

/// Parameterized data-access primitives for local contacts and sync metadata.
@DriftAccessor(tables: [ContactsTable, SyncMetadataTable])
class ContactsDao extends DatabaseAccessor<AppDatabase>
    with _$ContactsDaoMixin {
  ContactsDao(super.attachedDatabase);

  /// Escapes SQLite LIKE metacharacters (`\`, `%`, `_`) for use with `ESCAPE '\'`.
  static String escapeSqlLikePattern(String input) {
    return input
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  Future<void> insertOrReplaceContact(ContactsTableCompanion entry) async {
    await into(contactsTable).insertOnConflictUpdate(entry);
  }

  Future<void> upsertContacts(List<ContactsTableCompanion> entries) async {
    if (entries.isEmpty) return;
    await batch((b) {
      b.insertAllOnConflictUpdate(contactsTable, entries);
    });
  }

  Future<ContactRow?> findByLocalId(String localId) {
    return (select(
      contactsTable,
    )..where((tbl) => tbl.localId.equals(localId))).getSingleOrNull();
  }

  Future<ContactRow?> findByRemoteId(int remoteId) {
    return (select(
      contactsTable,
    )..where((tbl) => tbl.remoteId.equals(remoteId))).getSingleOrNull();
  }

  Stream<ContactRow?> watchByLocalId(String localId) {
    return (select(contactsTable)..where(
          (tbl) => tbl.localId.equals(localId) & tbl.isDeleted.equals(false),
        ))
        .watchSingleOrNull();
  }

  Stream<ContactWithQueueRows?> watchByLocalIdWithQueue(String localId) {
    final queueTable = attachedDatabase.syncQueueTable;
    final query =
        select(contactsTable).join([
          leftOuterJoin(
            queueTable,
            queueTable.contactLocalId.equalsExp(contactsTable.localId),
          ),
        ])..where(
          contactsTable.localId.equals(localId) &
              contactsTable.isDeleted.equals(false),
        );

    return query.watch().map((rows) {
      if (rows.isEmpty) return null;
      final contact = rows.first.readTable(contactsTable);
      final queueRows = rows
          .map((row) => row.readTableOrNull(queueTable))
          .whereType<SyncQueueRow>()
          .toList(growable: false);
      return ContactWithQueueRows(contact: contact, queueRows: queueRows);
    });
  }

  Stream<List<ContactRow>> watchActiveContacts({String query = ''}) {
    return _buildActiveQuery(query: query).watch();
  }

  Stream<List<ContactWithQueueRows>> watchActiveContactsWithQueue({
    String query = '',
  }) {
    final queueTable = attachedDatabase.syncQueueTable;
    final joined =
        select(contactsTable).join([
            leftOuterJoin(
              queueTable,
              queueTable.contactLocalId.equalsExp(contactsTable.localId),
            ),
          ])
          ..where(_activeContactsFilter(contactsTable, query))
          ..orderBy(_activeContactsOrdering(contactsTable));

    return joined.watch().map((rows) {
      final contactsById = <String, ContactRow>{};
      final queuesById = <String, List<SyncQueueRow>>{};
      for (final row in rows) {
        final contact = row.readTable(contactsTable);
        contactsById.putIfAbsent(contact.localId, () => contact);
        final queueRow = row.readTableOrNull(queueTable);
        if (queueRow != null) {
          queuesById.putIfAbsent(contact.localId, () => []).add(queueRow);
        }
      }
      return contactsById.entries
          .map(
            (entry) => ContactWithQueueRows(
              contact: entry.value,
              queueRows: queuesById[entry.key] ?? const [],
            ),
          )
          .toList(growable: false);
    });
  }

  Future<List<ContactRow>> getActiveContactsPage({
    required int limit,
    required int offset,
    String query = '',
  }) {
    final stmt = _buildActiveQuery(query: query)..limit(limit, offset: offset);
    return stmt.get();
  }

  Future<List<ContactWithQueueRows>> getActiveContactsPageWithQueue({
    required int limit,
    required int offset,
    String query = '',
  }) async {
    final contactRows = await (_buildActiveQuery(
      query: query,
    )..limit(limit, offset: offset)).get();
    if (contactRows.isEmpty) {
      return const [];
    }

    final queueTable = attachedDatabase.syncQueueTable;
    final ids = contactRows.map((c) => c.localId).toList(growable: false);
    final queueRows = await (select(
      queueTable,
    )..where((q) => q.contactLocalId.isIn(ids))).get();

    final queuesById = <String, List<SyncQueueRow>>{};
    for (final q in queueRows) {
      queuesById.putIfAbsent(q.contactLocalId, () => []).add(q);
    }

    return contactRows
        .map(
          (contact) => ContactWithQueueRows(
            contact: contact,
            queueRows: queuesById[contact.localId] ?? const [],
          ),
        )
        .toList(growable: false);
  }

  Future<int> updateContactFields(
    String localId,
    ContactsTableCompanion entry,
  ) {
    return (update(
      contactsTable,
    )..where((tbl) => tbl.localId.equals(localId))).write(entry);
  }

  Future<int> markSoftDeleted(
    String localId, {
    required int updatedAtMillis,
    String syncStatus = 'pending',
  }) {
    return (update(
      contactsTable,
    )..where((tbl) => tbl.localId.equals(localId))).write(
      ContactsTableCompanion(
        isDeleted: const Value(true),
        hasLocalOverride: const Value(true),
        syncStatus: Value(syncStatus),
        updatedAt: Value(updatedAtMillis),
      ),
    );
  }

  Future<int> hardDeleteContact(String localId) {
    return (delete(
      contactsTable,
    )..where((tbl) => tbl.localId.equals(localId))).go();
  }

  Future<int> countRemoteOriginContacts() async {
    final countExp = contactsTable.localId.count();
    final row =
        await (selectOnly(contactsTable)
              ..addColumns([countExp])
              ..where(contactsTable.origin.equals('remote')))
            .getSingle();
    return row.read(countExp) ?? 0;
  }

  Future<String?> getMetadata(String key) async {
    final row = await (select(
      syncMetadataTable,
    )..where((tbl) => tbl.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> setMetadata(String key, String value) async {
    await into(syncMetadataTable).insertOnConflictUpdate(
      SyncMetadataTableCompanion.insert(key: key, value: value),
    );
  }

  SimpleSelectStatement<$ContactsTableTable, ContactRow> _buildActiveQuery({
    String query = '',
  }) {
    return select(contactsTable)
      ..where((tbl) => _activeContactsFilter(tbl, query))
      ..orderBy([
        (tbl) => OrderingTerm.asc(tbl.firstName),
        (tbl) => OrderingTerm.asc(tbl.lastName),
        (tbl) => OrderingTerm.asc(tbl.localId),
      ]);
  }

  Expression<bool> _activeContactsFilter(
    $ContactsTableTable tbl,
    String query,
  ) {
    final active = tbl.isDeleted.equals(false);
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return active;
    }
    final escaped = escapeSqlLikePattern(trimmed);
    final pattern = '%$escaped%';
    final fullNameExpr = tbl.firstName + const Constant(' ') + tbl.lastName;
    final matchesSearch =
        tbl.firstName.like(pattern, escapeChar: r'\') |
        tbl.lastName.like(pattern, escapeChar: r'\') |
        fullNameExpr.like(pattern, escapeChar: r'\') |
        tbl.email.like(pattern, escapeChar: r'\');
    return active & matchesSearch;
  }

  List<OrderingTerm> _activeContactsOrdering($ContactsTableTable tbl) {
    return [
      OrderingTerm.asc(tbl.firstName),
      OrderingTerm.asc(tbl.lastName),
      OrderingTerm.asc(tbl.localId),
    ];
  }
}
