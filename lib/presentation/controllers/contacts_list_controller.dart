import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/entities/pagination_state.dart';
import 'package:contacts_manager/domain/usecases/load_contacts_page_usecase.dart';
import 'package:contacts_manager/domain/usecases/search_contacts_usecase.dart';
import 'package:contacts_manager/domain/usecases/watch_contacts_usecase.dart';
import 'package:contacts_manager/domain/validation/contact_validator.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Immutable UI state for the offline-first paginated & searchable contacts list.
class ContactsListState extends Equatable {
  const ContactsListState({
    this.contacts = const [],
    this.hasLocalSnapshot = false,
    this.isInitialLoading = true,
    this.isRefreshing = false,
    this.isLoadingMore = false,
    this.hasMore = true,
    this.hasAttemptedRemoteLoad = false,
    this.searchQuery = '',
    this.isSearchingRemote = false,
    this.searchFailure,
    this.initialLoadFailure,
    this.paginationFailure,
    this.refreshFailure,
    this.localStreamFailure,
  });

  final List<Contact> contacts;
  final bool hasLocalSnapshot;
  final bool isInitialLoading;
  final bool isRefreshing;
  final bool isLoadingMore;
  final bool hasMore;
  final bool hasAttemptedRemoteLoad;
  final String searchQuery;
  final bool isSearchingRemote;
  final AppFailure? searchFailure;
  final AppFailure? initialLoadFailure;
  final AppFailure? paginationFailure;
  final AppFailure? refreshFailure;
  final AppFailure? localStreamFailure;

  bool get isSearchActive => searchQuery.isNotEmpty;

  ContactsListState copyWith({
    List<Contact>? contacts,
    bool? hasLocalSnapshot,
    bool? isInitialLoading,
    bool? isRefreshing,
    bool? isLoadingMore,
    bool? hasMore,
    bool? hasAttemptedRemoteLoad,
    String? searchQuery,
    bool? isSearchingRemote,
    AppFailure? searchFailure,
    bool clearSearchFailure = false,
    AppFailure? initialLoadFailure,
    bool clearInitialLoadFailure = false,
    AppFailure? paginationFailure,
    bool clearPaginationFailure = false,
    AppFailure? refreshFailure,
    bool clearRefreshFailure = false,
    AppFailure? localStreamFailure,
    bool clearLocalStreamFailure = false,
  }) {
    return ContactsListState(
      contacts: contacts ?? this.contacts,
      hasLocalSnapshot: hasLocalSnapshot ?? this.hasLocalSnapshot,
      isInitialLoading: isInitialLoading ?? this.isInitialLoading,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMore: hasMore ?? this.hasMore,
      hasAttemptedRemoteLoad:
          hasAttemptedRemoteLoad ?? this.hasAttemptedRemoteLoad,
      searchQuery: searchQuery ?? this.searchQuery,
      isSearchingRemote: isSearchingRemote ?? this.isSearchingRemote,
      searchFailure: clearSearchFailure
          ? null
          : (searchFailure ?? this.searchFailure),
      initialLoadFailure: clearInitialLoadFailure
          ? null
          : (initialLoadFailure ?? this.initialLoadFailure),
      paginationFailure: clearPaginationFailure
          ? null
          : (paginationFailure ?? this.paginationFailure),
      refreshFailure: clearRefreshFailure
          ? null
          : (refreshFailure ?? this.refreshFailure),
      localStreamFailure: clearLocalStreamFailure
          ? null
          : (localStreamFailure ?? this.localStreamFailure),
    );
  }

  @override
  List<Object?> get props => [
    contacts,
    hasLocalSnapshot,
    isInitialLoading,
    isRefreshing,
    isLoadingMore,
    hasMore,
    hasAttemptedRemoteLoad,
    searchQuery,
    isSearchingRemote,
    searchFailure,
    initialLoadFailure,
    paginationFailure,
    refreshFailure,
    localStreamFailure,
  ];
}

/// Manages reactive SQLite contact observation, first-page hydration,
/// infinite-scroll pagination, pull-to-refresh, and offline-first search.
class ContactsListController extends Notifier<ContactsListState> {
  late final WatchContactsUseCase _watchContactsUseCase;
  late final LoadContactsPageUseCase _loadContactsPageUseCase;
  late final SearchContactsUseCase _searchContactsUseCase;
  late final ContactValidator _validator;

  StreamSubscription<List<Contact>>? _contactsSubscription;
  Timer? _searchDebounceTimer;
  String _activeWatchQuery = '';
  int _searchRequestGeneration = 0;
  int _pageEpoch = 0;
  bool _initialized = false;
  bool _disposed = false;

