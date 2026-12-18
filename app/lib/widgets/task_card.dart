import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/scheduled_task.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../theme/app_colors.dart';
import '../utils/time_formatter.dart';
import 'pressable.dart';

class TaskCard extends StatelessWidget {
  final ScheduledTask task;
  final VoidCallback? onToggle;
  final VoidCallback? onRunNow;
  final VoidCallback? onDelete;
  final VoidCallback? onTap;
  final bool isHorizontal;

  const TaskCard({
    super.key,
    required this.task,
    this.onToggle,
    this.onRunNow,
    this.onDelete,
    this.onTap,
    this.isHorizontal = false,
  });

  Color _getCardTint(IkyPalette pal) {
    if (task.scheduleType == 'daily') return pal.tealTint;
    if (task.scheduleType == 'email_arrival') return pal.yellowTint;
    if (task.taskType == 'briefing') return pal.purpleTint;
    return pal.card;
  }

  IconData _getIcon() {
    if (task.isCompleted) return Icons.check_circle_rounded;
    if (task.taskType == 'briefing') return Icons.record_voice_over_rounded;
    if (task.scheduleType == 'email_arrival') {
      return Icons.mark_email_unread_rounded;
    }
    if (task.scheduleType == 'weekly') return Icons.date_range_rounded;
    return Icons.alarm_rounded;
  }

  String _humanBadge(bool use24Hour) {
    final t = task.timeOfDay != null && task.timeOfDay!.isNotEmpty
        ? TimeFormatter.formatHhMm(task.timeOfDay, use24Hour: use24Hour)
        : '';
    if (task.scheduleType == 'email_arrival') return 'On new email';
    if (task.cronExpression != null &&
        task.cronExpression!.trim().endsWith('1-5')) {
      return 'Weekdays${t.isNotEmpty ? ' • $t' : ''}';
    }
    if (task.scheduleType == 'weekly' && task.dayOfWeek != null) {
      final d = task.dayOfWeek!;
      final cap = d.isNotEmpty
          ? '${d[0].toUpperCase()}${d.substring(1).toLowerCase()}'
          : d;
      return '$cap${t.isNotEmpty ? ' • $t' : ''}';
    }
    if (task.scheduleType == 'one_off') {
      return 'Once${t.isNotEmpty ? ' • $t' : ''}';
    }
    if (t.isNotEmpty) {
      return 'Daily • $t';
    }
    return task.scheduleType;
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final use24Hour = context.select<SettingsProvider?, bool>(
      (s) => s?.use24HourFormat ?? TimeFormatter.defaultUse24Hour,
    );
    final smoothActive = context.select<SettingsProvider?, bool>(
      (s) => s?.isSmoothModeActive ?? false,
    );
    final voiceReady = (task.triggerType == 'time' && !task.isCompleted)
        ? context.select<TaskProvider?, bool?>(
            (tp) => tp?.isReminderVoiceReady(task.title),
          )
        : null;
    final badge = _humanBadge(use24Hour);
    final isMuted = !task.isActive || task.isCompleted;
    final tint = task.isCompleted ? pal.cardSubtle : _getCardTint(pal);

    if (isHorizontal) {
      return Pressable(
        onTap: onTap ?? onRunNow,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          width: 248,
          margin: const EdgeInsets.only(right: 14),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: tint,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: pal.border),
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
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: pal.card,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(_getIcon(), size: 20, color: pal.textPrimary),
                  ),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: task.isActive ? pal.pillBg : pal.cardSubtle,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        badge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: task.isActive ? pal.pillFg : pal.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    task.description.isNotEmpty ? task.description : badge,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: pal.textSecondary,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: !isMuted ? pal.card : pal.cardSubtle,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: !isMuted
              ? pal.border
              : pal.border.withValues(alpha: 0.45),
        ),
        boxShadow: smoothActive
            ? null
            : const [
                BoxShadow(
                  color: AppColors.shadowSubtle,
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
      ),
      child: Pressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: tint,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _getIcon(),
                      size: 22,
                      color: task.isCompleted
                          ? AppColors.statusActive
                          : pal.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          task.title,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: !isMuted
                                ? pal.textPrimary
                                : pal.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 3),
                              decoration: BoxDecoration(
                                color:
                                    !isMuted ? pal.tealTint : pal.cardSubtle,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                badge,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                            ),
                            Text(
                              task.isCompleted
                                  ? (task.completedAt != null
                                      ? 'Completed at ${TimeFormatter.formatDateTimeTime(task.completedAt!, use24Hour: use24Hour)}'
                                      : 'Completed')
                                  : (task.isActive ? 'Active' : 'Paused'),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: task.isCompleted || task.isActive
                                    ? AppColors.statusActive
                                    : AppColors.statusPaused,
                              ),
                            ),
                            if (voiceReady != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: voiceReady
                                      ? AppColors.statusActive
                                          .withValues(alpha: 0.14)
                                      : AppColors.statusPaused
                                          .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  voiceReady ? 'Voice ready' : 'Voice missing',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: voiceReady
                                        ? AppColors.statusActive
                                        : AppColors.statusPaused,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (!task.isCompleted)
                    Switch.adaptive(
                      value: task.isActive,
                      activeTrackColor: pal.pillBg,
                      onChanged: (_) => onToggle?.call(),
                    ),
                ],
              ),
              if (task.description.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  task.description,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: pal.textSecondary,
                    height: 1.38,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (onDelete != null)
                      TextButton.icon(
                        onPressed: onDelete,
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: const Text('Remove'),
                        style: TextButton.styleFrom(
                          foregroundColor: pal.textSecondary,
                        ),
                      ),
                    if (onRunNow != null)
                      Pressable(
                        onTap: onRunNow,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 15, vertical: 9),
                          decoration: BoxDecoration(
                            color: pal.pillBg,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_arrow_rounded,
                                  size: 17, color: pal.pillFg),
                              const SizedBox(width: 5),
                              Text(
                                'Run Now',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: pal.pillFg,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
