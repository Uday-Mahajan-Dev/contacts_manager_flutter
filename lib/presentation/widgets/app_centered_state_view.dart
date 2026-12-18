import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:flutter/material.dart';

/// Reusable centered empty/offline/error state view that scrolls safely on
/// compact viewports and large text scales.
class AppCenteredStateView extends StatelessWidget {
  const AppCenteredStateView({
    super.key,
    required this.icon,
    this.iconColor,
    required this.title,
    required this.description,
    this.action,
  });

  final IconData icon;
  final Color? iconColor;
  final String title;
  final String description;
  final Widget? action;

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
              child: Semantics(
                container: true,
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
                        description,
                        style: theme.textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                      if (action != null) ...[
                        const SizedBox(height: AppSpacing.xl),
                        action!,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
