import 'package:equatable/equatable.dart';

/// Supported offline queue mutation types.
enum SyncOpType { create, update, delete }

/// Lifecycle state of an entry in the persistent synchronization queue.
enum SyncOpStatus { pending, inFlight, failed, permanentFailed }

/// Immutable representation of a queued offline mutation.
class SyncOperation extends Equatable {
  const SyncOperation({
    required this.opId,
    required this.sequenceNo,
    required this.contactLocalId,
    required this.operationType,
    required this.payloadJson,
    required this.status,
    required this.retryCount,
    required this.nextRetryAt,
    this.lastError,
    required this.createdAt,
    required this.updatedAt,
  });

  final String opId;
  final int sequenceNo;
  final String contactLocalId;
  final SyncOpType operationType;
  final String payloadJson;
  final SyncOpStatus status;
  final int retryCount;
  final DateTime nextRetryAt;
  final String? lastError;
  final DateTime createdAt;
  final DateTime updatedAt;

  @override
  List<Object?> get props => [
    opId,
    sequenceNo,
    contactLocalId,
    operationType,
    payloadJson,
    status,
    retryCount,
    nextRetryAt,
    lastError,
    createdAt,
    updatedAt,
  ];
}

/// Outcome summary produced by a synchronization pass.
class SyncRunSummary extends Equatable {
  const SyncRunSummary({
    required this.attemptedCount,
    required this.succeededCount,
    required this.failedCount,
    required this.skippedBackoffCount,
    required this.abortedDueToNetwork,
  });

  final int attemptedCount;
  final int succeededCount;
  final int failedCount;
  final int skippedBackoffCount;
  final bool abortedDueToNetwork;

  @override
  List<Object?> get props => [
    attemptedCount,
    succeededCount,
    failedCount,
    skippedBackoffCount,
    abortedDueToNetwork,
  ];
}
