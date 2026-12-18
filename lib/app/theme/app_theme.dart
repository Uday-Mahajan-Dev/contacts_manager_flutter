import 'package:flutter/material.dart';

/// Shared spacing and sizing tokens for the Crisp Slate Utility design language.
abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;

  static const double minTouchTarget = 44;
  static const double maxContentWidth = 680;
  static const double radiusSm = 8;
  static const double radiusMd = 12;
  static const double radiusLg = 16;
}

/// High-contrast semantic status colors aligned with the Crisp Slate palette.
abstract final class AppStatusColors {
  static const Color synced = Color(0xFF0F766E);
  static const Color syncedBackground = Color(0xFFCCFBF1);

  static const Color localOnly = Color(0xFF334155);
  static const Color localOnlyBackground = Color(0xFFE2E8F0);

  static const Color pending = Color(0xFFB45309);
  static const Color pendingBackground = Color(0xFFFEF3C7);

  static const Color inFlight = Color(0xFF1D4ED8);
  static const Color inFlightBackground = Color(0xFFDBEAFE);

  static const Color failed = Color(0xFFB91C1C);
  static const Color failedBackground = Color(0xFFFEE2E2);
}

/// Centralized Material 3 theme configuration using the Crisp Slate Utility
/// foundation anchored on the cobalt primary seed.
abstract final class AppTheme {
  static const Color _seedColor = Color(0xFF1D4ED8);
  static const Color _scaffoldBackground = Color(0xFFF8FAFC);
  static const Color _surfaceLowest = Color(0xFFFFFFFF);
  static const Color _surfaceLow = Color(0xFFF1F5F9);
  static const Color _inkPrimary = Color(0xFF0F172A);
  static const Color _inkSecondary = Color(0xFF475569);
  static const Color _outlineSubtle = Color(0xFFE2E8F0);
  static const Color _outlineStrong = Color(0xFF94A3B8);

  static ThemeData get light {
    final baseScheme = ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: Brightness.light,
    );
    final colorScheme = baseScheme.copyWith(
      primary: _seedColor,
      surface: _scaffoldBackground,
      surfaceContainerLowest: _surfaceLowest,
      surfaceContainerLow: _surfaceLow,
      onSurface: _inkPrimary,
      onSurfaceVariant: _inkSecondary,
      outline: _outlineStrong,
      outlineVariant: _outlineSubtle,
    );

    const minButtonSize = Size(
      AppSpacing.minTouchTarget,
      AppSpacing.minTouchTarget,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: _scaffoldBackground,
      appBarTheme: const AppBarTheme(
        centerTitle: false,
        backgroundColor: _surfaceLowest,
        foregroundColor: _inkPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0.5,
      ),
      cardTheme: CardThemeData(
        color: _surfaceLowest,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          side: const BorderSide(color: _outlineSubtle),
        ),
        margin: EdgeInsets.zero,
      ),
      dividerTheme: const DividerThemeData(
        color: _outlineSubtle,
        thickness: 1,
        space: 1,
      ),
      listTileTheme: const ListTileThemeData(
        minVerticalPadding: AppSpacing.md,
        contentPadding: EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.xs,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: _surfaceLowest,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: const BorderSide(color: _outlineStrong),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: const BorderSide(color: _outlineSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: const BorderSide(color: _seedColor, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: const BorderSide(color: AppStatusColors.failed),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: const BorderSide(
            color: AppStatusColors.failed,
            width: 1.5,
          ),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          borderSide: const BorderSide(color: _outlineSubtle),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: _inkPrimary,
        contentTextStyle: const TextStyle(color: _surfaceLowest),
        actionTextColor: const Color(0xFF93C5FD),
        insetPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.sm,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: _surfaceLowest,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        ),
        titleTextStyle: const TextStyle(
          color: _inkPrimary,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: const TextStyle(
          color: _inkSecondary,
          fontSize: 14,
          height: 1.4,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: _seedColor,
        foregroundColor: _surfaceLowest,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: minButtonSize,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: minButtonSize,
          side: const BorderSide(color: _outlineSubtle),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(minimumSize: minButtonSize),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: minButtonSize),
      ),
      textTheme: const TextTheme(
        headlineSmall: TextStyle(
          color: _inkPrimary,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
        ),
        titleMedium: TextStyle(color: _inkPrimary, fontWeight: FontWeight.w600),
        bodyLarge: TextStyle(color: _inkPrimary, height: 1.4),
        bodyMedium: TextStyle(color: _inkSecondary, height: 1.4),
        labelLarge: TextStyle(fontWeight: FontWeight.w600),
      ),
    );
  }
}
