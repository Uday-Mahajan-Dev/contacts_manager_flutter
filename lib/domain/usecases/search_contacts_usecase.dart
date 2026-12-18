import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';

/// Executes debounced remote search and caches matching records locally.
class SearchContactsUseCase {
  const SearchContactsUseCase(this._repository, this._validator);

  final ContactRepository _repository;
  final ContactValidator _validator;

  Future<Result<void>> call(String rawQuery) async {
    final normalized = _validator.normalizeSearchQuery(rawQuery);
    if (normalized.isEmpty) {
      return const Success<void>(null);
    }
    return _repository.searchRemoteAndCache(normalized);
  }
}
