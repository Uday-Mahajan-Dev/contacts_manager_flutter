import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/core/utils/clock.dart';
import 'package:contacts_manager/data/local/app_database.dart';
import 'package:contacts_manager/data/local/daos/contacts_dao.dart';
import 'package:contacts_manager/data/local/daos/sync_queue_dao.dart';
import 'package:contacts_manager/data/mappers/contact_local_mapper.dart';
import 'package:contacts_manager/data/remote/contacts_remote_datasource.dart';
import 'package:contacts_manager/data/remote/dtos/contact_dto.dart';
import 'package:contacts_manager/data/remote/dtos/remote_mutation_result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

/// Persistent offline-first synchronization engine implementing [SyncRepository].
///
/// Guarantees:
/// - Single-flight execution across manual, connectivity, and scheduled triggers.
/// - Startup/pass recovery of interrupted `in_flight` queue operations.
/// - Per-contact FIFO ordering with head-of-line blocking on retries/failures.
/// - Non-blocking progression across unrelated contacts.
/// - Network HTTP requests execute outside SQLite write transactions.
/// - Local state reconciliation and queue acknowledgement occur atomically.
/// - DummyJSON simulated CREATE/UPDATE/DELETE writes are never promoted to
///   durable `synced` state or assigned repeated simulated remote ID `209`.
class SyncEngine implements SyncRepository {
  SyncEngine({
    required AppDatabase database,
    required ContactsDao contactsDao,
    required SyncQueueDao syncQueueDao,
    required ContactsRemoteDataSource remoteDataSource,
    required ConnectivityService connectivityService,
    Clock clock = const SystemClock(),
    int Function()? jitterSecondsGenerator,
    Duration baseBackoff = const Duration(seconds: 2),
    Duration maxBackoff = const Duration(seconds: 300),
    Duration maxJitter = const Duration(seconds: 2),
    void Function(Object error, StackTrace stackTrace)? onBackgroundSyncError,
  }) : _database = database,
       _contactsDao = contactsDao,
       _syncQueueDao = syncQueueDao,
       _remoteDataSource = remoteDataSource,
       _connectivityService = connectivityService,
       _clock = clock,
       _jitterSecondsGenerator = jitterSecondsGenerator,
       _baseBackoff = baseBackoff,
       _maxBackoff = maxBackoff,
       _maxJitter = maxJitter,
       _onBackgroundSyncError = onBackgroundSyncError;

  static const int _headBatchSize = 20;

  final AppDatabase _database;
  final ContactsDao _contactsDao;
  final SyncQueueDao _syncQueueDao;
  final ContactsRemoteDataSource _remoteDataSource;
  final ConnectivityService _connectivityService;
  final Clock _clock;
  final int Function()? _jitterSecondsGenerator;
  final Duration _baseBackoff;
  final Duration _maxBackoff;
  final Duration _maxJitter;
  final void Function(Object error, StackTrace stackTrace)?
  _onBackgroundSyncError;
  final math.Random _random = math.Random();
  final Map<String, RemoteCreateResult> _unackedCreateResults = {};

  StreamSubscription<bool>? _connectivitySubscription;
  Timer? _retryTimer;
  Future<SyncRunSummary>? _activeSyncFuture;
  Future<void>? _disposeFuture;
  bool _syncRequestedWhileRunning = false;
  bool _pendingIgnoreBackoff = false;
  bool _started = false;
  bool _isDisposed = false;

  /// Begins listening for connectivity transitions to trigger synchronization.
  void start() {
    if (_isDisposed || _started) {
      return;
    }
    _started = true;
    _connectivitySubscription = _connectivityService.onConnectivityChanged
        .listen((hasTransport) {
          if (_isDisposed || !hasTransport) {
            return;
          }
          _triggerBackgroundSync();
        });
  }

  /// Stops new triggers, cancels timers/subscriptions, and waits for any active
  /// pass and durable database reconciliation to complete idempotently.
  Future<void> dispose() {
    return _disposeFuture ??= _performDispose();
  }

  Future<void> _performDispose() async {
    _isDisposed = true;
    _started = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    await _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    final active = _activeSyncFuture;
    if (active != null) {
      try {
        await active;
      } catch (_) {
        // Active pass failure is already reported or persisted; disposal still completes.
      }
    }
    _retryTimer?.cancel();
    _retryTimer = null;
    _unackedCreateResults.clear();
  }

  void _triggerBackgroundSync() {
    if (_isDisposed) {
      return;
    }
    unawaited(_runBackgroundSync());
  }

