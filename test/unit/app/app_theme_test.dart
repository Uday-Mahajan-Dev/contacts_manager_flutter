import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppTheme', () {
    test(
      'configures Crisp Slate Utility colors and input focusedErrorBorder',
      () {
        final theme = AppTheme.light;

        expect(theme.useMaterial3, isTrue);
        expect(theme.colorScheme.primary, const Color(0xFF1D4ED8));
        expect(theme.scaffoldBackgroundColor, const Color(0xFFF8FAFC));

        final focusedError = theme.inputDecorationTheme.focusedErrorBorder;
        expect(focusedError, isA<OutlineInputBorder>());
        final outline = focusedError! as OutlineInputBorder;
        expect(outline.borderSide.color, AppStatusColors.failed);
        expect(outline.borderSide.width, 1.5);
        expect(
          outline.borderRadius,
          BorderRadius.circular(AppSpacing.radiusMd),
        );
      },
    );

    test('configures floating snackBarTheme, dialogTheme, and FAB theme', () {
      final theme = AppTheme.light;

      expect(theme.snackBarTheme.behavior, SnackBarBehavior.floating);
      expect(
        theme.snackBarTheme.shape,
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        ),
      );

      expect(theme.dialogTheme.backgroundColor, const Color(0xFFFFFFFF));
      expect(
        theme.dialogTheme.shape,
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        ),
      );

      expect(
        theme.floatingActionButtonTheme.backgroundColor,
        const Color(0xFF1D4ED8),
      );
      expect(
        theme.floatingActionButtonTheme.foregroundColor,
        const Color(0xFFFFFFFF),
      );
    });
  });
}
