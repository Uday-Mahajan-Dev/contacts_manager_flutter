import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';

/// Validates and persists contact creation or edits via [ContactRepository].
class SaveContactUseCase {
  const SaveContactUseCase(this._repository, this._validator);

  final ContactRepository _repository;
  final ContactValidator _validator;

  Future<Result<Contact>> create(ContactDraft draft) async {
    final validation = _validator.validateDraft(draft);
    return validation.fold(
      onSuccess: _repository.createContact,
      onFailure: (failure) async => FailureResult<Contact>(failure),
    );
  }

  Future<Result<Contact>> update(String localId, ContactDraft draft) async {
    if (localId.trim().isEmpty) {
      return const FailureResult<Contact>(
        ValidationFailure(userMessage: 'Invalid contact identifier.'),
      );
    }
    final validation = _validator.validateDraft(draft);
    return validation.fold(
      onSuccess: (normalized) => _repository.updateContact(localId, normalized),
      onFailure: (failure) async => FailureResult<Contact>(failure),
    );
  }
}
