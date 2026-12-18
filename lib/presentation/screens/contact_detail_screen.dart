import 'dart:async';

import 'package:contacts_manager/app/router.dart';
import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/presentation/controllers/contact_delete_controller.dart';
import 'package:contacts_manager/presentation/controllers/contact_detail_provider.dart';
import 'package:contacts_manager/presentation/controllers/contact_retry_controller.dart';
import 'package:contacts_manager/presentation/widgets/app_centered_state_view.dart';
import 'package:contacts_manager/presentation/widgets/app_status_banner.dart';
import 'package:contacts_manager/presentation/widgets/contact_avatar.dart';
import 'package:contacts_manager/presentation/widgets/responsive_content_frame.dart';
import 'package:contacts_manager/presentation/widgets/sync_status_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Contact profile screen observing local SQLite state by [contactLocalId].
class ContactDetailScreen extends ConsumerStatefulWidget {
  const ContactDetailScreen({required this.contactLocalId, super.key});

  final String contactLocalId;

  @override
  ConsumerState<ContactDetailScreen> createState() =>
      _ContactDetailScreenState();
}

class _ContactDetailScreenState extends ConsumerState<ContactDetailScreen> {
  void _navigateBack(BuildContext context) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      if (router.canPop()) {
        router.pop();
      } else {
        router.go(AppRoutes.home);
      }
      return;
    }
    Navigator.of(context).maybePop();
  }

  Future<void> _confirmAndDelete(Contact contact) async {
    final deleteNotifier = ref.read(
      contactDeleteControllerProvider(widget.contactLocalId).notifier,
    );
    if (ref
        .read(contactDeleteControllerProvider(widget.contactLocalId))
        .isDeleting) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Delete contact?'),
          content: SingleChildScrollView(
            child: Text(
              'Delete ${contact.fullName} from this device? This removes the contact from your list immediately.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppStatusColors.failed,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) {
      return;
    }

    final deleted = await deleteNotifier.deleteContact();
    if (!mounted || !deleted) {
      return;
    }

    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(content: Text('Contact deleted locally')),
    );
    _navigateBack(context);
  }

  @override
  Widget build(BuildContext context) {
    final asyncContact = ref.watch(
      contactDetailProvider(widget.contactLocalId),
    );
    final deleteState = ref.watch(
      contactDeleteControllerProvider(widget.contactLocalId),
    );
    final retryState = ref.watch(
      contactRetryControllerProvider(widget.contactLocalId),
    );
    final loadedContact = asyncContact.asData?.value;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Contact Details'),
        actions: [
          if (loadedContact != null) ...[
            IconButton(
              tooltip: 'Edit contact',
              onPressed: deleteState.isDeleting
                  ? null
                  : () => GoRouter.maybeOf(
                      context,
                    )?.push(AppRoutes.contactEditPath(loadedContact.localId)),
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: 'Delete contact',
              onPressed: deleteState.isDeleting
                  ? null
                  : () => unawaited(_confirmAndDelete(loadedContact)),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ],
      ),
      body: SafeArea(
        child: asyncContact.when(
          loading: () => const _DetailLoadingView(),
          error: (error, _) {
            final failure = error is AppFailure
                ? error
                : const StorageFailure();
            return AppCenteredStateView(
              icon: Icons.error_outline,
              iconColor: AppStatusColors.failed,
              title: "Couldn't load contact",
              description: failure.userMessage,
              action: OutlinedButton.icon(
                onPressed: () => _navigateBack(context),
                icon: const Icon(Icons.arrow_back),
                label: const Text('Back'),
              ),
            );
          },
          data: (contact) {
            if (contact == null) {
              return AppCenteredStateView(
                icon: Icons.person_off_outlined,
                title: 'Contact not found',
                description:
                    'This contact may have been deleted or is unavailable on this device.',
                action: FilledButton.icon(
                  onPressed: () => _navigateBack(context),
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('Back to contacts'),
                ),
              );
            }
            return _ContactProfileBody(
              contact: contact,
              deleteFailure: deleteState.deleteFailure,
              retryState: retryState,
              onRetrySync: () => unawaited(
                ref
                    .read(
                      contactRetryControllerProvider(
                        widget.contactLocalId,
                      ).notifier,
                    )
                    .retrySync(),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _DetailLoadingView extends StatelessWidget {
  const _DetailLoadingView();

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
              'Loading contact...',
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactProfileBody extends StatelessWidget {
  const _ContactProfileBody({
    required this.contact,
    this.deleteFailure,
    this.retryState = const ContactRetryState(),
    this.onRetrySync,
  });

  final Contact contact;
  final AppFailure? deleteFailure;
  final ContactRetryState retryState;
  final VoidCallback? onRetrySync;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final email = contact.email.trim();
    final phone = contact.phone.trim();
    final company = contact.companyName?.trim() ?? '';
    final jobTitle = contact.jobTitle?.trim() ?? '';
    final city = contact.city?.trim() ?? '';
    final country = contact.country?.trim() ?? '';

    final subtitleParts = [
      if (jobTitle.isNotEmpty) jobTitle,
      if (company.isNotEmpty) company,
    ];

    final contactRows = <_InfoRowData>[
      if (phone.isNotEmpty)
        _InfoRowData(icon: Icons.phone_outlined, label: 'Phone', value: phone),
      if (email.isNotEmpty)
        _InfoRowData(icon: Icons.email_outlined, label: 'Email', value: email),
    ];

    final workRows = <_InfoRowData>[
      if (company.isNotEmpty)
        _InfoRowData(
          icon: Icons.business_outlined,
          label: 'Company',
          value: company,
        ),
      if (jobTitle.isNotEmpty)
        _InfoRowData(
          icon: Icons.work_outline,
          label: 'Job title',
          value: jobTitle,
        ),
    ];

    final locationRows = <_InfoRowData>[
      if (city.isNotEmpty)
        _InfoRowData(
          icon: Icons.location_city_outlined,
          label: 'City',
          value: city,
        ),
      if (country.isNotEmpty)
        _InfoRowData(
          icon: Icons.public_outlined,
          label: 'Country',
          value: country,
        ),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: ResponsiveContentFrame(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (deleteFailure != null) ...[
              AppStatusBanner(
                tone: AppBannerTone.failure,
                message: deleteFailure!.userMessage,
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
            Card(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  children: [
                    ContactAvatar(contact: contact, size: 76),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      contact.fullName,
                      style: theme.textTheme.headlineSmall,
                      textAlign: TextAlign.center,
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        subtitleParts.join(' at '),
                        style: theme.textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                    ],
                    const SizedBox(height: AppSpacing.md),
                    SyncStatusBadge(status: contact.syncStatus),
                    if (contact.syncStatus == SyncStatus.failed) ...[
                      const SizedBox(height: AppSpacing.md),
                      OutlinedButton.icon(
                        onPressed: retryState.isRetrying ? null : onRetrySync,
                        icon: retryState.isRetrying
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.sync),
                        label: Text(
                          retryState.isRetrying ? 'Retrying...' : 'Retry sync',
                        ),
                      ),
                      if (retryState.retryFailure != null ||
                          (contact.lastSyncError?.trim().isNotEmpty ??
                              false)) ...[
                        const SizedBox(height: AppSpacing.md),
                        AppStatusBanner(
                          tone: AppBannerTone.failure,
                          message:
                              retryState.retryFailure?.userMessage ??
                              contact.lastSyncError!.trim(),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            if (contactRows.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              _DetailSectionCard(
                title: 'Contact information',
                rows: contactRows,
              ),
            ],
            if (workRows.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              _DetailSectionCard(title: 'Work', rows: workRows),
            ],
            if (locationRows.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              _DetailSectionCard(title: 'Location', rows: locationRows),
            ],
            if (contactRows.isEmpty &&
                workRows.isEmpty &&
                locationRows.isEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              _EmptyDetailsCard(
                onAddDetails: () => GoRouter.maybeOf(
                  context,
                )?.push(AppRoutes.contactEditPath(contact.localId)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EmptyDetailsCard extends StatelessWidget {
  const _EmptyDetailsCard({required this.onAddDetails});

  final VoidCallback onAddDetails;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'No additional details added',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'This contact currently has only basic information.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              onPressed: onAddDetails,
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Add details'),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRowData {
  const _InfoRowData({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;
}

class _DetailSectionCard extends StatelessWidget {
  const _DetailSectionCard({required this.title, required this.rows});

  final String title;
  final List<_InfoRowData> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) ...[const Divider(height: AppSpacing.lg)],
              _DetailInfoRow(row: rows[i]),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailInfoRow extends StatelessWidget {
  const _DetailInfoRow({required this.row});

  final _InfoRowData row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: '${row.label}: ${row.value}',
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              row.icon,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(row.label, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 2),
                Text(row.value, style: theme.textTheme.bodyLarge),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
