import 'dart:convert';
import 'dart:developer' as developer;

import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/daos/contacts_dao.dart';
import 'package:contacts_manager/data/local/daos/sync_queue_dao.dart';
import 'package:contacts_manager/data/mappers/contact_local_mapper.dart';
import 'package:contacts_manager/data/mappers/contact_remote_mapper.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/data/remote/dtos/users_page_dto.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

/// Local-first [ContactRepository] implementation backed by Drift/SQLite
/// and an optional [ContactsRemoteDataSource] for remote pagination and search.
class ContactRepositoryImpl implements ContactRepository {
  ContactRepositoryImpl({
    required AppDatabase database,
    required ContactsDao contactsDao,
    required SyncQueueDao syncQueueDao,
    required ContactValidator validator,
    Clock clock = const SystemClock(),
    String Function()? generateId,
    ContactsRemoteDataSource? remoteDataSource,
  }) : _database = database,
       _contactsDao = contactsDao,
       _syncQueueDao = syncQueueDao,
       _validator = validator,
       _clock = clock,
       _generateId = generateId ?? const Uuid().v4,
       _remoteDataSource = remoteDataSource;

  static const String _metaNextSkipKey = 'remote_next_skip';
  static const String _metaTotalKey = 'remote_total';

  final AppDatabase _database;
  final ContactsDao _contactsDao;
  final SyncQueueDao _syncQueueDao;
  final ContactValidator _validator;
  final Clock _clock;
  final String Function() _generateId;
  final ContactsRemoteDataSource? _remoteDataSource;

  CancelToken? _activeSearchCancelToken;
  int _activeSearchGeneration = 0;
  int _paginationEpoch = 0;

  @override
  Stream<List<Contact>> watchContacts({String query = ''}) {
    final normalized = _validator.normalizeSearchQuery(query);
    return _contactsDao
        .watchActiveContactsWithQueue(query: normalized)
        .map(
          (rows) => rows
              .map(
                (entry) => ContactLocalMapper.toDomainWithQueue(
                  entry.contact,
                  entry.queueRows,
                ),
              )
              .toList(),
        );
  }

  @override
  Stream<Contact?> watchContactById(String localId) {
    return _contactsDao
        .watchByLocalIdWithQueue(localId)
        .map(
          (entry) => entry == null
              ? null
              : ContactLocalMapper.toDomainWithQueue(
                  entry.contact,
                  entry.queueRows,
                ),
        );
  }

  @override
  Stream<int> watchPendingSyncCount() {
    return _syncQueueDao.watchOperationCount();
  }