  @override
  ContactsListState build() {
    if (!_initialized) {
      _initialized = true;
      _watchContactsUseCase = ref.read(watchContactsUseCaseProvider);
      _loadContactsPageUseCase = ref.read(loadContactsPageUseCaseProvider);
      _searchContactsUseCase = ref.read(searchContactsUseCaseProvider);
      _validator = ref.read(contactValidatorProvider);

      _subscribeToContactsStream('');

      ref.onDispose(() {
        _disposed = true;
        _searchDebounceTimer?.cancel();
        _searchDebounceTimer = null;
        _searchRequestGeneration++;
        unawaited(_contactsSubscription?.cancel());
        _contactsSubscription = null;
      });

      Future.microtask(_loadInitialPage);
    }

    return const ContactsListState();
  }

  void _subscribeToContactsStream(String normalizedQuery) {
    unawaited(_contactsSubscription?.cancel());
    _contactsSubscription = _watchContactsUseCase(query: normalizedQuery)
        .listen(
          (contacts) {
            if (_disposed) {
              return;
            }
            state = state.copyWith(
              contacts: contacts,
              hasLocalSnapshot: true,
              clearLocalStreamFailure: true,
              clearInitialLoadFailure: contacts.isNotEmpty,
            );
          },
          onError: (Object error, StackTrace stackTrace) {
            if (_disposed) {
              return;
            }
            state = state.copyWith(
              hasLocalSnapshot: true,
              isInitialLoading: false,
              localStreamFailure: error is AppFailure
                  ? error
                  : const StorageFailure(),
            );
          },
        );
  }

  Future<void> _loadInitialPage() async {
    if (_disposed) {
      return;
    }

    final result = await _loadContactsPageUseCase.refresh(
      limit: AppConstants.defaultPageSize,
    );
    if (_disposed) {
      return;
    }

    switch (result) {
      case Success<PageFetchInfo>(:final value):
        state = state.copyWith(
          isInitialLoading: false,
          hasMore: value.hasMore,
          hasAttemptedRemoteLoad: true,
          clearInitialLoadFailure: true,
        );
      case FailureResult<PageFetchInfo>(:final failure):
        if (state.contacts.isEmpty) {
          state = state.copyWith(
            isInitialLoading: false,
            hasAttemptedRemoteLoad: true,
            initialLoadFailure: failure,
          );
        } else {
          // Preserve cached local/remote contacts when initial refresh fails offline.
          state = state.copyWith(
            isInitialLoading: false,
            hasAttemptedRemoteLoad: true,
            refreshFailure: failure,
          );
        }
    }
  }

  /// Updates search state immediately against SQLite and schedules debounced
  /// remote search reconciliation when network transport is available.
  void onSearchChanged(String rawQuery) {
    if (_disposed) {
      return;
    }

    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = null;

    final normalized = _validator.normalizeSearchQuery(rawQuery);
    final requestToken = ++_searchRequestGeneration;

    state = state.copyWith(
      searchQuery: normalized,
      isSearchingRemote: false,
      clearSearchFailure: true,
    );

    if (normalized != _activeWatchQuery) {
      _activeWatchQuery = normalized;
      _subscribeToContactsStream(normalized);
    }

    if (normalized.isEmpty) {
      return;
    }

    _searchDebounceTimer = Timer(
      AppConstants.searchDebounceDuration,
      () => unawaited(_executeRemoteSearch(normalized, requestToken)),
    );
  }

  /// Clears active search filtering and invalidates any pending remote search.
  void clearSearch() => onSearchChanged('');

  /// Retries the current active search against the remote API.
  Future<void> retrySearch() async {
    if (_disposed || !state.isSearchActive || state.isSearchingRemote) {
      return;
    }
    final query = state.searchQuery;
    final requestToken = ++_searchRequestGeneration;
    await _executeRemoteSearch(query, requestToken, forceRemoteAttempt: true);
  }

