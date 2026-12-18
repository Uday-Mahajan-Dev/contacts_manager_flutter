import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';

/// Watches contacts from the local database with normalized search filtering.
class WatchContactsUseCase {
  const WatchContactsUseCase(this._repository, this._validator);

  final ContactRepository _repository;
  final ContactValidator _validator;

  Stream<List<Contact>> call({String query = ''}) {
    final normalized = _validator.normalizeSearchQuery(query);
    return _repository.watchContacts(query: normalized);
  }
}
