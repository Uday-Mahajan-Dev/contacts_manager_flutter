import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:flutter/widgets.dart';

/// Centers [child] and constrains its maximum width on wider viewports while
/// expanding to full available width on compact mobile screens.
class ResponsiveContentFrame extends StatelessWidget {
  const ResponsiveContentFrame({
    super.key,
    required this.child,
    this.padding,
    this.maxWidth = AppSpacing.maxContentWidth,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final content = padding != null
        ? Padding(padding: padding!, child: child)
        : child;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SizedBox(width: double.infinity, child: content),
      ),
    );
  }
}
