import 'package:flutter/material.dart';
import 'app_colors.dart';

/// Shared spacing and radius tokens across all screens for clean left alignment
/// and balanced breathing room at both 1.0x and 1.3x font scales.
class AppSpacing {
  AppSpacing._();

  static const double screenH = 20.0;
  static const double cardPad = 18.0;
  static const double sectionGap = 20.0;
  static const double rowGap = 12.0;
  static const double cardRadius = 22.0;
  static const EdgeInsets screenPadding =
      EdgeInsets.symmetric(horizontal: screenH);
  static const EdgeInsets cardPadding = EdgeInsets.all(cardPad);
}

/// Shared corner radius tokens across cards, sheets, controls, and pills.
class AppRadius {
  AppRadius._();

  static const double sm = 12.0;
  static const double md = 16.0;
  static const double lg = 22.0;
  static const double xl = 28.0;
  static const double pill = 999.0;
}

/// Subtle, calm elevation helpers matching the flat-border dark aesthetic.
class AppElevation {
  AppElevation._();

  static List<BoxShadow> soft(bool isDark) => isDark
      ? const []
      : const [
          BoxShadow(
            color: AppColors.shadowSubtle,
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ];

  static List<BoxShadow> glow(Color color, {double alpha = 0.22}) => [
        BoxShadow(
          color: color.withValues(alpha: alpha),
          blurRadius: 22,
          spreadRadius: -2,
          offset: const Offset(0, 6),
        ),
      ];
}

/// Unified calm motion timings and curves across transitions and micro-interactions.
class AppMotion {
  AppMotion._();

  static const Duration fast = Duration(milliseconds: 160);
  static const Duration normal = Duration(milliseconds: 260);
  static const Duration emphasis = Duration(milliseconds: 380);
  static const Curve standard = Curves.easeOutCubic;
  static const Curve gentle = Curves.easeInOutCubic;
}

class AppTheme {
  static ThemeData get lightTheme => _buildTheme(Brightness.light);
  static ThemeData get darkTheme => _buildTheme(Brightness.dark);

  static ThemeData _buildTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkBackground : AppColors.creamBackground;
    final card = isDark ? AppColors.darkCard : AppColors.cardBackground;
    final border = isDark ? AppColors.darkBorder : AppColors.borderLight;
    final fg = isDark ? AppColors.darkTextPrimary : AppColors.textPrimary;
    final muted = isDark ? AppColors.darkTextSecondary : AppColors.textSecondary;
    final pillBg = isDark ? AppColors.pastelTeal : AppColors.blackPill;
    final pillFg = isDark ? AppColors.blackPill : Colors.white;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: 'Poppins',
      scaffoldBackgroundColor: bg,
        colorScheme: isDark
          ? ColorScheme.dark(
              primary: AppColors.pastelTeal,
              secondary: AppColors.pastelPurple,
              surface: card,
              onPrimary: AppColors.blackPill,
              onSurface: fg,
              error: AppColors.danger,
            )
          : ColorScheme.light(
              primary: AppColors.blackPill,
              secondary: AppColors.pastelPurple,
              surface: card,
              onPrimary: Colors.white,
              onSurface: fg,
              error: AppColors.danger,
            ),
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: fg,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      textTheme: TextTheme(
        headlineLarge: TextStyle(
          fontSize: 32,
          fontWeight: FontWeight.w700,
          color: fg,
          letterSpacing: -0.6,
        ),
        headlineMedium: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w700,
          color: fg,
          letterSpacing: -0.3,
        ),
        titleLarge: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
        bodyLarge: TextStyle(
          fontSize: 15.5,
          fontWeight: FontWeight.w400,
          color: fg,
        ),
        bodyMedium: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: muted,
        ),
      ),
        cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: border),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: pillBg,
          foregroundColor: pillFg,
          elevation: 0,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w600,
            fontSize: 14.5,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: border),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(26),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          textStyle: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: card,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: pillBg, width: 1.5),
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        },
      ),
    );
  }
}
