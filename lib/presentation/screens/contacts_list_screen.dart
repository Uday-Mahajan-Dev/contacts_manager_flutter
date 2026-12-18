import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/app/router.dart';
import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/presentation/controllers/contacts_list_controller.dart';
import 'package:contacts_manager/presentation/widgets/contact_list_tile.dart';
import 'package:contacts_manager/presentation/widgets/contacts_state_views.dart';
import 'package:contacts_manager/presentation/widgets/responsive_content_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Offline-first, reactive, paginated, and searchable Contacts List screen.
class ContactsListScreen extends ConsumerStatefulWidget {
  const ContactsListScreen({super.key});

  @override
  ConsumerState<ContactsListScreen> createState() => _ContactsListScreenState();
}

class _ContactsListScreenState extends ConsumerState<ContactsListScreen> {
  static const double _paginationTriggerThresholdPx = 200;

  late final ScrollController _scrollController;
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_onScroll);
    _searchController = TextEditingController();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final currentState = ref.read(contactsListControllerProvider);
    if (currentState.isSearchActive) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >=
        position.maxScrollExtent - _paginationTriggerThresholdPx) {
      unawaited(
        ref.read(contactsListControllerProvider.notifier).loadNextPage(),
      );
    }
  }

  void _handleClearSearch() {
    _searchController.clear();
    ref.read(contactsListControllerProvider.notifier).clearSearch();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AppFailure?>(
      contactsListControllerProvider.select((state) => state.refreshFailure),
      (previous, next) {
        if (next == null || next == previous || !mounted) {
          return;
        }
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) {
          return;
        }
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(next.userMessage),
            action: SnackBarAction(
              label: 'Retry',
              onPressed: () {
                unawaited(
                  ref.read(contactsListControllerProvider.notifier).refresh(),
                );
              },
            ),
          ),
        );
        ref.read(contactsListControllerProvider.notifier).clearRefreshFailure();
      },
    );

    final state = ref.watch(contactsListControllerProvider);
    final hasTransport = ref
        .watch(connectivityStatusProvider)
        .maybeWhen(data: (value) => value, orElse: () => true);

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppConstants.appTitle),
        actions: [
          if (!hasTransport)
            const Padding(
              padding: EdgeInsetsDirectional.only(end: AppSpacing.md),
              child: _OfflineAppBarBadge(),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add contact',
        onPressed: () => GoRouter.maybeOf(context)?.push(AppRoutes.contactNew),
        child: const Icon(Icons.add),
      ),
      body: SafeArea(
        child: Column(
          children: [
            ResponsiveContentFrame(
              child: _SearchBarHeader(
                controller: _searchController,
                isSearchingRemote: state.isSearchingRemote,
                searchFailure: state.isSearchActive
                    ? state.searchFailure
                    : null,
                onChanged: (value) => ref
                    .read(contactsListControllerProvider.notifier)
                    .onSearchChanged(value),
                onClear: _handleClearSearch,
                onRetrySearch: () => unawaited(
                  ref
                      .read(contactsListControllerProvider.notifier)
                      .retrySearch(),
                ),
              ),
            ),
            Expanded(
              child: ResponsiveContentFrame(
                child: _buildBody(context, state, hasTransport: hasTransport),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ContactsListState state, {
    required bool hasTransport,
  }) {
    final controller = ref.read(contactsListControllerProvider.notifier);

    if (state.contacts.isNotEmpty) {
      final showPaginationFooter = !state.isSearchActive;
      final itemCount = state.contacts.length + (showPaginationFooter ? 1 : 0);

      return RefreshIndicator(
        onRefresh: controller.refresh,
        child: ListView.separated(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.xl + 64,
          ),
          itemCount: itemCount,
          separatorBuilder: (context, index) =>
              const SizedBox(height: AppSpacing.sm),
          itemBuilder: (context, index) {
            if (showPaginationFooter && index == state.contacts.length) {
              return ContactsPaginationFooter(
                isLoadingMore: state.isLoadingMore,
                hasMore: state.hasMore,
                failure: state.paginationFailure,
                onRetry: controller.retryNextPage,
              );
            }
            final contact = state.contacts[index];
            return ContactListTile(
              contact: contact,
              onTap: () => GoRouter.maybeOf(
                context,
              )?.push(AppRoutes.contactDetailPath(contact.localId)),
            );
          },
        ),
      );
    }

    if (state.isSearchActive) {
      return ContactsSearchEmptyView(
        query: state.searchQuery,
        onClear: _handleClearSearch,
      );
    }

    if (!state.hasLocalSnapshot || state.isInitialLoading) {
      return const ContactsLoadingView();
    }

    final failure = state.initialLoadFailure ?? state.localStreamFailure;
    if (failure != null) {
      final isOffline =
          !hasTransport ||
          failure is NetworkFailure ||
          failure is TimeoutFailure;
      if (isOffline) {
        return ContactsOfflineEmptyView(onRetry: controller.retryInitialLoad);
      }
      return ContactsErrorView(
        failure: failure,
        onRetry: controller.retryInitialLoad,
      );
    }

    if (!hasTransport && !state.hasAttemptedRemoteLoad) {
      return ContactsOfflineEmptyView(onRetry: controller.retryInitialLoad);
    }

    return RefreshIndicator(
      onRefresh: controller.refresh,
      child: ContactsEmptyView(onRefresh: controller.refresh),
    );
  }
}

class _SearchBarHeader extends StatelessWidget {
  const _SearchBarHeader({
    required this.controller,
    required this.isSearchingRemote,
    required this.searchFailure,
    required this.onChanged,
    required this.onClear,
    required this.onRetrySearch,
  });

  final TextEditingController controller;
  final bool isSearchingRemote;
  final AppFailure? searchFailure;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final VoidCallback onRetrySearch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) {
              return TextField(
                controller: controller,
                onChanged: onChanged,
                textInputAction: TextInputAction.search,
                keyboardType: TextInputType.text,
                decoration: InputDecoration(
                  hintText: 'Search by name or email',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: value.text.isNotEmpty
                      ? IconButton(
                          tooltip: 'Clear search',
                          onPressed: onClear,
                          icon: const Icon(Icons.clear),
                        )
                      : null,
                ),
              );
            },
          ),
          if (isSearchingRemote)
            const Padding(
              padding: EdgeInsets.only(top: AppSpacing.xs),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (searchFailure != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 16,
                      color: AppStatusColors.pending,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        searchFailure!.userMessage,
                        style: theme.textTheme.bodyMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      onPressed: onRetrySearch,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _OfflineAppBarBadge extends StatelessWidget {
  const _OfflineAppBarBadge();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: 'Offline mode: showing cached contacts',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppStatusColors.localOnlyBackground,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: AppStatusColors.localOnly.withValues(alpha: 0.24),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 14,
                color: AppStatusColors.localOnly,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'Offline',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: AppStatusColors.localOnly,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