  Future<void> _executeRemoteSearch(
    String query,
    int requestToken, {
    bool forceRemoteAttempt = false,
  }) async {
    if (_disposed ||
        requestToken != _searchRequestGeneration ||
        state.searchQuery != query) {
      return;
    }

    if (!forceRemoteAttempt) {
      final cachedTransport = ref
          .read(connectivityStatusProvider)
          .maybeWhen(data: (value) => value, orElse: () => null);
      final hasTransport =
          cachedTransport ??
          await ref.read(connectivityServiceProvider).hasNetworkTransport();

      if (_disposed ||
          requestToken != _searchRequestGeneration ||
          state.searchQuery != query ||
          !hasTransport) {
        return;
      }
    }

    state = state.copyWith(isSearchingRemote: true, clearSearchFailure: true);

    final result = await _searchContactsUseCase(query);
    if (_disposed ||
        requestToken != _searchRequestGeneration ||
        state.searchQuery != query) {
      return;
    }

    switch (result) {
      case Success<void>():
        state = state.copyWith(
          isSearchingRemote: false,
          clearSearchFailure: true,
        );
      case FailureResult<void>(:final failure):
        if (failure is CancelledFailure) {
          state = state.copyWith(isSearchingRemote: false);
        } else {
          // Local SQLite results stay visible when remote search fails.
          state = state.copyWith(
            isSearchingRemote: false,
            searchFailure: failure,
          );
        }
    }
  }

  /// Retries initial hydration when the cache is empty.
  Future<void> retryInitialLoad() async {
    if (_disposed || state.isInitialLoading || state.isRefreshing) {
      return;
    }
    state = state.copyWith(
      isInitialLoading: true,
      clearInitialLoadFailure: true,
      clearRefreshFailure: true,
    );
    await _loadInitialPage();
  }

  /// Pull-to-refresh handler reconciling page 1 into SQLite while preserving
  /// local-created contacts, local overrides, and deletion tombstones.
  Future<void> refresh() async {
    if (_disposed || state.isRefreshing) {
      return;
    }
    _pageEpoch++;
    state = state.copyWith(
      isRefreshing: true,
      isLoadingMore: false,
      clearInitialLoadFailure: true,
      clearPaginationFailure: true,
      clearRefreshFailure: true,
    );

    final result = await _loadContactsPageUseCase.refresh(
      limit: AppConstants.defaultPageSize,
    );
    if (_disposed) {
      return;
    }

    switch (result) {
      case Success<PageFetchInfo>(:final value):
        state = state.copyWith(
          isRefreshing: false,
          isInitialLoading: false,
          hasMore: value.hasMore,
          hasAttemptedRemoteLoad: true,
        );
      case FailureResult<PageFetchInfo>(:final failure):
        if (state.contacts.isEmpty) {
          state = state.copyWith(
            isRefreshing: false,
            isInitialLoading: false,
            hasAttemptedRemoteLoad: true,
            initialLoadFailure: failure,
          );
        } else {
          state = state.copyWith(
            isRefreshing: false,
            isInitialLoading: false,
            hasAttemptedRemoteLoad: true,
            refreshFailure: failure,
          );
        }
    }
  }

  /// Requests the next remote page when near the end of the unfiltered list.
  Future<void> loadNextPage() async {
    if (_disposed ||
        state.isSearchActive ||
        state.isLoadingMore ||
        state.isRefreshing ||
        state.isInitialLoading ||
        !state.hasMore ||
        state.paginationFailure != null) {
      return;
    }
    await _performNextPageFetch();
  }

  /// Retries a previously failed pagination request on explicit user action.
  Future<void> retryNextPage() async {
    if (_disposed ||
        state.isSearchActive ||
        state.isLoadingMore ||
        state.isRefreshing ||
        state.isInitialLoading ||
        !state.hasMore) {
      return;
    }
    await _performNextPageFetch();
  }

  Future<void> _performNextPageFetch() async {
    final epoch = _pageEpoch;
    state = state.copyWith(isLoadingMore: true, clearPaginationFailure: true);

    final result = await _loadContactsPageUseCase.loadNextPage(
      limit: AppConstants.defaultPageSize,
    );
    if (_disposed) {
      return;
    }
    if (epoch != _pageEpoch) {
      if (state.isLoadingMore) {
        state = state.copyWith(isLoadingMore: false);
      }
      return;
    }

    switch (result) {
      case Success<PageFetchInfo>(:final value):
        state = state.copyWith(
          isLoadingMore: false,
          hasMore: value.hasMore,
          clearPaginationFailure: true,
        );
      case FailureResult<PageFetchInfo>(:final failure):
        if (failure is CancelledFailure) {
          state = state.copyWith(isLoadingMore: false);
        } else {
          state = state.copyWith(
            isLoadingMore: false,
            paginationFailure: failure,
          );
        }
    }
  }

  /// Clears transient refresh notice state after presentation handling.
  void clearRefreshFailure() {
    if (_disposed || state.refreshFailure == null) {
      return;
    }
    state = state.copyWith(clearRefreshFailure: true);
  }
}

/// Provides the [ContactsListController] and its [ContactsListState].
final contactsListControllerProvider =
    NotifierProvider<ContactsListController, ContactsListState>(
      ContactsListController.new,
    );
