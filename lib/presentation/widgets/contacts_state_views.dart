import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:flutter/material.dart';

/// Initial loading indicator shown while first contacts page or cache loads.
class ContactsLoadingView extends StatelessWidget {
  const ContactsLoadingView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Loading contacts...',
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// Offline first-run empty-cache state with explicit retry button.
class ContactsOfflineEmptyView extends StatelessWidget {
  const ContactsOfflineEmptyView({required this.onRetry, super.key});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return _CenteredStateScaffold(
      icon: Icons.cloud_off_outlined,
      title: "You're offline",
      message:
          'No contacts are saved on this device yet. Connect to the internet and tap Retry.',
      action: FilledButton.icon(
        onPressed: onRetry,
        icon: const Icon(Icons.refresh),
        label: const Text('Retry'),
      ),
    );
  }
}

/// User-safe error state with retry action when initial load fails.
class ContactsErrorView extends StatelessWidget {
  const ContactsErrorView({
    required this.failure,
    required this.onRetry,
    super.key,
  });

  final AppFailure failure;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return _CenteredStateScaffold(
      icon: Icons.error_outline,
      iconColor: AppStatusColors.failed,
      title: "Couldn't load contacts",
      message: failure.userMessage,
      action: FilledButton.icon(
        onPressed: onRetry,
        icon: const Icon(Icons.refresh),
        label: const Text('Retry'),
      ),
    );
  }
}

/// Empty state after a successful load returning zero active contacts.
class ContactsEmptyView extends StatelessWidget {
  const ContactsEmptyView({required this.onRefresh, super.key});

  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return _CenteredStateScaffold(
      icon: Icons.contacts_outlined,
      title: 'No contacts yet',
      message: 'Pull down or tap Refresh to load contacts.',
      action: OutlinedButton.icon(
        onPressed: onRefresh,
        icon: const Icon(Icons.refresh),
        label: const Text('Refresh'),
      ),
    );
  }
}

/// Empty search state when no cached or remote matches exist for [query].
class ContactsSearchEmptyView extends StatelessWidget {
  const ContactsSearchEmptyView({
    required this.query,
    required this.onClear,
    super.key,
  });

  final String query;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return _CenteredStateScaffold(
      icon: Icons.search_off_outlined,
      title: 'No matching contacts',
      message: 'No contacts match "$query".',
      action: OutlinedButton.icon(
        onPressed: onClear,
        icon: const Icon(Icons.clear),
        label: const Text('Clear search'),
      ),
    );
  }
}

/// Bottom list footer communicating next-page loading, retryable errors, or end.
class ContactsPaginationFooter extends StatelessWidget {
  const ContactsPaginationFooter({
    required this.isLoadingMore,
    required this.hasMore,
    required this.failure,
    required this.onRetry,
    super.key,
  });

  final bool isLoadingMore;
  final bool hasMore;
  final AppFailure? failure;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (isLoadingMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: AppSpacing.md),
            Flexible(
              child: Text(
                'Loading more contacts...',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      );
    }

    if (failure != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              size: 18,
              color: AppStatusColors.failed,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                failure!.userMessage,
                style: theme.textTheme.bodyMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      );
    }

    if (!hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: Text('All contacts loaded', style: theme.textTheme.bodyMedium),
        ),
      );
    }

    return const SizedBox(height: AppSpacing.lg);
  }
}

class _CenteredStateScaffold extends StatelessWidget {
  const _CenteredStateScaffold({
    required this.icon,
    this.iconColor,
    required this.title,
    required this.message,
    required this.action,
  });

  final IconData icon;
  final Color? iconColor;
  final String title;
  final String message;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 48,
                      color: iconColor ?? theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      title,
                      style: theme.textTheme.headlineSmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      message,
                      style: theme.textTheme.bodyMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.xl),
                    action,
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
