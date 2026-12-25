import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import 'pressable.dart';

/// Compact rounded status indicator used across Settings rows and cards.
class StatusChip extends StatelessWidget {
  final String label;
  final Color color;
  final bool showDot;

  const StatusChip({
    super.key,
    required this.label,
    required this.color,
    this.showDot = true,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Consistent grouped card container for Settings sections.
class SettingsSection extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final Color? titleColor;

  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.titleColor,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: titleColor ?? pal.textSecondary,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: pal.card,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: pal.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (int i = 0; i < children.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 68,
                    endIndent: 16,
                    color: pal.border.withValues(alpha: 0.7),
                  ),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Standardized 56dp+ Settings row with icon badge, optional status dot/chip, and haptic tap.
class SettingsTile extends StatelessWidget {
  final IconData icon;
  final Color? iconBg;
  final Color? iconColor;
  final String title;
  final String? subtitle;
  final Color? titleColor;
  final bool showAlertDot;
  final Widget? trailingChip;
  final VoidCallback? onTap;
  final Widget? trailing;

  const SettingsTile({
    super.key,
    required this.icon,
    this.iconBg,
    this.iconColor,
    required this.title,
    this.subtitle,
    this.titleColor,
    this.showAlertDot = false,
    this.trailingChip,
    this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: iconBg ?? pal.cardSubtle,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 19, color: iconColor ?? pal.textPrimary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: titleColor ?? pal.textPrimary,
                          ),
                        ),
                      ),
                      if (showAlertDot) ...[
                        const SizedBox(width: 7),
                        Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: AppColors.danger,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: pal.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailingChip != null) ...[
              const SizedBox(width: 8),
              trailingChip!,
            ],
            const SizedBox(width: 6),
            trailing ??
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: pal.textTertiary,
                ),
          ],
        ),
      ),
    );

    if (onTap == null) return row;
    return Pressable(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap!();
      },
      child: row,
    );
  }
}