  Future<void> _runBackgroundSync() async {
    try {
      await syncPendingOperations();
    } catch (error, stackTrace) {
      if (_onBackgroundSyncError != null) {
        _onBackgroundSyncError(error, stackTrace);
      } else if (kDebugMode) {
        developer.log(
          'Background sync failed (${error.runtimeType})',
          name: 'sync',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (_started && !_isDisposed) {
        final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
        final delay = computeBackoffDelay(0);
        _scheduleRetryTimer(nowMillis + delay.inMilliseconds, nowMillis);
      }
    }
  }

  /// Computes capped exponential backoff plus deterministic or random jitter.
  Duration computeBackoffDelay(int completedRetryCount) {
    final exponent = completedRetryCount < 0 ? 0 : completedRetryCount;
    final maxMillis = _maxBackoff.inMilliseconds;
    var delayMillis = _baseBackoff.inMilliseconds;
    for (var i = 0; i < exponent && delayMillis < maxMillis; i++) {
      delayMillis *= 2;
    }
    if (delayMillis > maxMillis) {
      delayMillis = maxMillis;
    }

    final maxJitterSeconds = _maxJitter.inSeconds < 0
        ? 0
        : _maxJitter.inSeconds;
    final rawJitter = _jitterSecondsGenerator != null
        ? _jitterSecondsGenerator()
        : (maxJitterSeconds == 0 ? 0 : _random.nextInt(maxJitterSeconds + 1));
    final clampedJitter = rawJitter.clamp(0, maxJitterSeconds);
    return Duration(milliseconds: delayMillis + (clampedJitter * 1000));
  }

  @override
  Future<SyncRunSummary> syncPendingOperations({bool ignoreBackoff = false}) {
    if (_isDisposed) {
      return Future.value(
        const SyncRunSummary(
          attemptedCount: 0,
          succeededCount: 0,
          failedCount: 0,
          skippedBackoffCount: 0,
          abortedDueToNetwork: false,
        ),
      );
    }
    final active = _activeSyncFuture;
    if (active != null) {
      _syncRequestedWhileRunning = true;
      if (ignoreBackoff) {
        _pendingIgnoreBackoff = true;
      }
      return active;
    }

    late final Future<SyncRunSummary> runFuture;
    runFuture = _runSyncLoop(initialIgnoreBackoff: ignoreBackoff).whenComplete(
      () {
        if (identical(_activeSyncFuture, runFuture)) {
          _activeSyncFuture = null;
        }
      },
    );
    _activeSyncFuture = runFuture;
    return runFuture;
  }

  @override
  Future<void> retryContactSync(String contactLocalId) async {
    if (_isDisposed) {
      return;
    }
    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    await _database.runInTransaction(() async {
      final ops = await _syncQueueDao.getOperationsForContact(contactLocalId);
      var resetAny = false;
      for (final op in ops) {
        if (op.status == ContactLocalMapper.opStatusToDb(SyncOpStatus.failed) ||
            op.status ==
                ContactLocalMapper.opStatusToDb(SyncOpStatus.permanentFailed)) {
          await _syncQueueDao.resetOperationForManualRetry(
            op.opId,
            nextRetryAtMillis: nowMillis,
            updatedAtMillis: nowMillis,
          );
          resetAny = true;
        }
      }
      if (resetAny) {
        await _contactsDao.updateContactFields(
          contactLocalId,
          ContactsTableCompanion(
            syncStatus: Value(
              ContactLocalMapper.syncStatusToDb(SyncStatus.pending),
            ),
            updatedAt: Value(nowMillis),
          ),
        );
      }
    });
    if (!_isDisposed) {
      await syncPendingOperations(ignoreBackoff: false);
    }
  }

  Future<SyncRunSummary> _runSyncLoop({
    required bool initialIgnoreBackoff,
  }) async {
    var ignoreBackoff = initialIgnoreBackoff;
    var latestSummary = const SyncRunSummary(
      attemptedCount: 0,
      succeededCount: 0,
      failedCount: 0,
      skippedBackoffCount: 0,
      abortedDueToNetwork: false,
    );

    while (!_isDisposed) {
      _syncRequestedWhileRunning = false;
      _pendingIgnoreBackoff = false;

      latestSummary = await _executeSinglePass(ignoreBackoff: ignoreBackoff);

      if (!_syncRequestedWhileRunning || _isDisposed) {
        break;
      }
      ignoreBackoff = _pendingIgnoreBackoff;
    }

    return latestSummary;
  }

  Future<SyncRunSummary> _executeSinglePass({
    required bool ignoreBackoff,
  }) async {
    _retryTimer?.cancel();
    _retryTimer = null;

    final startMillis = _clock.nowUtc().millisecondsSinceEpoch;
    await _syncQueueDao.recoverInterruptedInFlight(
      updatedAtMillis: startMillis,
    );

    final blockedContacts = <String>{};
    final countedBackoffOps = <String>{};
    var attemptedCount = 0;
    var succeededCount = 0;
    var failedCount = 0;
    var abortedDueToNetwork = false;
    int? earliestFutureRetryAtMillis;

    final hasTransport = await _connectivityService.hasNetworkTransport();
    if (!hasTransport) {
      var hasQueuedWork = false;
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
      while (!_isDisposed) {
        final heads = await _syncQueueDao.getCandidateHeadOperations(
          excludedContactIds: blockedContacts,
          limit: _headBatchSize,
        );
        if (heads.isEmpty) {
          break;
        }
        hasQueuedWork = true;
        for (final op in heads) {
          blockedContacts.add(op.contactLocalId);
          if (op.status ==
                  ContactLocalMapper.opStatusToDb(SyncOpStatus.failed) &&
              op.nextRetryAt > nowMillis) {
            countedBackoffOps.add(op.opId);
            if (earliestFutureRetryAtMillis == null ||
                op.nextRetryAt < earliestFutureRetryAtMillis) {
              earliestFutureRetryAtMillis = op.nextRetryAt;
            }
          }
        }
        if (heads.length < _headBatchSize) {
          break;
        }
      }

      if (_started && !_isDisposed && earliestFutureRetryAtMillis != null) {
        _scheduleRetryTimer(
          earliestFutureRetryAtMillis,
          _clock.nowUtc().millisecondsSinceEpoch,
        );
      }

      return SyncRunSummary(
        attemptedCount: 0,
        succeededCount: 0,
        failedCount: 0,
        skippedBackoffCount: countedBackoffOps.length,
        abortedDueToNetwork: hasQueuedWork,
      );
    }

    while (!_isDisposed) {
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
      final ops = await _syncQueueDao.getCandidateHeadOperations(
        excludedContactIds: blockedContacts,
        limit: _headBatchSize,
      );
      if (ops.isEmpty) {
        break;
      }

      final nextOp = _selectNextEligibleOperation(
        ops: ops,
        nowMillis: nowMillis,
        ignoreBackoff: ignoreBackoff,
        blockedContacts: blockedContacts,
        countedBackoffOps: countedBackoffOps,
        onFutureRetryDeadline: (deadlineMillis) {
          if (earliestFutureRetryAtMillis == null ||
              deadlineMillis < earliestFutureRetryAtMillis!) {
            earliestFutureRetryAtMillis = deadlineMillis;
          }
        },
      );

      if (nextOp == null) {
        if (ops.length < _headBatchSize) {
          break;
        }
        continue;
      }

      final outcome = await _processOperation(nextOp);
      if (outcome.staleClaim) {
        continue;
      }

      attemptedCount++;
      if (outcome.succeeded) {
        succeededCount++;
      } else {
        failedCount++;
        blockedContacts.add(nextOp.contactLocalId);
        if (outcome.nextRetryAtMillis != null &&
            (earliestFutureRetryAtMillis == null ||
                outcome.nextRetryAtMillis! < earliestFutureRetryAtMillis!)) {
          earliestFutureRetryAtMillis = outcome.nextRetryAtMillis;
        }
        if (outcome.abortedDueToNetwork) {
          abortedDueToNetwork = true;
          break;
        }
      }
    }

    if (_started && !_isDisposed && earliestFutureRetryAtMillis != null) {
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
      if (!abortedDueToNetwork || earliestFutureRetryAtMillis! > nowMillis) {
        _scheduleRetryTimer(earliestFutureRetryAtMillis!, nowMillis);
      }
    }

    return SyncRunSummary(
      attemptedCount: attemptedCount,
      succeededCount: succeededCount,
      failedCount: failedCount,
      skippedBackoffCount: countedBackoffOps.length,
      abortedDueToNetwork: abortedDueToNetwork,
    );
  }

  SyncQueueRow? _selectNextEligibleOperation({
    required List<SyncQueueRow> ops,
    required int nowMillis,
    required bool ignoreBackoff,
    required Set<String> blockedContacts,
    required Set<String> countedBackoffOps,
    required void Function(int deadlineMillis) onFutureRetryDeadline,
  }) {
    final pendingStatus = ContactLocalMapper.opStatusToDb(SyncOpStatus.pending);
    final failedStatus = ContactLocalMapper.opStatusToDb(SyncOpStatus.failed);
    final inFlightStatus = ContactLocalMapper.opStatusToDb(
      SyncOpStatus.inFlight,
    );
    final permanentFailedStatus = ContactLocalMapper.opStatusToDb(
      SyncOpStatus.permanentFailed,
    );

    for (final op in ops) {
      if (blockedContacts.contains(op.contactLocalId)) {
        continue;
      }

      // First unresolved operation determines head-of-line eligibility for this contact.
      if (op.status == permanentFailedStatus || op.status == inFlightStatus) {
        blockedContacts.add(op.contactLocalId);
        continue;
      }

      if (!ignoreBackoff &&
          op.status == failedStatus &&
          op.nextRetryAt > nowMillis) {
        blockedContacts.add(op.contactLocalId);
        countedBackoffOps.add(op.opId);
        onFutureRetryDeadline(op.nextRetryAt);
        continue;
      }

      if (op.status != pendingStatus && op.status != failedStatus) {
        blockedContacts.add(op.contactLocalId);
        continue;
      }

      return op;
    }

    return null;
  }

  void _scheduleRetryTimer(int targetMillis, int nowMillis) {
    final remainingMs = targetMillis - nowMillis;
    final delay = Duration(milliseconds: remainingMs < 0 ? 0 : remainingMs);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, _triggerBackgroundSync);
  }

  Future<_OpOutcome> _processOperation(SyncQueueRow op) async {
    final contact = await _contactsDao.findByLocalId(op.contactLocalId);
    if (contact == null) {
      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'missing_local_contact',
        updateContact: false,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    switch (op.operationType) {
      case 'CREATE':
        return _processCreate(op, contact);
      case 'UPDATE':
        return _processUpdate(op, contact);
      case 'DELETE':
        return _processDelete(op, contact);
      default:
        final persisted = await _persistPermanentFailure(
          op: op,
          errorCode: 'unsupported_op_type',
          updateContact: true,
        );
        return persisted
            ? const _OpOutcome.permanentFailure()
            : _OpOutcome.localError(
                nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
              );
    }
  }

  Future<_OpOutcome> _processCreate(SyncQueueRow op, ContactRow contact) async {
    final payload = _parseWritePayload(op.payloadJson);
    if (payload == null) {
      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'invalid_queued_payload',
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    final claim = await _markOperationInFlight(op);
    if (claim == _ClaimStatus.stale) {
      return const _OpOutcome.staleClaim();
    }
    if (claim == _ClaimStatus.error) {
      return _OpOutcome.localError(
        nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
      );
    }

    final cachedCreate = _unackedCreateResults[op.opId];
    final Result<RemoteCreateResult> remoteResult;
    if (cachedCreate != null) {
      remoteResult = Success<RemoteCreateResult>(cachedCreate);
    } else {
      if (_isDisposed) {
        await _restorePendingOnShutdown(op);
        return _OpOutcome.localError(
          nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
        );
      }
      remoteResult = await _remoteDataSource.createUser(payload);
      if (remoteResult case Success<RemoteCreateResult>(:final value)) {
        _unackedCreateResults[op.opId] = value;
      }
    }

    switch (remoteResult) {
      case FailureResult<RemoteCreateResult>(:final failure):
        return _handleRemoteFailure(op, failure);
      case Success<RemoteCreateResult>(:final value):
        try {
          var conflicted = false;
          var conflictPersisted = false;
          await _database.runInTransaction(() async {
            final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
            if (!value.isSimulatedResponse) {
              final remoteId = value.user.id;
              if (remoteId <= 0) {
                conflicted = true;
                await _markPermanentFailureInTx(
                  op: op,
                  errorCode: 'invalid_remote_id',
                  nowMillis: nowMillis,
                  updateContact: true,
                );
                conflictPersisted = true;
                return;
              }
              final existingOwner = await _contactsDao.findByRemoteId(remoteId);
              if (existingOwner != null &&
                  existingOwner.localId != op.contactLocalId) {
                conflicted = true;
                await _markPermanentFailureInTx(
                  op: op,
                  errorCode: 'remote_id_conflict',
                  nowMillis: nowMillis,
                  updateContact: true,
                );
                conflictPersisted = true;
                return;
              }
            }

            await _syncQueueDao.deleteOperation(op.opId);
            final remainingOps = await _syncQueueDao.getOperationsForContact(
              op.contactLocalId,
            );
            final nextStatus = _deriveStatusWithRemainingOps(
              remainingOps: remainingOps,
              completedStatus: value.isSimulatedResponse
                  ? SyncStatus.localOnly
                  : SyncStatus.synced,
            );

            await _contactsDao.updateContactFields(
              op.contactLocalId,
              ContactsTableCompanion(
                remoteId: value.isSimulatedResponse
                    ? const Value.absent()
                    : Value(value.user.id),
                syncStatus: Value(
                  ContactLocalMapper.syncStatusToDb(nextStatus),
                ),
                updatedAt: Value(nowMillis),
              ),
            );
          });

          if (!conflicted || conflictPersisted) {
            _unackedCreateResults.remove(op.opId);
          }

          return conflicted
              ? const _OpOutcome.permanentFailure()
              : const _OpOutcome.success();
        } catch (_) {
          final nextRetryAtMillis = await _persistLocalAckFailure(op);
          return _OpOutcome.localError(nextRetryAtMillis: nextRetryAtMillis);
        }
    }
  }

  Future<_OpOutcome> _processUpdate(SyncQueueRow op, ContactRow contact) async {
    final payload = _parseWritePayload(op.payloadJson);
    if (payload == null) {
      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'invalid_queued_payload',
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    final remoteId = contact.remoteId;
    if (remoteId == null) {
      if (contact.origin == 'local') {
        final claim = await _markOperationInFlight(op);
        if (claim == _ClaimStatus.stale) {
          return const _OpOutcome.staleClaim();
        }
        if (claim == _ClaimStatus.error) {
          return _OpOutcome.localError(
            nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
          );
        }
        try {
          await _database.runInTransaction(() async {
            final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
            await _syncQueueDao.deleteOperation(op.opId);
            final remainingOps = await _syncQueueDao.getOperationsForContact(
              op.contactLocalId,
            );
            final nextStatus = _deriveStatusWithRemainingOps(
              remainingOps: remainingOps,
              completedStatus: SyncStatus.localOnly,
            );
            await _contactsDao.updateContactFields(
              op.contactLocalId,
              ContactsTableCompanion(
                syncStatus: Value(
                  ContactLocalMapper.syncStatusToDb(nextStatus),
                ),
                updatedAt: Value(nowMillis),
              ),
            );
          });
          return const _OpOutcome.success();
        } catch (_) {
          final nextRetryAtMillis = await _persistLocalAckFailure(op);
          return _OpOutcome.localError(nextRetryAtMillis: nextRetryAtMillis);
        }
      }

      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'missing_remote_id',
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    if (remoteId <= 0) {
      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'invalid_remote_id',
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    final claim = await _markOperationInFlight(op);
    if (claim == _ClaimStatus.stale) {
      return const _OpOutcome.staleClaim();
    }
    if (claim == _ClaimStatus.error) {
      return _OpOutcome.localError(
        nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
      );
    }

    if (_isDisposed) {
      await _restorePendingOnShutdown(op);
      return _OpOutcome.localError(
        nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
      );
    }

    final remoteResult = await _remoteDataSource.updateUser(
      remoteId: remoteId,
      payload: payload,
    );

    switch (remoteResult) {
      case FailureResult<RemoteUserDto>(:final failure):
        return _handleRemoteFailure(op, failure);
      case Success<RemoteUserDto>():
        try {
          await _database.runInTransaction(() async {
            final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
            await _syncQueueDao.deleteOperation(op.opId);
            final remainingOps = await _syncQueueDao.getOperationsForContact(
              op.contactLocalId,
            );
            final nextStatus = _deriveStatusWithRemainingOps(
              remainingOps: remainingOps,
              // DummyJSON PUT responses are simulated; never promote to synced.
              completedStatus: SyncStatus.localOnly,
            );
            await _contactsDao.updateContactFields(
              op.contactLocalId,
              ContactsTableCompanion(
                hasLocalOverride: const Value(true),
                syncStatus: Value(
                  ContactLocalMapper.syncStatusToDb(nextStatus),
                ),
                updatedAt: Value(nowMillis),
              ),
            );
          });
          return const _OpOutcome.success();
        } catch (_) {
          final nextRetryAtMillis = await _persistLocalAckFailure(op);
          return _OpOutcome.localError(nextRetryAtMillis: nextRetryAtMillis);
        }
    }
  }

  Future<_OpOutcome> _processDelete(SyncQueueRow op, ContactRow contact) async {
    final remoteId = contact.remoteId;
    if (remoteId == null) {
      if (contact.origin == 'local') {
        final claim = await _markOperationInFlight(op);
        if (claim == _ClaimStatus.stale) {
          return const _OpOutcome.staleClaim();
        }
        if (claim == _ClaimStatus.error) {
          return _OpOutcome.localError(
            nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
          );
        }
        try {
          await _database.runInTransaction(() async {
            final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
            await _syncQueueDao.deleteOperation(op.opId);
            final remainingOps = await _syncQueueDao.getOperationsForContact(
              op.contactLocalId,
            );
            if (remainingOps.isEmpty) {
              await _contactsDao.hardDeleteContact(op.contactLocalId);
            } else {
              final nextStatus = _deriveStatusWithRemainingOps(
                remainingOps: remainingOps,
                completedStatus: SyncStatus.localOnly,
              );
              await _contactsDao.markSoftDeleted(
                op.contactLocalId,
                updatedAtMillis: nowMillis,
                syncStatus: ContactLocalMapper.syncStatusToDb(nextStatus),
              );
            }
          });
          return const _OpOutcome.success();
        } catch (_) {
          final nextRetryAtMillis = await _persistLocalAckFailure(op);
          return _OpOutcome.localError(nextRetryAtMillis: nextRetryAtMillis);
        }
      }

      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'missing_remote_id',
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    if (remoteId <= 0) {
      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: 'invalid_remote_id',
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    final claim = await _markOperationInFlight(op);
    if (claim == _ClaimStatus.stale) {
      return const _OpOutcome.staleClaim();
    }
    if (claim == _ClaimStatus.error) {
      return _OpOutcome.localError(
        nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
      );
    }

    if (_isDisposed) {
      await _restorePendingOnShutdown(op);
      return _OpOutcome.localError(
        nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
      );
    }

    final remoteResult = await _remoteDataSource.deleteUser(remoteId: remoteId);

    switch (remoteResult) {
      case FailureResult<RemoteDeleteResult>(:final failure):
        return _handleRemoteFailure(op, failure);
      case Success<RemoteDeleteResult>():
        try {
          await _database.runInTransaction(() async {
            final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
            await _syncQueueDao.deleteOperation(op.opId);
            final remainingOps = await _syncQueueDao.getOperationsForContact(
              op.contactLocalId,
            );
            final nextStatus = _deriveStatusWithRemainingOps(
              remainingOps: remainingOps,
              // DummyJSON DELETE is simulated; retain tombstone as localOnly.
              completedStatus: SyncStatus.localOnly,
            );
            await _contactsDao.updateContactFields(
              op.contactLocalId,
              ContactsTableCompanion(
                isDeleted: const Value(true),
                hasLocalOverride: const Value(true),
                syncStatus: Value(
                  ContactLocalMapper.syncStatusToDb(nextStatus),
                ),
                updatedAt: Value(nowMillis),
              ),
            );
          });
          return const _OpOutcome.success();
        } catch (_) {
          final nextRetryAtMillis = await _persistLocalAckFailure(op);
          return _OpOutcome.localError(nextRetryAtMillis: nextRetryAtMillis);
        }
    }
  }

  Future<_ClaimStatus> _markOperationInFlight(SyncQueueRow op) async {
    try {
      final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
      final pendingStatus = ContactLocalMapper.opStatusToDb(
        SyncOpStatus.pending,
      );
      final failedStatus = ContactLocalMapper.opStatusToDb(SyncOpStatus.failed);
      return await _database.runInTransaction<_ClaimStatus>(() async {
        final latest = await _syncQueueDao.findByOpId(op.opId);
        final contactOps = await _syncQueueDao.getOperationsForContact(
          op.contactLocalId,
        );
        if (latest == null ||
            contactOps.isEmpty ||
            contactOps.first.opId != op.opId ||
            (latest.status != pendingStatus && latest.status != failedStatus)) {
          return _ClaimStatus.stale;
        }
        await _syncQueueDao.updateOperationStatus(
          op.opId,
          status: ContactLocalMapper.opStatusToDb(SyncOpStatus.inFlight),
          updatedAtMillis: nowMillis,
        );
        await _contactsDao.updateContactFields(
          op.contactLocalId,
          ContactsTableCompanion(
            syncStatus: Value(
              ContactLocalMapper.syncStatusToDb(SyncStatus.inFlight),
            ),
            updatedAt: Value(nowMillis),
          ),
        );
        return _ClaimStatus.claimed;
      });
    } catch (_) {
      return _ClaimStatus.error;
    }
  }

  Future<void> _restorePendingOnShutdown(SyncQueueRow op) async {
    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    try {
      await _database.runInTransaction(() async {
        await _syncQueueDao.updateOperationStatus(
          op.opId,
          status: ContactLocalMapper.opStatusToDb(SyncOpStatus.pending),
          updatedAtMillis: nowMillis,
        );
        await _contactsDao.updateContactFields(
          op.contactLocalId,
          ContactsTableCompanion(
            syncStatus: Value(
              ContactLocalMapper.syncStatusToDb(SyncStatus.pending),
            ),
            updatedAt: Value(nowMillis),
          ),
        );
      });
    } catch (_) {
      // Recoverable on next startup pass via recoverInterruptedInFlight.
    }
  }

  Future<_OpOutcome> _handleRemoteFailure(
    SyncQueueRow op,
    AppFailure failure,
  ) async {
    final sanitizedError = _sanitizeFailureCode(failure);
    if (_isPermanentFailure(failure)) {
      final persisted = await _persistPermanentFailure(
        op: op,
        errorCode: sanitizedError,
        updateContact: true,
      );
      return persisted
          ? const _OpOutcome.permanentFailure()
          : _OpOutcome.localError(
              nextRetryAtMillis: _nextLocalBackoffMillis(op.retryCount),
            );
    }

    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    final delay = computeBackoffDelay(op.retryCount);
    final nextRetryAtMillis = nowMillis + delay.inMilliseconds;
    final nextRetryCount = op.retryCount + 1;

    try {
      await _database.runInTransaction(() async {
        await _syncQueueDao.updateRetryMetadata(
          op.opId,
          status: ContactLocalMapper.opStatusToDb(SyncOpStatus.failed),
          retryCount: nextRetryCount,
          nextRetryAtMillis: nextRetryAtMillis,
          lastError: sanitizedError,
          updatedAtMillis: nowMillis,
        );
        await _contactsDao.updateContactFields(
          op.contactLocalId,
          ContactsTableCompanion(
            syncStatus: Value(
              ContactLocalMapper.syncStatusToDb(SyncStatus.failed),
            ),
            updatedAt: Value(nowMillis),
          ),
        );
      });
    } catch (_) {
      // If persisting retry metadata fails, operation stays recoverable via in_flight recovery.
    }

    final isNetworkOrTimeout =
        failure is NetworkFailure || failure is TimeoutFailure;
    return _OpOutcome.transientFailure(
      abortedDueToNetwork: isNetworkOrTimeout,
      nextRetryAtMillis: nextRetryAtMillis,
    );
  }

  Future<bool> _persistPermanentFailure({
    required SyncQueueRow op,
    required String errorCode,
    required bool updateContact,
  }) async {
    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    try {
      await _database.runInTransaction(() async {
        await _markPermanentFailureInTx(
          op: op,
          errorCode: errorCode,
          nowMillis: nowMillis,
          updateContact: updateContact,
        );
      });
      return true;
    } catch (_) {
      // Leave queue row intact so caller can schedule bounded recovery.
      return false;
    }
  }

  Future<void> _markPermanentFailureInTx({
    required SyncQueueRow op,
    required String errorCode,
    required int nowMillis,
    required bool updateContact,
  }) async {
    await _syncQueueDao.updateRetryMetadata(
      op.opId,
      status: ContactLocalMapper.opStatusToDb(SyncOpStatus.permanentFailed),
      retryCount: op.retryCount,
      nextRetryAtMillis: op.nextRetryAt,
      lastError: errorCode,
      updatedAtMillis: nowMillis,
    );
    if (updateContact) {
      await _contactsDao.updateContactFields(
        op.contactLocalId,
        ContactsTableCompanion(
          syncStatus: Value(
            ContactLocalMapper.syncStatusToDb(SyncStatus.failed),
          ),
          updatedAt: Value(nowMillis),
        ),
      );
    }
  }

  int _nextLocalBackoffMillis(int retryCount) {
    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    return nowMillis + computeBackoffDelay(retryCount).inMilliseconds;
  }

  Future<int> _persistLocalAckFailure(SyncQueueRow op) async {
    final nowMillis = _clock.nowUtc().millisecondsSinceEpoch;
    final nextRetryAtMillis =
        nowMillis + computeBackoffDelay(op.retryCount).inMilliseconds;
    try {
      await _database.runInTransaction(() async {
        await _syncQueueDao.updateRetryMetadata(
          op.opId,
          status: ContactLocalMapper.opStatusToDb(SyncOpStatus.failed),
          retryCount: op.retryCount + 1,
          nextRetryAtMillis: nextRetryAtMillis,
          lastError: 'local_ack_transaction_failed',
          updatedAtMillis: nowMillis,
        );
        await _contactsDao.updateContactFields(
          op.contactLocalId,
          ContactsTableCompanion(
            syncStatus: Value(
              ContactLocalMapper.syncStatusToDb(SyncStatus.failed),
            ),
            updatedAt: Value(nowMillis),
          ),
        );
      });
    } catch (_) {
      // Recoverable on bounded retry / next pass via recoverInterruptedInFlight.
    }
    return nextRetryAtMillis;
  }

  SyncStatus _deriveStatusWithRemainingOps({
    required List<SyncQueueRow> remainingOps,
    required SyncStatus completedStatus,
  }) {
    if (remainingOps.isEmpty) {
      return completedStatus;
    }
    final inFlightStatus = ContactLocalMapper.opStatusToDb(
      SyncOpStatus.inFlight,
    );
    if (remainingOps.any((row) => row.status == inFlightStatus)) {
      return SyncStatus.inFlight;
    }
    final failedStatus = ContactLocalMapper.opStatusToDb(SyncOpStatus.failed);
    final permFailedStatus = ContactLocalMapper.opStatusToDb(
      SyncOpStatus.permanentFailed,
    );
    if (remainingOps.any(
      (row) => row.status == failedStatus || row.status == permFailedStatus,
    )) {
      return SyncStatus.failed;
    }
    return SyncStatus.pending;
  }

  bool _isPermanentFailure(AppFailure failure) {
    if (failure is ValidationFailure) {
      return true;
    }
    if (failure is ServerFailure) {
      return !failure.isRetryable;
    }
    return false;
  }

  String _sanitizeFailureCode(AppFailure failure) {
    if (failure is ServerFailure && failure.statusCode != null) {
      return '${failure.code}_http_${failure.statusCode}';
    }
    return failure.code;
  }

  RemoteUserWritePayload? _parseWritePayload(String payloadJson) {
    try {
      final decoded = jsonDecode(payloadJson);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final firstName = decoded['firstName'];
      final lastName = decoded['lastName'];
      final email = decoded['email'];
      final phone = decoded['phone'];
      final companyName = decoded['companyName'];
      final jobTitle = decoded['jobTitle'];
      final city = decoded['city'];
      final country = decoded['country'];

      if (firstName is! String || firstName.trim().isEmpty) {
        return null;
      }
      if ((lastName != null && lastName is! String) ||
          (email != null && email is! String) ||
          (phone != null && phone is! String) ||
          (companyName != null && companyName is! String) ||
          (jobTitle != null && jobTitle is! String) ||
          (city != null && city is! String) ||
          (country != null && country is! String)) {
        return null;
      }

      return RemoteUserWritePayload(
        firstName: firstName,
        lastName: lastName is String ? lastName : '',
        email: email is String ? email : '',
        phone: phone is String ? phone : '',
        companyName: companyName as String?,
        jobTitle: jobTitle as String?,
        city: city as String?,
        country: country as String?,
      );
    } on FormatException {
      return null;
    }
  }
}

enum _ClaimStatus { claimed, stale, error }

class _OpOutcome {
  const _OpOutcome.success()
    : succeeded = true,
      staleClaim = false,
      abortedDueToNetwork = false,
      nextRetryAtMillis = null;

  const _OpOutcome.staleClaim()
    : succeeded = false,
      staleClaim = true,
      abortedDueToNetwork = false,
      nextRetryAtMillis = null;

  const _OpOutcome.transientFailure({
    required this.abortedDueToNetwork,
    required this.nextRetryAtMillis,
  }) : succeeded = false,
       staleClaim = false;

  const _OpOutcome.permanentFailure()
    : succeeded = false,
      staleClaim = false,
      abortedDueToNetwork = false,
      nextRetryAtMillis = null;

  const _OpOutcome.localError({required this.nextRetryAtMillis})
    : succeeded = false,
      staleClaim = false,
      abortedDueToNetwork = false;

  final bool succeeded;
  final bool staleClaim;
  final bool abortedDueToNetwork;
  final int? nextRetryAtMillis;
}
