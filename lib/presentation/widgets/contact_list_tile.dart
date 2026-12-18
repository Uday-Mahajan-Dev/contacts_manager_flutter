import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/presentation/widgets/contact_avatar.dart';
import 'package:contacts_manager/presentation/widgets/sync_status_badge.dart';
import 'package:flutter/material.dart';

/// Displays a single contact summary row backed by local SQLite data.
class ContactListTile extends StatelessWidget {
  const ContactListTile({required this.contact, this.onTap, super.key});

  final Contact contact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final email = contact.email.trim().isNotEmpty
        ? contact.email.trim()
        : 'No email';
    final phone = contact.phone.trim().isNotEmpty
        ? contact.phone.trim()
        : 'No phone';

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppSpacing.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ContactAvatar(contact: contact),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        contact.fullName,
                        style: theme.textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      _ContactMetaLine(icon: Icons.email_outlined, text: email),
                      const SizedBox(height: 2),
                      _ContactMetaLine(icon: Icons.phone_outlined, text: phone),
                      const SizedBox(height: AppSpacing.xs),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SyncStatusBadge(
                          status: contact.syncStatus,
                          compact: true,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Icon(
                    Icons.chevron_right,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ContactMetaLine extends StatelessWidget {
  const _ContactMetaLine({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 15, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: AppSpacing.xs + 2),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}
