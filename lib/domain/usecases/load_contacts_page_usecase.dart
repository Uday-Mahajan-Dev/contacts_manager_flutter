import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/repositories/contact_repository.dart';

/// Loads local paginated contacts or remote pages via [ContactRepository].
class LoadContactsPageUseCase {
  const LoadContactsPageUseCase(this._repository);

  final ContactRepository _repository;

  Future<Result<List<Contact>>> loadLocalPage({
    required int limit,
    required int offset,
    String query = '',
  }) {
    return _repository.getLocalContactsPage(
      limit: limit,
      offset: offset,
      query: query,
    );
  }

  Future<Result<PageFetchInfo>> loadNextPage({int limit = 20}) {
    return _repository.fetchNextPage(limit: limit);
  }

  Future<Result<PageFetchInfo>> refresh({int limit = 20}) {
    return _repository.refreshFirstPage(limit: limit);
  }
}
