import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';

/// Watches a single active contact from SQLite by its authoritative local UUID.
class WatchContactByIdUseCase {
  const WatchContactByIdUseCase(this._repository);

  final ContactRepository _repository;

  Stream<Contact?> call(String localId) {
    if (localId.trim().isEmpty) {
      return Stream<Contact?>.value(null);
    }
    return _repository.watchContactById(localId);
  }
}
