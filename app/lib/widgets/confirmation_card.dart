import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/chat_message.dart';
import '../providers/settings_provider.dart';
import '../theme/app_colors.dart';
import 'pressable.dart';

class ConfirmationCard extends StatelessWidget {
  final ActionConfirmation confirmation;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;
  final bool isLoading;

  const ConfirmationCard({
    super.key,
    required this.confirmation,
    required this.onConfirm,
    required this.onCancel,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final decided = confirmation.isConfirmed || confirmation.isCancelled;
    final smoothActive = context.select<SettingsProvider?, bool>(
      (s) => s?.isSmoothModeActive ?? false,
    );

    return Container(
      margin: const EdgeInsets.only(top: 10, bottom: 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: pal.yellowTint,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: AppColors.pastelYellow.withValues(alpha: 0.75),
          width: 1.5,
        ),
        boxShadow: smoothActive
            ? null
            : const [
                BoxShadow(
                  color: AppColors.shadowSubtle,
                  blurRadius: 10,
                  offset: Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: pal.card,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  confirmation.actionType == 'send_email'
                      ? Icons.send_rounded
                      : Icons.warning_amber_rounded,
                  size: 18,
                  color: pal.textPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  confirmation.title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: pal.card.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              confirmation.summary,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.4,
                color: pal.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (decided)
            Row(
              children: [
                Icon(
                  confirmation.isConfirmed
                      ? Icons.check_circle_rounded
                      : Icons.cancel_rounded,
                  size: 18,
                  color: confirmation.isConfirmed
                      ? AppColors.statusActive
                      : pal.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  confirmation.isConfirmed ? 'Confirmed' : 'Cancelled',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: confirmation.isConfirmed
                        ? AppColors.statusActive
                        : pal.textSecondary,
                  ),
                ),
              ],
            )
          else
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: isLoading ? null : onCancel,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: pal.card,
                    ),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Pressable(
                    onTap: isLoading ? null : onConfirm,
                    borderRadius: BorderRadius.circular(26),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        color: pal.pillBg,
                        borderRadius: BorderRadius.circular(26),
                      ),
                      child: Center(
                        child: Text(
                          'Confirm',
                          style: TextStyle(
                            color: pal.pillFg,
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
