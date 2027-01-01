import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/scheduled_task.dart';
import '../models/todo_item.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/local_notification_service.dart';
import '../theme/app_colors.dart';
import '../utils/performance_tracker.dart';
import '../utils/time_formatter.dart';
import '../widgets/celebration_burst.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import '../widgets/skeleton_card.dart';
import '../widgets/task_card.dart';

class TasksScreen extends StatefulWidget {
  const TasksScreen({super.key});

  static void showCreateSheet(BuildContext context, {bool todoMode = true}) {
    if (todoMode) {
      const _TodosSheetHelper().show(context);
    } else {
      const _TasksSheetHelper().show(context);
    }
  }

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> {
  String? _celebrationText;
  Timer? _celebrationTimer;

  void _showCelebration(String text) {
    HapticFeedback.mediumImpact();
    _celebrationTimer?.cancel();
    setState(() => _celebrationText = text);
    _celebrationTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _celebrationText == text) {
        setState(() => _celebrationText = null);
      }
    });
  }

  @override
  void dispose() {
    _celebrationTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final taskProvider = context.watch<TaskProvider>();
    final localNotif = context.watch<LocalNotificationService?>();
    final settings = context.watch<SettingsProvider>();
    final tasks = taskProvider.tasks;
    final isTodoTab = taskProvider.selectedSegment == 'todo';
    final isRemindersTab = taskProvider.selectedSegment == 'reminders';

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        title: Text(
          'Tasks & Routines',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: pal.textPrimary,
            letterSpacing: -0.4,
          ),
        ),
        actions: [
          if (!isTodoTab)
            IconButton(
              tooltip: 'Schedule 1-min spoken reminder',
              icon: Icon(Icons.timer_outlined, color: pal.textPrimary),
              onPressed: () async {
                final ok = await taskProvider.scheduleQuickOneMinuteAlert(
                  title: 'Quick Reminder',
                  description: 'Scheduled 1-minute spoken reminder',
                  userName: settings.userName,
                );
                if (ok && context.mounted) {
                  _showCelebration('Spoken reminder set for 1 minute from now!');
                }
              },
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Pressable(
              onTap: () {
                if (isTodoTab) {
                  const _TodosSheetHelper().show(
                    context,
                    onCreated: (title) => _showCelebration('Added "$title"!'),
                  );
                } else if (isRemindersTab) {
                  _showReminderEditorSheet(
                    context,
                    onSaved: (msg) => _showCelebration(msg),
                  );
                } else {
                  const _TasksSheetHelper().show(
                    context,
                    onCreated: (title) => _showCelebration('Added "$title"!'),
                  );
                }
              },
              borderRadius: BorderRadius.circular(24),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                decoration: BoxDecoration(
                  color: pal.pillBg,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Row(
                  children: [
                    Icon(Icons.add_rounded, size: 18, color: pal.pillFg),
                    const SizedBox(width: 4),
                    Text(
                      'New',
                      style: TextStyle(
                        color: pal.pillFg,
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollUpdateNotification) {
            PerformanceTracker.instance.setInteraction(
              'scroll',
              ttl: const Duration(milliseconds: 250),
            );
          }
          return false;
        },
        child: Column(
        children: [
          if (_celebrationText != null)
            CelebrationOverlay(message: _celebrationText!),

          // Segmented control: To-do | Reminders | Routines
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: pal.cardSubtle,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: pal.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _segmentPill(
                      pal,
                      label: 'To-do (${taskProvider.activeTodos.length})',
                      selected: isTodoTab,
                      onTap: () => taskProvider.setSegment('todo'),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: _segmentPill(
                      pal,
                      label:
                          'Reminders (${taskProvider.activeRemindersCount})',
                      selected: isRemindersTab,
                      onTap: () => taskProvider.setSegment('reminders'),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: _segmentPill(
                      pal,
                      label: 'Routines',
                      selected: !isTodoTab && !isRemindersTab,
                      onTap: () => taskProvider.setSegment('routines'),
                    ),
                  ),
                ],
              ),
            ),
          ),

          if (isTodoTab)
            Expanded(
              child: _buildTodosList(pal, taskProvider, settings),
            )
          else if (isRemindersTab)
            Expanded(
              child: _buildRemindersList(pal, taskProvider, settings),
            )
          else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _filterChip(pal, taskProvider, 'all', 'All'),
                        const SizedBox(width: 8),
                        _filterChip(pal, taskProvider, 'active', 'Active'),
                        const SizedBox(width: 8),
                        _filterChip(pal, taskProvider, 'paused', 'Paused'),
                        const SizedBox(width: 8),
                        _filterChip(pal, taskProvider, 'completed', 'Completed'),
                        const SizedBox(width: 8),
                        _filterChip(pal, taskProvider, 'calendar', 'Calendar'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (localNotif != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: pal.card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: pal.border),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.notifications_active_outlined,
                            size: 14, color: AppColors.statusActive),
                        const SizedBox(width: 4),
                        TweenAnimationBuilder<int>(
                          tween: IntTween(
                              begin: 0, end: localNotif.scheduledCount),
                          duration: const Duration(milliseconds: 350),
                          builder: (_, val, __) => Text(
                            '$val active',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: pal.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          Expanded(
            child: taskProvider.selectedFilter == 'calendar'
                ? _buildCalendarEventsList(pal, taskProvider, settings)
                : taskProvider.isLoading && tasks.isEmpty
                ? ListView(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 8),
                    children: const [
                      SkeletonCard(height: 132),
                      SizedBox(height: 14),
                      SkeletonCard(height: 132),
                    ],
                  )
                : RefreshIndicator(
                    onRefresh: taskProvider.loadTasks,
                    child: tasks.isEmpty
                        ? ListView(
                            padding: const EdgeInsets.all(28),
                            children: [
                              const SizedBox(height: 40),
                              Container(
                                padding: const EdgeInsets.all(24),
                                decoration: BoxDecoration(
                                  color: pal.card,
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(color: pal.border),
                                ),
                                child: Column(
                                  children: [
                                    Icon(Icons.alarm_add_rounded,
                                            size: 42, color: pal.textSecondary)
                                        .animate(
                                          onPlay: (c) {
                                            if (!(MediaQuery
                                                    .maybeDisableAnimationsOf(
                                                        context) ??
                                                false)) {
                                              c.repeat(reverse: true);
                                            }
                                          },
                                        )
                                        .scale(
                                          begin: const Offset(0.95, 0.95),
                                          end: const Offset(1.05, 1.05),
                                          duration: 1400.ms,
                                        ),
                                    const SizedBox(height: 12),
                                    Text(
                                      'Nothing queued here',
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w600,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Tap + New or ask Iky in Chat to set up a daily, weekday, or one-time spoken reminder.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: pal.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    Wrap(
                                      spacing: 10,
                                      runSpacing: 10,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        ElevatedButton.icon(
                                          onPressed: () =>
                                              const _TasksSheetHelper().show(
                                            context,
                                            onCreated: (title) =>
                                                _showCelebration('Added "$title"!'),
                                          ),
                                          icon: const Icon(Icons.add_rounded, size: 18),
                                          label: const Text('Create Routine'),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: () async {
                                            final added = await taskProvider
                                                .addDailyBriefingRoutine(
                                              time: settings.briefingTime,
                                            );
                                            if (added != null && context.mounted) {
                                              _showCelebration(
                                                  'Added daily briefing!');
                                            }
                                          },
                                          icon: const Icon(
                                              Icons.wb_sunny_outlined,
                                              size: 18),
                                          label: const Text(
                                              'Add a daily briefing'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
                            itemCount: tasks.length,
                            itemBuilder: (context, index) {
                              final ScheduledTask task = tasks[index];
                              return Dismissible(
                                key: ValueKey(task.id),
                                direction: DismissDirection.endToStart,
                                background: Container(
                                  margin: const EdgeInsets.only(bottom: 14),
                                  padding: const EdgeInsets.only(right: 24),
                                  alignment: Alignment.centerRight,
                                  decoration: BoxDecoration(
                                    color: AppColors.danger,
                                    borderRadius: BorderRadius.circular(22),
                                  ),
                                  child: const Icon(
                                    Icons.delete_outline_rounded,
                                    color: Colors.white,
                                    size: 26,
                                  ),
                                ),
                                onDismissed: (_) {
                                  HapticFeedback.mediumImpact();
                                  taskProvider.deleteTask(
                                    task.id,
                                    userName: settings.userName,
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('Removed "${task.title}"'),
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                },
                                child: TaskCard(
                                  task: task,
                                  onToggle: () {
                                    HapticFeedback.selectionClick();
                                    taskProvider.toggleTaskStatus(task.id);
                                  },
                                  onDelete: () => taskProvider.deleteTask(
                                    task.id,
                                    userName: settings.userName,
                                  ),
                                  onRunNow: task.isCompleted
                                      ? null
                                      : () async {
                                          final res = await taskProvider.runTaskNow(
                                            task,
                                            userName: settings.userName,
                                          );
                                          if (context.mounted) {
                                            _showCelebration(
                                              'Done: "${task.title}" (${res['result']})',
                                            );
                                          }
                                        },
                                ),
                              );
                            },
                          ),
                  ),
          ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _segmentPill(
    IkyPalette pal, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? pal.pillBg : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: selected ? pal.pillFg : pal.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTodosList(
    IkyPalette pal,
    TaskProvider taskProvider,
    SettingsProvider settings,
  ) {
    final now = taskProvider.nowOverride ?? DateTime.now();
    final overdue = taskProvider.overdueTodos;
    final today = taskProvider.todayTodos
        .where((t) => !t.isOverdue(now))
        .toList();
    final upcoming = taskProvider.upcomingTodos;
    final noDate = taskProvider.noDateTodos;
    final done = taskProvider.doneTodos;
    final allEmpty = overdue.isEmpty &&
        today.isEmpty &&
        upcoming.isEmpty &&
        noDate.isEmpty &&
        done.isEmpty;

    if (allEmpty) {
      return RefreshIndicator(
        onRefresh: taskProvider.loadTasks,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
          children: [
            const SizedBox(height: 36),
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: pal.card,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: pal.border),
              ),
              child: Column(
                children: [
                  Icon(Icons.check_circle_outline_rounded,
                      size: 44, color: pal.textSecondary),
                  const SizedBox(height: 12),
                  Text(
                    'No to-dos yet',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Tap + New above or tell Iky "add buy milk" or "I have an exam tomorrow".',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => const _TodosSheetHelper().show(
                      context,
                      onCreated: (title) =>
                          _showCelebration('Added "$title"!'),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('New to-do'),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: taskProvider.loadTasks,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
        children: [
          if (overdue.isNotEmpty) ...[
            _todoGroupHeader(
              pal,
              'Overdue',
              overdue.length,
              isAlert: true,
              trailing: taskProvider.overdueOneTimeCount > 0
                  ? TextButton(
                      key: const ValueKey<String>('move_all_overdue_todos_btn'),
                      onPressed: () =>
                          _confirmAndMoveAllOverdue(context, taskProvider),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Move all to tomorrow',
                        style: TextStyle(fontSize: 12),
                      ),
                    )
                  : null,
            ),
            ...overdue.map((t) => _todoRow(pal, t, taskProvider, settings)),
            const SizedBox(height: 10),
          ],
          if (today.isNotEmpty) ...[
            _todoGroupHeader(pal, 'Today', today.length),
            ...today.map((t) => _todoRow(pal, t, taskProvider, settings)),
            const SizedBox(height: 10),
          ],
          if (upcoming.isNotEmpty) ...[
            _todoGroupHeader(pal, 'Upcoming', upcoming.length),
            ...upcoming.map((t) => _todoRow(pal, t, taskProvider, settings)),
            const SizedBox(height: 10),
          ],
          if (noDate.isNotEmpty) ...[
            _todoGroupHeader(pal, 'No date', noDate.length),
            ...noDate.map((t) => _todoRow(pal, t, taskProvider, settings)),
            const SizedBox(height: 10),
          ],
          if (done.isNotEmpty) ...[
            _todoGroupHeader(pal, 'Done', done.length),
            ...done.map((t) => _todoRow(pal, t, taskProvider, settings)),
          ],
        ],
      ),
    );
  }

  Widget _todoGroupHeader(
    IkyPalette pal,
    String label,
    int count, {
    bool isAlert = false,
    Widget? trailing,
  }) {
    final titleGroup = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: isAlert ? AppColors.danger : pal.textSecondary,
            letterSpacing: 0.3,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$count',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: isAlert ? AppColors.danger : pal.textTertiary,
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: trailing == null
          ? titleGroup
          : SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 2,
                children: [titleGroup, trailing],
              ),
            ),
    );
  }

  Future<void> _confirmAndMoveAllOverdue(
    BuildContext context,
    TaskProvider taskProvider,
  ) async {
    final count = taskProvider.overdueOneTimeCount;
    if (count == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Move overdue items to tomorrow?'),
        content: Text(
          'Moves $count one-time overdue ${count == 1 ? 'item' : 'items'} to tomorrow while keeping each item\'s original time (date-only items stay date-only). Recurring reminders are skipped.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Move to tomorrow'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final snapshot = await taskProvider.moveAllOverdueToTomorrow();
    if (snapshot.isEmpty || !context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 6),
          content: Text(
            'Moved $count overdue ${count == 1 ? 'item' : 'items'} to tomorrow',
          ),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () {
              taskProvider.undoMoveOverdueToTomorrow(snapshot);
            },
          ),
        ),
      );
  }

  Widget _todoRow(
    IkyPalette pal,
    TodoItem item,
    TaskProvider taskProvider,
    SettingsProvider settings,
  ) {
    String? dateLabel;
    final d = item.dueDateParsed;
    if (d != null) {
      final now = (taskProvider.nowOverride ?? DateTime.now()).toLocal();
      final today = DateTime(now.year, now.month, now.day);
      final tom = today.add(const Duration(days: 1));
      if (d == today) {
        dateLabel = 'Today';
      } else if (d == tom) {
        dateLabel = 'Tomorrow';
      } else if (d.isBefore(today)) {
        dateLabel = item.done
            ? DateFormat('MMM d').format(d)
            : 'Overdue (${DateFormat('MMM d').format(d)})';
      } else {
        dateLabel = DateFormat('EEE, MMM d').format(d);
      }
      if (item.dueTime != null && item.dueTime!.trim().isNotEmpty) {
        dateLabel =
            '$dateLabel, ${TimeFormatter.formatHhMm(item.dueTime, use24Hour: settings.use24HourFormat)}';
      }
    }

    return Dismissible(
      key: ValueKey('todo_${item.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.only(right: 22),
        alignment: Alignment.centerRight,
        decoration: BoxDecoration(
          color: AppColors.danger,
          borderRadius: BorderRadius.circular(18),
        ),
        child: const Icon(Icons.delete_outline_rounded,
            color: Colors.white, size: 24),
      ),
      onDismissed: (_) {
        HapticFeedback.mediumImpact();
        taskProvider.deleteTodoItem(item.id);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Removed "${item.title}"'),
            duration: const Duration(seconds: 2),
          ),
        );
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: pal.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: pal.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () {
            final wasDone = item.done;
            HapticFeedback.lightImpact();
            taskProvider.toggleTodoDone(item.id);
            if (!wasDone) {
              final todayItems = taskProvider.todayTodos;
              final allTodayDone = todayItems.isNotEmpty &&
                  todayItems.every((t) => t.id == item.id || t.done);
              _showCelebration(
                allTodayDone
                    ? "All of today's to-dos done!"
                    : 'Completed "${item.title}"!',
              );
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: AnimatedTodoCheck(
                    checked: item.done,
                    activeColor: AppColors.statusActive,
                    borderColor: pal.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (item.isHighPriority && !item.done)
                            Container(
                              margin: const EdgeInsets.only(right: 6),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.danger.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                'High',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.danger,
                                ),
                              ),
                            ),
                          Expanded(
                            child: Text(
                              item.title,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: item.done
                                    ? pal.textTertiary
                                    : pal.textPrimary,
                                decoration: item.done
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (dateLabel != null ||
                          item.reminderEnabled ||
                          item.calendarEventId != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              if (dateLabel != null)
                                Text(
                                  dateLabel,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: (item.isDueTodayOrOverdue() &&
                                            !item.done &&
                                            item.dueDateParsed!
                                                .isBefore(DateTime(
                                              DateTime.now().year,
                                              DateTime.now().month,
                                              DateTime.now().day,
                                            )))
                                        ? AppColors.danger
                                        : pal.textSecondary,
                                  ),
                                ),
                              if (item.reminderEnabled)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.notifications_active_outlined,
                                        size: 13, color: pal.textSecondary),
                                    const SizedBox(width: 3),
                                    Text(
                                      TimeFormatter.formatHhMm(
                                        item.reminderTime ??
                                            settings.defaultTodoReminderHhMm,
                                        use24Hour: settings.use24HourFormat,
                                      ),
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: pal.textSecondary,
                                      ),
                                    ),
                                    if (!item.done) ...[
                                      const SizedBox(width: 6),
                                      Builder(
                                        builder: (_) {
                                          final ready = taskProvider
                                              .isReminderVoiceReady(item.title);
                                          return Text(
                                            ready
                                                ? 'Voice ready'
                                                : 'Voice missing',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: ready
                                                  ? AppColors.statusActive
                                                  : AppColors.statusPaused,
                                            ),
                                          );
                                        },
                                      ),
                                    ],
                                  ],
                                ),
                              if (item.calendarEventId != null)
                                Icon(Icons.event_available_rounded,
                                    size: 14, color: AppColors.statusActive),
                            ],
                          ),
                        ),
                      if (item.notes != null && item.notes!.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            item.notes!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (!item.done)
                  IconButton(
                    key: ValueKey<String>('todo_priority_btn_${item.id}'),
                    tooltip: item.isHighPriority
                        ? 'Remove high priority'
                        : 'Mark high priority',
                    icon: Icon(
                      item.isHighPriority
                          ? Icons.flag_rounded
                          : Icons.flag_outlined,
                      size: 20,
                      color: item.isHighPriority
                          ? AppColors.danger
                          : pal.textTertiary,
                    ),
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      taskProvider.toggleTodoHighPriority(item.id);
                    },
                  ),
                IconButton(
                  tooltip: 'Delete to-do',
                  icon: Icon(Icons.delete_outline_rounded,
                      size: 20, color: pal.textTertiary),
                  onPressed: () {
                    HapticFeedback.mediumImpact();
                    taskProvider.deleteTodoItem(item.id);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRemindersList(
    IkyPalette pal,
    TaskProvider taskProvider,
    SettingsProvider settings,
  ) {
    final now = (taskProvider.nowOverride ?? DateTime.now()).toLocal();
    final rems = List<Map<String, dynamic>>.from(taskProvider.reminders)
      ..sort((a, b) {
        final aDone = a['is_completed'] == true || a['is_completed'] == 1;
        final bDone = b['is_completed'] == true || b['is_completed'] == 1;
        if (aDone != bDone) return aDone ? 1 : -1;
        final aOver = TimeFormatter.isReminderOverdue(a, now: now);
        final bOver = TimeFormatter.isReminderOverdue(b, now: now);
        if (aOver != bOver) return aOver ? -1 : 1;
        return 0;
      });
    if (rems.isEmpty) {
      return RefreshIndicator(
        onRefresh: taskProvider.loadTasks,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
          children: [
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: pal.card,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: pal.border),
              ),
              child: Column(
                children: [
                  Icon(Icons.notifications_none_rounded,
                      size: 42, color: pal.textSecondary),
                  const SizedBox(height: 12),
                  Text(
                    'No saved reminders',
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Reminders created by voice, chat, or here stay listed cleanly so you can edit or remove them anytime.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: pal.textSecondary,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: () => _showReminderEditorSheet(
                      context,
                      onSaved: (msg) => _showCelebration(msg),
                    ),
                    icon: const Icon(Icons.add_alert_rounded, size: 18),
                    label: const Text('New reminder'),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final overdueRemCount = taskProvider.overdueOneTimeReminders.length;
    return RefreshIndicator(
      onRefresh: taskProvider.loadTasks,
      child: Column(
        children: [
          if (overdueRemCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    Text(
                      '$overdueRemCount overdue',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.danger,
                      ),
                    ),
                    TextButton(
                      key: const ValueKey<String>(
                          'move_all_overdue_reminders_btn'),
                      onPressed: () =>
                          _confirmAndMoveAllOverdue(context, taskProvider),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Move all to tomorrow',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              itemCount: rems.length,
              itemBuilder: (_, idx) {
          final rem = rems[idx];
          final id = (rem['id'] ?? '').toString();
          final title = (rem['title'] ?? 'Reminder').toString();
          final due = (rem['due_date'] ?? 'Upcoming').toString();
          final done = rem['is_completed'] == true || rem['is_completed'] == 1;
          final isOverdue = !done && TimeFormatter.isReminderOverdue(rem, now: now);
          final dueLabel = TimeFormatter.formatReminderDue(
            rem,
            now: now,
            use24Hour: settings.use24HourFormat,
          );
          final ready = !done && taskProvider.isReminderVoiceReady(title);

          return Dismissible(
            key: ValueKey('rem_$id'),
            direction: DismissDirection.endToStart,
            background: Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.only(right: 22),
              alignment: Alignment.centerRight,
              decoration: BoxDecoration(
                color: AppColors.danger,
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(Icons.delete_outline_rounded,
                  color: Colors.white, size: 24),
            ),
            onDismissed: (_) {
              HapticFeedback.mediumImpact();
              final snapshot = Map<String, dynamic>.from(rem);
              taskProvider.deleteReminderItem(id, title: title);
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: Text('Deleted "$title"'),
                    duration: const Duration(seconds: 5),
                    action: SnackBarAction(
                      label: 'Undo',
                      onPressed: () {
                        taskProvider.restoreDeletedReminder(snapshot);
                      },
                    ),
                  ),
                );
            },
            child: Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: pal.card,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: pal.border),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => _showReminderEditorSheet(
                  context,
                  reminderId: id,
                  initialTitle: title,
                  initialDue: due,
                  onSaved: (msg) => _showCelebration(msg),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: () {
                          HapticFeedback.lightImpact();
                          taskProvider.updateReminderItem(
                            id,
                            isCompleted: !done,
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: AnimatedTodoCheck(
                            checked: done,
                            activeColor: AppColors.statusActive,
                            borderColor: pal.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: done
                                    ? pal.textTertiary
                                    : pal.textPrimary,
                                decoration: done
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Text(
                                  dueLabel,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: isOverdue
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                    color: isOverdue
                                        ? AppColors.danger
                                        : pal.textSecondary,
                                  ),
                                ),
                                if (!done)
                                  Text(
                                    ready ? 'Voice ready' : 'Voice missing',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: ready
                                          ? AppColors.statusActive
                                          : AppColors.statusPaused,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Edit reminder',
                        icon: Icon(Icons.edit_outlined,
                            size: 19, color: pal.textSecondary),
                        onPressed: () => _showReminderEditorSheet(
                          context,
                          reminderId: id,
                          initialTitle: title,
                          initialDue: due,
                          onSaved: (msg) => _showCelebration(msg),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Delete reminder',
                        icon: Icon(Icons.delete_outline_rounded,
                            size: 20, color: pal.textTertiary),
                        onPressed: () {
                          HapticFeedback.mediumImpact();
                          final snapshot = Map<String, dynamic>.from(rem);
                          taskProvider.deleteReminderItem(id, title: title);
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text('Deleted "$title"'),
                                duration: const Duration(seconds: 5),
                                action: SnackBarAction(
                                  label: 'Undo',
                                  onPressed: () {
                                    taskProvider.restoreDeletedReminder(snapshot);
                                  },
                                ),
                              ),
                            );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
          ),
        ],
      ),
    );
  }

  void _showReminderEditorSheet(
    BuildContext context, {
    String? reminderId,
    String? initialTitle,
    String? initialDue,
    void Function(String msg)? onSaved,
  }) {
    final pal = IkyPalette.of(context);
    final titleCtrl = TextEditingController(text: initialTitle ?? '');
    final dueCtrl = TextEditingController(
      text: (initialDue != null &&
              initialDue.trim().isNotEmpty &&
              initialDue != 'Today' &&
              initialDue != 'Upcoming')
          ? initialDue
          : DateFormat('yyyy-MM-dd').format(DateTime.now()),
    );
    String? errorMsg;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(
            22,
            20,
            22,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  reminderId == null ? 'New Reminder' : 'Edit Reminder',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: titleCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Reminder',
                    hintText: 'e.g. CDA Lab follow-up',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: dueCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Date & time (YYYY-MM-DD HH:MM)',
                    hintText: 'e.g. 2026-12-16 09:00',
                  ),
                ),
                if (errorMsg != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    errorMsg!,
                    style: const TextStyle(
                      color: AppColors.danger,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () async {
                      final t = titleCtrl.text.trim();
                      if (t.isEmpty) {
                        setModalState(
                            () => errorMsg = 'Please enter reminder text.');
                        return;
                      }
                      final d = dueCtrl.text.trim();
                      final tp = context.read<TaskProvider>();
                      if (reminderId == null) {
                        await tp.addReminderItem(
                            title: t, dueDate: d.isEmpty ? null : d);
                        if (ctx.mounted) Navigator.pop(ctx);
                        onSaved?.call('Added reminder "$t"!');
                      } else {
                        await tp.updateReminderItem(
                          reminderId,
                          title: t,
                          dueDate: d,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        onSaved?.call('Updated reminder "$t"!');
                      }
                    },
                    child: Text(reminderId == null ? 'Save Reminder' : 'Save'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCalendarEventsList(
    IkyPalette pal,
    TaskProvider taskProvider,
    SettingsProvider settings,
  ) {
    final events = taskProvider.calendarEvents;
    if (events.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(28),
        children: [
          const SizedBox(height: 40),
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: pal.card,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: pal.border),
            ),
            child: Column(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: 42, color: pal.textSecondary),
                const SizedBox(height: 12),
                Text(
                  'No calendar events added by Iky yet',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w600,
                    color: pal.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Ask Iky in Chat (e.g. "Add dentist tomorrow at 5 PM to my calendar") or enable "Also add to my calendar" when creating a dated routine.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return RefreshIndicator(
      onRefresh: taskProvider.loadTasks,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
        itemCount: events.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, idx) {
          final ev = events[idx];
          final title = (ev['title'] ?? 'Event').toString();
          final calName = (ev['calendar_name'] ?? 'Calendar').toString();
          final isAllDay = ev['all_day'] == 1 || ev['all_day'] == true;
          final startDt = DateTime.tryParse((ev['start_iso'] ?? '').toString());
          final dateLabel = startDt != null
              ? DateFormat('EEE, MMM d, y').format(startDt)
              : '';
          final timeLabel = isAllDay
              ? 'All day'
              : (startDt != null
                  ? TimeFormatter.formatDateTimeTime(
                      startDt,
                      use24Hour: settings.use24HourFormat,
                    )
                  : '');
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: pal.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: pal.border),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: pal.tealTint,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.event_available_rounded,
                      color: pal.textPrimary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '$dateLabel${timeLabel.isNotEmpty ? ' • $timeLabel' : ''}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: pal.textSecondary,
                        ),
                      ),
                      if (calName.isNotEmpty)
                        Text(
                          calName,
                          style: TextStyle(
                            fontSize: 12,
                            color: pal.textTertiary,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Open in Calendar',
                  icon: Icon(Icons.open_in_new_rounded,
                      color: pal.textPrimary, size: 20),
                  onPressed: () => taskProvider.openTrackedCalendarEvent(ev),
                ),
                IconButton(
                  tooltip: 'Remove event',
                  icon: const Icon(Icons.delete_outline_rounded,
                      color: AppColors.danger, size: 20),
                  onPressed: () async {
                    final id = (ev['event_id'] ?? '').toString();
                    final res = await taskProvider.deleteTrackedCalendarEvent(id);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            res['ok'] == true
                                ? 'Removed "$title" from calendar'
                                : (res['reason'] ?? 'Could not remove event')
                                    .toString(),
                          ),
                        ),
                      );
                    }
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _filterChip(
    IkyPalette pal,
    TaskProvider provider,
    String id,
    String label,
  ) {
    final active = provider.selectedFilter == id;
    return Pressable(
      onTap: () => provider.setFilter(id),
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
        decoration: BoxDecoration(
          color: active ? pal.pillBg : pal.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? pal.pillBg : pal.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: active ? pal.pillFg : pal.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _TasksSheetHelper {
  const _TasksSheetHelper();

  static const List<Map<String, String>> _weekDays = [
    {'id': 'mon', 'label': 'Mon'},
    {'id': 'tue', 'label': 'Tue'},
    {'id': 'wed', 'label': 'Wed'},
    {'id': 'thu', 'label': 'Thu'},
    {'id': 'fri', 'label': 'Fri'},
    {'id': 'sat', 'label': 'Sat'},
    {'id': 'sun', 'label': 'Sun'},
  ];

  void show(
    BuildContext context, {
    void Function(String title)? onCreated,
  }) {
    final pal = IkyPalette.of(context);
    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();

    String triggerType = 'time';
    String scheduleType = 'daily';
    String timeOfDay = '08:30';
    String dayOfWeek = 'mon';
    DateTime selectedDate = DateTime.now();
    bool addToCalendar = false;
    String? validationError;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final bottomInset = MediaQuery.of(context).viewInsets.bottom;
            return Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.85,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 14, 14, 8),
                      child: Column(
                        children: [
                          Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: pal.border,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'New Routine',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: pal.textPrimary,
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () => Navigator.pop(ctx),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: pal.border),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextField(
                              controller: titleCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Title',
                                hintText: 'e.g. Revise DBMS every weekday',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: descCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Note (optional)',
                                hintText: 'Shown in reminder alert',
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              'Trigger',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: pal.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: ChoiceChip(
                                    showCheckmark: false,
                                    label: const SizedBox(
                                      width: double.infinity,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text('Scheduled Time'),
                                      ),
                                    ),
                                    selected: triggerType == 'time',
                                    onSelected: (_) => setModalState(() {
                                      triggerType = 'time';
                                    }),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: ChoiceChip(
                                    showCheckmark: false,
                                    label: const SizedBox(
                                      width: double.infinity,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text('New Email'),
                                      ),
                                    ),
                                    selected: triggerType == 'event',
                                    onSelected: (_) => setModalState(() {
                                      triggerType = 'event';
                                    }),
                                  ),
                                ),
                              ],
                            ),
                            if (triggerType == 'time') ...[
                              const SizedBox(height: 16),
                              Text(
                                'Repeat',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  _freqChip('daily', 'Daily', scheduleType,
                                      (v) => setModalState(() => scheduleType = v)),
                                  _freqChip('weekdays', 'Weekdays', scheduleType,
                                      (v) => setModalState(() => scheduleType = v)),
                                  _freqChip('weekly', 'Weekly', scheduleType,
                                      (v) => setModalState(() => scheduleType = v)),
                                  _freqChip('one_off', 'Once', scheduleType,
                                      (v) => setModalState(() => scheduleType = v)),
                                ],
                              ),
                              if (scheduleType == 'weekly') ...[
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 6,
                                  children: _weekDays.map((d) {
                                    return ChoiceChip(
                                      label: Text(d['label']!),
                                      selected: dayOfWeek == d['id'],
                                      onSelected: (_) => setModalState(() {
                                        dayOfWeek = d['id']!;
                                      }),
                                    );
                                  }).toList(),
                                ),
                              ],
                              if (scheduleType == 'one_off') ...[
                                const SizedBox(height: 12),
                                Material(
                                  color: pal.card,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                    side: BorderSide(color: pal.border),
                                  ),
                                  child: ListTile(
                                    leading:
                                        const Icon(Icons.calendar_today_rounded),
                                    title: const Text('Date'),
                                    trailing: Text(
                                      DateFormat('EEE, MMM d, y')
                                          .format(selectedDate),
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    onTap: () async {
                                      final picked = await showDatePicker(
                                        context: context,
                                        initialDate: selectedDate,
                                        firstDate: DateTime.now()
                                            .subtract(const Duration(days: 1)),
                                        lastDate: DateTime.now()
                                            .add(const Duration(days: 730)),
                                      );
                                      if (picked != null) {
                                        setModalState(
                                            () => selectedDate = picked);
                                      }
                                    },
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Material(
                                color: pal.card,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  side: BorderSide(color: pal.border),
                                ),
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.access_time_rounded),
                                  title: const Text('Time'),
                                  trailing: Text(
                                    TimeFormatter.formatHhMm(
                                      timeOfDay,
                                      use24Hour: context
                                          .read<SettingsProvider?>()
                                          ?.use24HourFormat,
                                    ),
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  onTap: () async {
                                    final parts = timeOfDay.split(':');
                                    final use24 = context
                                            .read<SettingsProvider?>()
                                            ?.use24HourFormat ??
                                        TimeFormatter.defaultUse24Hour;
                                    final picked = await showTimePicker(
                                      context: context,
                                      initialTime: TimeOfDay(
                                        hour: int.tryParse(parts[0]) ?? 8,
                                        minute: int.tryParse(parts[1]) ?? 30,
                                      ),
                                      builder: (pCtx, child) => MediaQuery(
                                        data: MediaQuery.of(pCtx).copyWith(
                                          alwaysUse24HourFormat: use24,
                                        ),
                                        child: child ?? const SizedBox.shrink(),
                                      ),
                                    );
                                    if (picked != null) {
                                      setModalState(() {
                                        timeOfDay =
                                            '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
                                      });
                                    }
                                  },
                                ),
                              ),
                              if (scheduleType == 'one_off') ...[
                                const SizedBox(height: 10),
                                SwitchListTile(
                                  contentPadding:
                                      const EdgeInsets.symmetric(horizontal: 4),
                                  title: const Text(
                                    'Also add to my calendar',
                                    style: TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                  subtitle: Text(
                                    'Saves this dated task to your phone calendar too',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: pal.textSecondary,
                                    ),
                                  ),
                                  value: addToCalendar,
                                  onChanged: (v) =>
                                      setModalState(() => addToCalendar = v),
                                ),
                              ],
                            ],
                            if (validationError != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                validationError!,
                                style: const TextStyle(
                                  color: AppColors.danger,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            const SizedBox(height: 20),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                onPressed: () async {
                                  final title = titleCtrl.text.trim();
                                  if (title.isEmpty) {
                                    setModalState(() => validationError =
                                        'Please enter a title.');
                                    return;
                                  }

                                  final timeParts = timeOfDay.split(':');
                                  final hh = int.tryParse(timeParts[0]) ?? 8;
                                  final mm = int.tryParse(timeParts[1]) ?? 30;

                                  String finalScheduleType = scheduleType;
                                  String? cronExpr;
                                  String? dow;
                                  if (scheduleType == 'weekdays') {
                                    finalScheduleType = 'cron';
                                    cronExpr = '$mm $hh * * 1-5';
                                    dow = 'mon-fri';
                                  } else if (scheduleType == 'weekly') {
                                    dow = dayOfWeek;
                                  }

                                  final taskProvider =
                                      context.read<TaskProvider>();
                                  await taskProvider.addTask({
                                    'title': title,
                                    'description': descCtrl.text.trim(),
                                    'trigger_type': triggerType,
                                    'schedule_type': triggerType == 'event'
                                        ? 'email_arrival'
                                        : finalScheduleType,
                                    'time_of_day':
                                        triggerType == 'time' ? timeOfDay : null,
                                    'day_of_week': dow,
                                    'cron_expression': cronExpr,
                                    'event_type': triggerType == 'event'
                                        ? 'new_email'
                                        : null,
                                  });

                                  if (triggerType == 'time' &&
                                      scheduleType == 'one_off' &&
                                      addToCalendar) {
                                    final evStart = DateTime(
                                      selectedDate.year,
                                      selectedDate.month,
                                      selectedDate.day,
                                      hh,
                                      mm,
                                    );
                                    final calRes = await taskProvider
                                        .createCalendarEventForTask(
                                      title: title,
                                      start: evStart,
                                      description: descCtrl.text.trim(),
                                    );
                                    if (calRes['ok'] != true &&
                                        context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            (calRes['reason'] ??
                                                    "Saved routine, but couldn't add to calendar.")
                                                .toString(),
                                          ),
                                        ),
                                      );
                                    }
                                  }

                                  if (ctx.mounted) Navigator.pop(ctx);
                                  onCreated?.call(title);
                                },
                                child: const Text('Save Reminder'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _freqChip(
    String id,
    String label,
    String current,
    ValueChanged<String> onSelect,
  ) {
    return ChoiceChip(
      label: Text(label),
      selected: current == id,
      onSelected: (_) => onSelect(id),
    );
  }
}

class _TodosSheetHelper {
  const _TodosSheetHelper();

  void show(
    BuildContext context, {
    void Function(String title)? onCreated,
  }) {
    final pal = IkyPalette.of(context);
    final settings = context.read<SettingsProvider>();
    final titleCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    DateTime? dueDate;
    String? dueTime;
    bool reminderEnabled = false;
    String reminderTime = settings.defaultTodoReminderHhMm;
    bool addToCalendar = false;
    bool isHighPriority = false;
    String? validationError;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final bottomInset = MediaQuery.of(context).viewInsets.bottom;
          final use24 = settings.use24HourFormat;
          final today = DateTime.now();
          final todayNorm = DateTime(today.year, today.month, today.day);
          final tomorrowNorm = todayNorm.add(const Duration(days: 1));
          return Padding(
            padding: EdgeInsets.only(bottom: bottomInset),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.85,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 14, 14, 8),
                    child: Column(
                      children: [
                        Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: pal.border,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'New To-do',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: pal.border),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: titleCtrl,
                            autofocus: true,
                            decoration: const InputDecoration(
                              labelText: 'Title',
                              hintText: 'e.g. Have an exam',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: notesCtrl,
                            maxLines: 2,
                            decoration: const InputDecoration(
                              labelText: 'Notes (optional)',
                              hintText: 'Topics, room, or extra info',
                            ),
                          ),
                          const SizedBox(height: 8),
                          SwitchListTile(
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 4),
                            title: const Text('High priority',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(
                              'Pinned to the top of its list',
                              style: TextStyle(
                                  fontSize: 12.5, color: pal.textSecondary),
                            ),
                            value: isHighPriority,
                            onChanged: (v) =>
                                setModalState(() => isHighPriority = v),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Due date (optional)',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('No date'),
                                selected: dueDate == null,
                                onSelected: (_) => setModalState(() {
                                  dueDate = null;
                                  dueTime = null;
                                  reminderEnabled = false;
                                  addToCalendar = false;
                                }),
                              ),
                              ChoiceChip(
                                label: const Text('Today'),
                                selected: dueDate == todayNorm,
                                onSelected: (_) =>
                                    setModalState(() => dueDate = todayNorm),
                              ),
                              ChoiceChip(
                                label: const Text('Tomorrow'),
                                selected: dueDate == tomorrowNorm,
                                onSelected: (_) =>
                                    setModalState(() => dueDate = tomorrowNorm),
                              ),
                              ActionChip(
                                label: Text(
                                  dueDate != null &&
                                          dueDate != todayNorm &&
                                          dueDate != tomorrowNorm
                                      ? DateFormat('MMM d').format(dueDate!)
                                      : 'Pick date',
                                ),
                                onPressed: () async {
                                  final picked = await showDatePicker(
                                    context: context,
                                    initialDate: dueDate ?? todayNorm,
                                    firstDate: todayNorm,
                                    lastDate:
                                        todayNorm.add(const Duration(days: 365)),
                                  );
                                  if (picked != null) {
                                    setModalState(() => dueDate = DateTime(
                                        picked.year, picked.month, picked.day));
                                  }
                                },
                              ),
                            ],
                          ),
                          if (dueDate != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              decoration: BoxDecoration(
                                color: pal.card,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: pal.border),
                              ),
                              child: ListTile(
                                leading: const Icon(Icons.access_time_rounded),
                                title: const Text('Due time (optional)'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      dueTime == null
                                          ? 'All day'
                                          : TimeFormatter.formatHhMm(
                                              dueTime!,
                                              use24Hour: use24,
                                            ),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700),
                                    ),
                                    if (dueTime != null)
                                      IconButton(
                                        icon: const Icon(Icons.clear_rounded,
                                            size: 18),
                                        onPressed: () =>
                                            setModalState(() => dueTime = null),
                                      ),
                                  ],
                                ),
                                onTap: () async {
                                  final parts = (dueTime ?? '09:00').split(':');
                                  final picked = await showTimePicker(
                                    context: context,
                                    initialTime: TimeOfDay(
                                      hour: int.tryParse(parts[0]) ?? 9,
                                      minute: int.tryParse(parts[1]) ?? 0,
                                    ),
                                    builder: (pCtx, child) => MediaQuery(
                                      data: MediaQuery.of(pCtx).copyWith(
                                        alwaysUse24HourFormat: use24,
                                      ),
                                      child: child ?? const SizedBox.shrink(),
                                    ),
                                  );
                                  if (picked != null) {
                                    setModalState(() {
                                      dueTime =
                                          '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
                                      reminderTime = dueTime!;
                                    });
                                  }
                                },
                              ),
                            ),
                            const SizedBox(height: 8),
                            SwitchListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              title: const Text('Remind me',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                reminderEnabled
                                    ? 'Alert at ${TimeFormatter.formatHhMm(reminderTime, use24Hour: use24)}'
                                    : 'Default: ${TimeFormatter.formatHhMm(settings.defaultTodoReminderHhMm, use24Hour: use24)}',
                                style: TextStyle(
                                    fontSize: 12.5, color: pal.textSecondary),
                              ),
                              value: reminderEnabled,
                              onChanged: (v) => setModalState(() {
                                reminderEnabled = v;
                                if (v && dueTime != null) {
                                  reminderTime = dueTime!;
                                }
                              }),
                            ),
                            SwitchListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              title: const Text('Also add to calendar',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                              value: addToCalendar,
                              onChanged: (v) =>
                                  setModalState(() => addToCalendar = v),
                            ),
                          ],
                          if (validationError != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              validationError!,
                              style: const TextStyle(
                                color: AppColors.danger,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: () async {
                                final title = titleCtrl.text.trim();
                                if (title.isEmpty) {
                                  setModalState(() =>
                                      validationError = 'Please enter a title.');
                                  return;
                                }
                                final ymd = dueDate == null
                                    ? null
                                    : DateFormat('yyyy-MM-dd').format(dueDate!);
                                final res = await context
                                    .read<TaskProvider>()
                                    .addTodo(
                                      title: title,
                                      notes: notesCtrl.text.trim(),
                                      dueDate: ymd,
                                      dueTime: dueTime,
                                      reminderEnabled: reminderEnabled,
                                      reminderTime:
                                          reminderEnabled ? reminderTime : null,
                                      addToCalendar: addToCalendar,
                                      isHighPriority: isHighPriority,
                                    );
                                if (res['ok'] == true) {
                                  if (ctx.mounted) Navigator.pop(ctx);
                                  onCreated?.call(title);
                                } else {
                                  setModalState(() => validationError =
                                      (res['reason'] ?? 'Could not save.')
                                          .toString());
                                }
                              },
                              child: const Text('Save To-do'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
