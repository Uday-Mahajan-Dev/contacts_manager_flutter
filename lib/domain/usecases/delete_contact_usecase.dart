import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';

/// Validates identity and performs an optimistic local delete + queue enqueue.
class DeleteContactUseCase {
  const DeleteContactUseCase(this._repository);

  final ContactRepository _repository;

  Future<Result<void>> call(String localId) async {
    if (localId.trim().isEmpty) {
      return const FailureResult<void>(
        ValidationFailure(userMessage: 'Invalid contact identifier.'),
      );
    }
    return _repository.deleteContact(localId);
  }
}
