import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:flutter/material.dart';

/// Semantic severity tone for [AppStatusBanner].
enum AppBannerTone { info, success, warning, failure }

/// Reusable status banner aligned with [AppStatusColors] and accessible
/// semantics.
class AppStatusBanner extends StatelessWidget {
  const AppStatusBanner({
    super.key,
    required this.tone,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final AppBannerTone tone;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visual = _visualFor(tone);
    final hasAction = actionLabel != null && onAction != null;

    return Semantics(
      container: true,
      liveRegion: tone == AppBannerTone.failure,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: visual.background,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(color: visual.foreground.withValues(alpha: 0.28)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(visual.icon, size: 18, color: visual.foreground),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: visual.foreground,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (hasAction) ...[
                const SizedBox(width: AppSpacing.xs),
                TextButton(
                  onPressed: onAction,
                  style: TextButton.styleFrom(
                    foregroundColor: visual.foreground,
                  ),
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  _BannerVisual _visualFor(AppBannerTone tone) {
    return switch (tone) {
      AppBannerTone.info => const _BannerVisual(
        icon: Icons.info_outline,
        foreground: AppStatusColors.inFlight,
        background: AppStatusColors.inFlightBackground,
      ),
      AppBannerTone.success => const _BannerVisual(
        icon: Icons.check_circle_outline,
        foreground: AppStatusColors.synced,
        background: AppStatusColors.syncedBackground,
      ),
      AppBannerTone.warning => const _BannerVisual(
        icon: Icons.warning_amber_rounded,
        foreground: AppStatusColors.pending,
        background: AppStatusColors.pendingBackground,
      ),
      AppBannerTone.failure => const _BannerVisual(
        icon: Icons.error_outline,
        foreground: AppStatusColors.failed,
        background: AppStatusColors.failedBackground,
      ),
    };
  }
}

class _BannerVisual {
  const _BannerVisual({
    required this.icon,
    required this.foreground,
    required this.background,
  });

  final IconData icon;
  final Color foreground;
  final Color background;
}
