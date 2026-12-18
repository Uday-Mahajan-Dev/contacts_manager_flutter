import 'package:contacts_manager/domain/entities/sync_operation.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';

/// Triggers queue synchronization or single-contact retry via [SyncRepository].
class SyncPendingOperationsUseCase {
  const SyncPendingOperationsUseCase(this._repository);

  final SyncRepository _repository;

  Future<SyncRunSummary> syncAll({bool ignoreBackoff = false}) {
    return _repository.syncPendingOperations(ignoreBackoff: ignoreBackoff);
  }

  Future<void> retryContact(String contactLocalId) {
    return _repository.retryContactSync(contactLocalId);
  }
}
