import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/task_provider.dart';
import '../theme/app_colors.dart';
import '../utils/time_formatter.dart';

/// Shared Done / Snooze / Reschedule action handler used by both Chat inline
/// reminder cards and Home's Today card so alarms and linked to-dos stay in sync.
Future<void> handleOverdueReminderAction(
  BuildContext context, {
  required String action,
  required Map<String, dynamic> reminder,
  ScaffoldMessengerState? messengerOverride,
}) async {
  final id = (reminder['id'] ?? '').toString().trim();
  final title = (reminder['title'] ?? 'Reminder').toString().trim();
  if (id.isEmpty) return;
  final tasks = context.read<TaskProvider>();
  final messenger = messengerOverride ?? ScaffoldMessenger.maybeOf(context);
  final pal = IkyPalette.of(context);

  void toast(String msg) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(seconds: 3),
        ),
      );
  }

  if (action == 'done') {
    HapticFeedback.lightImpact();
    final ok = await tasks.completeReminderWithSync(id);
    if (ok) {
      toast('Marked "$title" done');
    } else {
      toast('Could not update "$title"');
    }
    return;
  }

  if (action == 'snooze') {
    final choice = await showModalBottomSheet<Duration>(
      context: context,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        final now = DateTime.now();
        final tomorrowNine = DateTime(now.year, now.month, now.day + 1, 9, 0);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Snooze "$title"',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  leading: Icon(Icons.snooze_rounded, color: pal.textPrimary),
                  title: const Text('In 15 minutes'),
                  onTap: () =>
                      Navigator.pop(sheetCtx, const Duration(minutes: 15)),
                ),
                ListTile(
                  leading: Icon(Icons.schedule_rounded, color: pal.textPrimary),
                  title: const Text('In 1 hour'),
                  onTap: () =>
                      Navigator.pop(sheetCtx, const Duration(hours: 1)),
                ),
                ListTile(
                  leading:
                      Icon(Icons.wb_sunny_outlined, color: pal.textPrimary),
                  title: const Text('Tomorrow at 9:00 AM'),
                  onTap: () => Navigator.pop(
                    sheetCtx,
                    tomorrowNine.difference(now),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (choice == null) return;
    final target = DateTime.now().add(choice);
    final ok = await tasks.rescheduleReminder(id, target);
    if (ok) {
      toast(
        'Snoozed "$title" to ${TimeFormatter.formatFriendlyDateTime(target.toIso8601String())}',
      );
    } else {
      toast('Could not snooze "$title"');
    }
    return;
  }

  if (action == 'reschedule') {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (pickedDate == null || !context.mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))),
    );
    if (pickedTime == null) return;
    final target = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );
    final ok = await tasks.rescheduleReminder(id, target);
    if (ok) {
      toast(
        'Rescheduled "$title" to ${TimeFormatter.formatFriendlyDateTime(target.toIso8601String())}',
      );
    } else {
      toast('Could not reschedule "$title"');
    }
  }
}

class CompactActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  const CompactActionChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final fg = color ?? pal.textPrimary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: pal.cardSubtle,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: pal.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
