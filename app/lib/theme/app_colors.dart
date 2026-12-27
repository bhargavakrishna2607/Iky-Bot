import 'package:flutter/material.dart';

class AppColors {
  // Light Surfaces (Warm Cream & Slate)
  static const Color creamBackground = Color(0xFFF7F5EF);
  static const Color cardBackground = Color(0xFFFFFFFF);
  static const Color cardSubtle = Color(0xFFEFECE4);

  // Dark Surfaces (Midnight Charcoal)
  static const Color darkBackground = Color(0xFF0E1014);
  static const Color darkCard = Color(0xFF171A21);
  static const Color darkCardSubtle = Color(0xFF1E222B);
  static const Color darkBorder = Color(0xFF272C37);

  // Pills & Text
  static const Color blackPill = Color(0xFF14171F);
  static const Color textPrimary = Color(0xFF151820);
  static const Color textSecondary = Color(0xFF5F6673);
  static const Color textTertiary = Color(0xFF8C929E);
  static const Color textOnDark = Color(0xFFFFFFFF);

  static const Color darkTextPrimary = Color(0xFFF3F4F7);
  static const Color darkTextSecondary = Color(0xFFA8AFBE);
  // >= 4.8:1 contrast on darkCard (#171A21) for accessible metadata/captions.
  static const Color darkTextTertiary = Color(0xFF8E96A6);

  // Signature Accents (Mint + Muted Lavender + Soft Amber/Coral)
  static const Color pastelTeal = Color(0xFF6EE7C8);
  static const Color pastelTealLight = Color(0xFFE3FBF4);
  static const Color pastelTealDark = Color(0xFF172B27);

  static const Color pastelYellow = Color(0xFFFDE184);
  static const Color pastelYellowLight = Color(0xFFFFF7DB);
  static const Color pastelYellowDark = Color(0xFF2E291B);

  static const Color pastelCoral = Color(0xFFFFB4A2);
  static const Color pastelCoralLight = Color(0xFFFFECE8);
  static const Color pastelCoralDark = Color(0xFF33211E);

  static const Color pastelPurple = Color(0xFF9E8CFC);
  static const Color pastelPurpleLight = Color(0xFFEEEBFE);
  static const Color pastelPurpleDark = Color(0xFF231E3A);

  // Status Colors
  static const Color statusActive = Color(0xFF2EB872);
  static const Color statusPaused = Color(0xFFED8B26);
  static const Color danger = Color(0xFFE55353);

  // Borders & Shadows
  static const Color borderLight = Color(0xFFE4DFD4);
  static const Color shadowSubtle = Color(0x0B000000);
}

class IkyPalette {
  final bool isDark;
  final Color bg;
  final Color card;
  final Color cardSubtle;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color pillBg;
  final Color pillFg;
  final Color tealTint;
  final Color yellowTint;
  final Color coralTint;
  final Color purpleTint;
  final Color userBubble;
  final Color userBubbleText;
  final Color botBubble;

  Color get lavenderTint => purpleTint;
  // WCAG AA >= 4.5:1 link color (deep teal #0F6B5B on light, mint #6EE7C8 on dark).
  Color get linkColor =>
      isDark ? AppColors.pastelTeal : const Color(0xFF0F6B5B);
  Color get glowBorder =>
      (isDark ? AppColors.pastelPurple : AppColors.pastelTeal)
          .withValues(alpha: isDark ? 0.35 : 0.45);
  LinearGradient get accentGradient => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [AppColors.pastelTeal, AppColors.pastelPurple],
      );

  const IkyPalette._({
    required this.isDark,
    required this.bg,
    required this.card,
    required this.cardSubtle,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.pillBg,
    required this.pillFg,
    required this.tealTint,
    required this.yellowTint,
    required this.coralTint,
    required this.purpleTint,
    required this.userBubble,
    required this.userBubbleText,
    required this.botBubble,
  });

  static IkyPalette of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (dark) {
      return const IkyPalette._(
        isDark: true,
        bg: AppColors.darkBackground,
        card: AppColors.darkCard,
        cardSubtle: AppColors.darkCardSubtle,
        border: AppColors.darkBorder,
        textPrimary: AppColors.darkTextPrimary,
        textSecondary: AppColors.darkTextSecondary,
        textTertiary: AppColors.darkTextTertiary,
        pillBg: AppColors.pastelTeal,
        pillFg: AppColors.blackPill,
        tealTint: AppColors.pastelTealDark,
        yellowTint: AppColors.pastelYellowDark,
        coralTint: AppColors.pastelCoralDark,
        purpleTint: AppColors.pastelPurpleDark,
        userBubble: AppColors.pastelTeal,
        userBubbleText: AppColors.blackPill,
        botBubble: AppColors.darkCard,
      );
    }
    return const IkyPalette._(
      isDark: false,
      bg: AppColors.creamBackground,
      card: AppColors.cardBackground,
      cardSubtle: AppColors.cardSubtle,
      border: AppColors.borderLight,
      textPrimary: AppColors.textPrimary,
      textSecondary: AppColors.textSecondary,
      textTertiary: AppColors.textTertiary,
      pillBg: AppColors.blackPill,
      pillFg: Colors.white,
      tealTint: AppColors.pastelTealLight,
      yellowTint: AppColors.pastelYellowLight,
      coralTint: AppColors.pastelCoralLight,
      purpleTint: AppColors.pastelPurpleLight,
      userBubble: AppColors.blackPill,
      userBubbleText: Colors.white,
      botBubble: AppColors.cardBackground,
    );
  }
}