  /// Reads a deterministic, non-deleted page of contacts from SQLite.
  @override
  Future<Result<List<Contact>>> getLocalContactsPage({
    required int limit,
    required int offset,
    String query = '',
  }) async {
    if (limit <= 0 || offset < 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid pagination parameters.',
          code: 'invalid_pagination',
        ),
      );
    }

    try {
      final normalized = _validator.normalizeSearchQuery(query);
      final rows = await _contactsDao.getActiveContactsPageWithQueue(
        limit: limit,
        offset: offset,
        query: normalized,
      );
      return Success(
        rows
            .map(
              (entry) => ContactLocalMapper.toDomainWithQueue(
                entry.contact,
                entry.queueRows,
              ),
            )
            .toList(),
      );
    } catch (error) {
      _logSanitizedStorageError('getLocalContactsPage', error);
      return const FailureResult(StorageFailure());
    }
  }

  @override
  Future<Result<PageFetchInfo>> fetchNextPage({int limit = 20}) async {
    if (limit <= 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid page size.',
          code: 'invalid_pagination',
        ),
      );
    }

    final remote = _remoteDataSource;
    if (remote == null) {
      return const FailureResult(
        ServerFailure(
          userMessage: 'Remote contact fetching is not enabled in this phase.',
          code: 'remote_not_configured',
          isRetryable: false,
        ),
      );
    }

    final requestEpoch = _paginationEpoch;

    try {
      final currentSkip =
          int.tryParse(
            await _contactsDao.getMetadata(_metaNextSkipKey) ?? '',
          ) ??
          0;
      final knownTotal = int.tryParse(
        await _contactsDao.getMetadata(_metaTotalKey) ?? '',
      );
      if (knownTotal != null && currentSkip >= knownTotal) {
        return Success(
          PageFetchInfo(
            fetchedCount: 0,
            totalRemote: knownTotal,
            nextSkip: currentSkip,
            hasMore: false,
          ),
        );
      }

      final remoteResult = await remote.fetchUsers(
        limit: limit,
        skip: currentSkip,
      );
      if (requestEpoch != _paginationEpoch) {
        return const FailureResult(CancelledFailure());
      }
      if (remoteResult case FailureResult<UsersPageDto>(:final failure)) {
        return FailureResult(failure);
      }

      final page = (remoteResult as Success<UsersPageDto>).value;
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
      final nextSkip = currentSkip + page.users.length;
      final hasMore = page.users.isNotEmpty && nextSkip < page.total;

      final committed = await _database.runInTransaction<bool>(() async {
        if (requestEpoch != _paginationEpoch) {
          return false;
        }
        await _reconcileRemoteUsers(page.users, nowMillis);
        await _contactsDao.setMetadata(_metaNextSkipKey, '$nextSkip');
        await _contactsDao.setMetadata(_metaTotalKey, '${page.total}');
        return true;
      });
      if (!committed) {
        return const FailureResult(CancelledFailure());
      }

      return Success(
        PageFetchInfo(
          fetchedCount: page.users.length,
          totalRemote: page.total,
          nextSkip: nextSkip,
          hasMore: hasMore,
        ),
      );
    } catch (error) {
      _logSanitizedStorageError('fetchNextPage', error);
      return const FailureResult(StorageFailure());
    }
  }

  @override
  Future<Result<PageFetchInfo>> refreshFirstPage({int limit = 20}) async {
    if (limit <= 0) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid page size.',
          code: 'invalid_pagination',
        ),
      );
    }

    final remote = _remoteDataSource;
    if (remote == null) {
      return const FailureResult(
        ServerFailure(
          userMessage: 'Remote contact refresh is not enabled in this phase.',
          code: 'remote_not_configured',
          isRetryable: false,
        ),
      );
    }

    final refreshEpoch = ++_paginationEpoch;

    try {
      final remoteResult = await remote.fetchUsers(limit: limit, skip: 0);
      if (refreshEpoch != _paginationEpoch) {
        return const FailureResult(CancelledFailure());
      }
      if (remoteResult case FailureResult<UsersPageDto>(:final failure)) {
        return FailureResult(failure);
      }

      final page = (remoteResult as Success<UsersPageDto>).value;
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
      final nextSkip = page.users.length;
      final hasMore = page.users.isNotEmpty && nextSkip < page.total;

      final committed = await _database.runInTransaction<bool>(() async {
        if (refreshEpoch != _paginationEpoch) {
          return false;
        }
        await _reconcileRemoteUsers(page.users, nowMillis);
        await _contactsDao.setMetadata(_metaNextSkipKey, '$nextSkip');
        await _contactsDao.setMetadata(_metaTotalKey, '${page.total}');
        return true;
      });
      if (!committed) {
        return const FailureResult(CancelledFailure());
      }

      return Success(
        PageFetchInfo(
          fetchedCount: page.users.length,
          totalRemote: page.total,
          nextSkip: nextSkip,
          hasMore: hasMore,
        ),
      );
    } catch (error) {
      _logSanitizedStorageError('refreshFirstPage', error);
      return const FailureResult(StorageFailure());
    }
  }

  @override
  Future<Result<void>> searchRemoteAndCache(String query) async {
    final normalized = _validator.normalizeSearchQuery(query);
    if (normalized.isEmpty) {
      return const Success<void>(null);
    }

    final remote = _remoteDataSource;
    if (remote == null) {
      return const FailureResult(
        ServerFailure(
          userMessage: 'Remote search is not enabled in this phase.',
          code: 'remote_not_configured',
          isRetryable: false,
        ),
      );
    }

    final previousToken = _activeSearchCancelToken;
    if (previousToken != null && !previousToken.isCancelled) {
      previousToken.cancel('Superseded by newer search query');
    }

    final token = CancelToken();
    _activeSearchCancelToken = token;
    final generation = ++_activeSearchGeneration;

    try {
      final remoteResult = await remote.searchUsers(
        query: normalized,
        cancelToken: token,
      );

      if (generation != _activeSearchGeneration) {
        return const FailureResult(CancelledFailure());
      }
      if (remoteResult case FailureResult<UsersPageDto>(:final failure)) {
        return FailureResult(failure);
      }

      final page = (remoteResult as Success<UsersPageDto>).value;
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;

      await _database.runInTransaction(() async {
        await _reconcileRemoteUsers(page.users, nowMillis);
      });

      return const Success<void>(null);
    } catch (error) {
      _logSanitizedStorageError('searchRemoteAndCache', error);
      return const FailureResult(StorageFailure());
    }
  }

  /// Safely reconciles a DummyJSON `POST /users/add` response against SQLite
  /// without violating `idx_contacts_remote_id` or overwriting existing IDs.
  Future<RemoteCreateAssociation> reconcileRemoteCreateResponse({
    required String localId,
    required RemoteCreateResult response,
  }) {
    return _database.runInTransaction(() async {
      final existing = await _contactsDao.findByLocalId(localId);
      if (existing == null) {
        return RemoteCreateAssociation.contactNotFound;
      }

      if (response.isSimulatedResponse || response.user.id <= 0) {
        return RemoteCreateAssociation.keptLocalOnly;
      }

      final occupant = await _contactsDao.findByRemoteId(response.user.id);
      if (occupant != null && occupant.localId != localId) {
        return RemoteCreateAssociation.keptLocalOnly;
      }

      await _contactsDao.updateContactFields(
        localId,
        ContactsTableCompanion(
          remoteId: Value(response.user.id),
          updatedAt: Value(_clock.nowUtc().millisecondsSinceEpoch),
        ),
      );
      return RemoteCreateAssociation.remoteIdAssigned;
    });
  }

  Future<void> _reconcileRemoteUsers(
    List<RemoteUserDto> users,
    int nowMillis,
  ) async {
    final dedupedById = <int, RemoteUserDto>{};
    for (final user in users) {
      dedupedById[user.id] = user;
    }

    for (final dto in dedupedById.values) {
      final existing = await _contactsDao.findByRemoteId(dto.id);
      if (existing == null) {
        await _contactsDao.insertOrReplaceContact(
          ContactRemoteMapper.toNewInsertCompanion(
            dto,
            localId: _generateId(),
            nowMillis: nowMillis,
          ),
        );
        continue;
      }

      final canOverwrite =
          !existing.isDeleted &&
          !existing.hasLocalOverride &&
          existing.syncStatus ==
              ContactLocalMapper.syncStatusToDb(SyncStatus.synced);
      if (!canOverwrite) {
        continue;
      }

      await _contactsDao.updateContactFields(
        existing.localId,
        ContactRemoteMapper.toRemoteRefreshCompanion(dto, nowMillis: nowMillis),
      );
    }
  }

  @override
  Future<Result<Contact>> createContact(ContactDraft draft) async {
    final validation = _validator.validateDraft(draft);
    if (validation case FailureResult<ContactDraft>(:final failure)) {
      return FailureResult(failure);
    }
    final normalized = (validation as Success<ContactDraft>).value;

    final localId = _generateId();
    final opId = _generateId();
    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    final payloadJson = _encodeDraftPayload(normalized);

    try {
      final createdRow = await _database.runInTransaction(() async {
        await _contactsDao.insertOrReplaceContact(
          ContactsTableCompanion.insert(
            localId: localId,
            remoteId: const Value(null),
            origin: ContactOrigin.local.name,
            firstName: normalized.firstName,
            lastName: Value(normalized.lastName),
            email: normalized.email ?? '',
            phone: normalized.phone ?? '',
            companyName: Value(normalized.companyName),
            jobTitle: Value(normalized.jobTitle),
            city: Value(normalized.city),
            country: Value(normalized.country),
            syncStatus: Value(
              ContactLocalMapper.syncStatusToDb(SyncStatus.pending),
            ),
            isDeleted: const Value(false),
            hasLocalOverride: const Value(true),
            createdAt: nowMillis,
            updatedAt: nowMillis,
          ),
        );

        await _syncQueueDao.enqueueOperation(
          opId: opId,
          contactLocalId: localId,
          operationType: 'CREATE',
          payloadJson: payloadJson,
          nextRetryAtMillis: nowMillis,
          createdAtMillis: nowMillis,
        );

        final row = await _contactsDao.findByLocalId(localId);
        if (row == null) {
          throw StateError('Created contact missing inside transaction.');
        }
        return row;
      });

      return Success(ContactLocalMapper.toDomain(createdRow));
    } catch (error) {
      _logSanitizedStorageError('createContact', error);
      return const FailureResult(StorageFailure());
    }
  }

  @override
  Future<Result<Contact>> updateContact(
    String localId,
    ContactDraft draft,
  ) async {
    if (localId.trim().isEmpty) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid contact identifier.',
          code: 'invalid_id',
        ),
      );
    }

    final validation = _validator.validateDraft(draft);
    if (validation case FailureResult<ContactDraft>(:final failure)) {
      return FailureResult(failure);
    }
    final normalized = (validation as Success<ContactDraft>).value;

    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    final payloadJson = _encodeDraftPayload(normalized);

    try {
      final result = await _database.runInTransaction<Result<Contact>>(
        () async {
          final existing = await _contactsDao.findByLocalId(localId);
          if (existing == null || existing.isDeleted) {
            return const FailureResult(
              ValidationFailure(
                userMessage: 'Contact was not found.',
                code: 'contact_not_found',
              ),
            );
          }

          final ops = await _syncQueueDao.getOperationsForContact(localId);
          final mutableCreate = _findLastMutableOp(ops, 'CREATE');
          var preservedFailedState = false;
          if (mutableCreate != null) {
            preservedFailedState = await _coalesceIntoMutableOp(
              mutableCreate,
              payloadJson: payloadJson,
              nowMillis: nowMillis,
            );
            await _deleteObsoleteUpdates(ops);
          } else {
            final mutableUpdate = _findLastMutableOp(ops, 'UPDATE');
            if (mutableUpdate != null) {
              preservedFailedState = await _coalesceIntoMutableOp(
                mutableUpdate,
                payloadJson: payloadJson,
                nowMillis: nowMillis,
              );
            } else {
              await _syncQueueDao.enqueueOperation(
                opId: _generateId(),
                contactLocalId: localId,
                operationType: 'UPDATE',
                payloadJson: payloadJson,
                nextRetryAtMillis: nowMillis,
                createdAtMillis: nowMillis,
              );
            }
          }

          await _contactsDao.updateContactFields(
            localId,
            ContactsTableCompanion(
              firstName: Value(normalized.firstName),
              lastName: Value(normalized.lastName),
              email: Value(normalized.email ?? ''),
              phone: Value(normalized.phone ?? ''),
              companyName: Value(normalized.companyName),
              jobTitle: Value(normalized.jobTitle),
              city: Value(normalized.city),
              country: Value(normalized.country),
              hasLocalOverride: const Value(true),
              syncStatus: Value(
                ContactLocalMapper.syncStatusToDb(
                  preservedFailedState ? SyncStatus.failed : SyncStatus.pending,
                ),
              ),
              lastSyncError: preservedFailedState
                  ? const Value.absent()
                  : const Value(null),
              updatedAt: Value(nowMillis),
            ),
          );

          final updatedRow = await _contactsDao.findByLocalId(localId);
          if (updatedRow == null) {
            throw StateError('Updated contact missing inside transaction.');
          }
          return Success(ContactLocalMapper.toDomain(updatedRow));
        },
      );

      return result;
    } catch (error) {
      _logSanitizedStorageError('updateContact', error);
      return const FailureResult(StorageFailure());
    }
  }

  @override
  Future<Result<void>> deleteContact(String localId) async {
    if (localId.trim().isEmpty) {
      return const FailureResult(
        ValidationFailure(
          userMessage: 'Invalid contact identifier.',
          code: 'invalid_id',
        ),
      );
    }

    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;

    try {
      return await _database.runInTransaction<Result<void>>(() async {
        final existing = await _contactsDao.findByLocalId(localId);
        if (existing == null || existing.isDeleted) {
          return const FailureResult(
            ValidationFailure(
              userMessage: 'Contact was not found.',
              code: 'contact_not_found',
            ),
          );
        }

        final ops = await _syncQueueDao.getOperationsForContact(localId);
        final hasInFlight = ops.any((op) => op.status == 'in_flight');
        final neverSyncedLocally =
            existing.origin == ContactOrigin.local.name &&
            existing.remoteId == null;

        if (neverSyncedLocally && !hasInFlight) {
          await _syncQueueDao.deleteOperationsForContactByStatuses(
            localId,
            const ['pending', 'failed', 'permanent_failed'],
          );
          await _contactsDao.hardDeleteContact(localId);
          return const Success<void>(null);
        }

        await _contactsDao.markSoftDeleted(
          localId,
          updatedAtMillis: nowMillis,
          syncStatus: ContactLocalMapper.syncStatusToDb(SyncStatus.pending),
        );

        await _deleteObsoleteUpdates(ops);

        final hasDeleteOp = ops.any((op) => op.operationType == 'DELETE');
        if (!hasDeleteOp) {
          await _syncQueueDao.enqueueOperation(
            opId: _generateId(),
            contactLocalId: localId,
            operationType: 'DELETE',
            payloadJson: '{}',
            nextRetryAtMillis: nowMillis,
            createdAtMillis: nowMillis,
          );
        }

        return const Success<void>(null);
      });
    } catch (error) {
      _logSanitizedStorageError('deleteContact', error);
      return const FailureResult(StorageFailure());
    }
  }

  Future<bool> _coalesceIntoMutableOp(
    SyncQueueRow target, {
    required String payloadJson,
    required int nowMillis,
  }) async {
    if (target.status == 'pending') {
      await _syncQueueDao.updatePayloadAndReset(
        target.opId,
        payloadJson: payloadJson,
        nextRetryAtMillis: nowMillis,
        updatedAtMillis: nowMillis,
      );
      return false;
    }

    await _syncQueueDao.updatePayloadPreservingRetryState(
      target.opId,
      payloadJson: payloadJson,
      updatedAtMillis: nowMillis,
    );
    return true;
  }

  Future<void> _deleteObsoleteUpdates(List<SyncQueueRow> ops) async {
    for (final op in ops) {
      if (op.operationType == 'UPDATE' && _isMutableStatus(op.status)) {
        await _syncQueueDao.deleteOperation(op.opId);
      }
    }
  }

  static SyncQueueRow? _findLastMutableOp(
    List<SyncQueueRow> ops,
    String operationType,
  ) {
    for (var i = ops.length - 1; i >= 0; i--) {
      final op = ops[i];
      if (op.operationType == operationType && _isMutableStatus(op.status)) {
        return op;
      }
    }
    return null;
  }

  static bool _isMutableStatus(String status) {
    return status == 'pending' ||
        status == 'failed' ||
        status == 'permanent_failed';
  }

  static String _encodeDraftPayload(ContactDraft draft) {
    return jsonEncode(<String, Object?>{
      'firstName': draft.firstName,
      'lastName': draft.lastName,
      'email': draft.email ?? '',
      'phone': draft.phone ?? '',
      if (draft.companyName != null) 'companyName': draft.companyName,
      if (draft.jobTitle != null) 'jobTitle': draft.jobTitle,
      if (draft.city != null) 'city': draft.city,
      if (draft.country != null) 'country': draft.country,
    });
  }

  static void _logSanitizedStorageError(String operation, Object error) {
    if (kDebugMode) {
      developer.log(
        'Storage failure in $operation (${error.runtimeType})',
        name: 'storage',
      );
    }
  }
}
