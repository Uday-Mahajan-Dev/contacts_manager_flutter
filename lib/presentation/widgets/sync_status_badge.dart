import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:flutter/material.dart';

/// Displays a color-independent, accessible badge representing a contact's
/// persisted [SyncStatus].
class SyncStatusBadge extends StatelessWidget {
  const SyncStatusBadge({
    super.key,
    required this.status,
    this.compact = false,
  });

  final SyncStatus status;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final visual = _visualFor(status);

    final horizontalPadding = compact ? AppSpacing.sm : AppSpacing.md;
    final verticalPadding = compact ? 3.0 : 5.0;
    final iconSize = compact ? 13.0 : 15.0;
    final textStyle =
        (compact ? theme.textTheme.labelSmall : theme.textTheme.labelMedium)
            ?.copyWith(
              color: visual.foreground,
              fontWeight: FontWeight.w600,
              height: 1.15,
            );

    return Semantics(
      label: 'Sync status: ${visual.label}',
      excludeSemantics: true,
      child: AnimatedSwitcher(
        duration: disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 180),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        child: DecoratedBox(
          key: ValueKey<SyncStatus>(status),
          decoration: BoxDecoration(
            color: visual.background,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: visual.foreground.withValues(alpha: 0.24),
            ),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: verticalPadding,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(visual.icon, size: iconSize, color: visual.foreground),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    visual.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  _StatusVisual _visualFor(SyncStatus status) {
    return switch (status) {
      SyncStatus.synced => const _StatusVisual(
        label: 'Synced',
        icon: Icons.cloud_done_outlined,
        foreground: AppStatusColors.synced,
        background: AppStatusColors.syncedBackground,
      ),
      SyncStatus.localOnly => const _StatusVisual(
        label: 'Local only',
        icon: Icons.smartphone_outlined,
        foreground: AppStatusColors.localOnly,
        background: AppStatusColors.localOnlyBackground,
      ),
      SyncStatus.pending => const _StatusVisual(
        label: 'Pending',
        icon: Icons.schedule_outlined,
        foreground: AppStatusColors.pending,
        background: AppStatusColors.pendingBackground,
      ),
      SyncStatus.inFlight => const _StatusVisual(
        label: 'Syncing',
        icon: Icons.sync,
        foreground: AppStatusColors.inFlight,
        background: AppStatusColors.inFlightBackground,
      ),
      SyncStatus.failed => const _StatusVisual(
        label: 'Failed',
        icon: Icons.error_outline,
        foreground: AppStatusColors.failed,
        background: AppStatusColors.failedBackground,
      ),
    };
  }
}

class _StatusVisual {
  const _StatusVisual({
    required this.label,
    required this.icon,
    required this.foreground,
    required this.background,
  });

  final String label;
  final IconData icon;
  final Color foreground;
  final Color background;
}
