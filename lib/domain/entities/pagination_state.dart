import 'package:equatable/equatable.dart';

/// Metadata describing a completed remote paginated fetch.
class PageFetchInfo extends Equatable {
  const PageFetchInfo({
    required this.fetchedCount,
    required this.totalRemote,
    required this.nextSkip,
    required this.hasMore,
  });

  final int fetchedCount;
  final int totalRemote;
  final int nextSkip;
  final bool hasMore;

  @override
  List<Object?> get props => [fetchedCount, totalRemote, nextSkip, hasMore];
}
