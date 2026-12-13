import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/chat_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/app_updater_service.dart';
import '../services/briefing_service.dart';
import '../services/voice_service.dart';
import '../theme/app_colors.dart';
import '../utils/time_formatter.dart';
import '../widgets/activity_card.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import '../widgets/voice_orb_widget.dart';
import 'settings_sub_screens.dart';

class HomeScreen extends StatelessWidget {
  final Function(int tabIndex, {bool openCreateTask})? onNavigateTab;

  const HomeScreen({super.key, this.onNavigateTab});

  void _triggerQuickChat(BuildContext context, String prompt) {
    final chatProvider = context.read<ChatProvider>();
    onNavigateTab?.call(1);
    chatProvider.sendMessage(prompt);
  }

  Future<void> _toggleBriefing(BuildContext context) async {
    final voiceService = context.read<VoiceService>();
    if (voiceService.isSpeaking) {
      await voiceService.stopSpeaking();
      return;
    }
    final briefingService = context.read<BriefingService>();
    final settings = context.read<SettingsProvider>();
    final briefing = await briefingService.buildTodayBriefing(
      userName: settings.userName,
      spokenName: settings.spokenName,
    );
    await voiceService.speak(briefing.speechText);
  }

  static String _stripMarkdown(String raw) {
    return raw
        .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1] ?? '')
        .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m[1] ?? '')
        .replaceAllMapped(RegExp(r'\*([^*]+)\*'), (m) => m[1] ?? '')
        .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m[1] ?? '')
        .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*[-*•]\s+', multiLine: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final taskProvider = context.watch<TaskProvider>();
    final voiceService = context.watch<VoiceService>();
    final updater = context.watch<AppUpdaterService?>();
    final settings = context.watch<SettingsProvider>();
    final chatProvider = context.watch<ChatProvider>();
    final today = DateTime.now();
    final bigDateNum = DateFormat('dd.MM').format(today);
    final bigDayAbbr = DateFormat('EEE').format(today).toUpperCase();
    final displayName = settings.userName.trim();
    final initial = displayName.isNotEmpty
        ? displayName[0].toUpperCase()
        : 'I';

    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: RefreshIndicator(
          color: AppColors.pastelTeal,
          backgroundColor: pal.card,
          strokeWidth: 2.4,
          onRefresh: () async {
            await Future.wait([
              taskProvider.loadTasks(),
              chatProvider.refreshConversations(),
            ]);
          },
          child: EdgeFadeOverlay(
            bgColor: pal.bg,
            child: CustomScrollView(
              key: const PageStorageKey<String>('home_scroll'),
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              slivers: [
                SliverAppBar(
                  expandedHeight: 148,
                  toolbarHeight: 0,
                  floating: false,
                  pinned: false,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  backgroundColor: Colors.transparent,
                  surfaceTintColor: Colors.transparent,
                  automaticallyImplyLeading: false,
                  flexibleSpace: FlexibleSpaceBar(
                    collapseMode: CollapseMode.parallax,
                    background: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  displayName.isNotEmpty
                                      ? 'Hello, $displayName!'
                                      : 'Hello!',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                    color: pal.textSecondary,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    Flexible(
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          bigDateNum,
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            fontSize: 38,
                                            fontWeight: FontWeight.w700,
                                            color: pal.textPrimary,
                                            letterSpacing: -1.0,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: AppColors.pastelYellow,
                                        borderRadius:
                                            BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        bigDayAbbr,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.blackPill,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Pressable(
                            onTap: () => onNavigateTab?.call(3),
                            borderRadius: BorderRadius.circular(28),
                            child: Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: AppColors.pastelTeal,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: pal.card, width: 2.5),
                              ),
                              child: Center(
                                child: Text(
                                  initial,
                                  style: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.blackPill,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 20),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      if (updater != null && updater.showHomeBanner) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: pal.tealTint,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: AppColors.pastelTeal),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.system_update_rounded,
                                    size: 18,
                                    color: pal.textPrimary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Iky ${updater.latestRelease?.version ?? ''} is available',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(),
                                    tooltip: 'Dismiss',
                                    icon: Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                      color: pal.textSecondary,
                                    ),
                                    onPressed: updater.dismissHomeBanner,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  FilledButton.tonal(
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        IkyRoute.push(
                                          context,
                                          const UpdatesAboutScreen(),
                                        ),
                                      );
                                    },
                                    child: const Text('Update'),
                                  ),
                                  TextButton(
                                    onPressed: updater.remindMeLater,
                                    child: const Text('Remind me later'),
                                  ),
                                  TextButton(
                                    onPressed: updater.skipThisVersion,
                                    child: const Text('Skip'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],

                if (!settings.emailConnected) ...[
                  const SizedBox(height: 12),
                  Pressable(
                    onTap: () => onNavigateTab?.call(3),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: pal.yellowTint,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: pal.border),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.mail_outline_rounded,
                              size: 18, color: pal.textPrimary),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Link your email for inbox updates & drafts',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: pal.textPrimary,
                              ),
                            ),
                          ),
                          Icon(Icons.chevron_right_rounded,
                              size: 18, color: pal.textSecondary),
                        ],
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 16),

                // Assistant Orb + Briefing Card
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: pal.card,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: pal.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          VoiceOrbWidget(
                            isListening: voiceService.isListening,
                            isSpeaking: voiceService.isSpeaking,
                            size: 40,
                            showLabel: false,
                            showIdleOrb: true,
                            onTap: () => _toggleBriefing(context),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Daily Briefing',
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: pal.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  voiceService.isSpeaking
                                      ? 'Speaking as ${voiceService.selectedVoiceProfile.name}...'
                                      : 'Mail, schedule & top reminders aloud',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: pal.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Pressable(
                              onTap: () => _toggleBriefing(context),
                              borderRadius: BorderRadius.circular(28),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 13),
                                decoration: BoxDecoration(
                                  color: pal.pillBg,
                                  borderRadius: BorderRadius.circular(28),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      voiceService.isSpeaking
                                          ? Icons.stop_rounded
                                          : Icons.play_arrow_rounded,
                                      size: 20,
                                      color: pal.pillFg,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          voiceService.isSpeaking
                                              ? 'Stop'
                                              : 'Play Briefing',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            color: pal.pillFg,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Pressable(
                            onTap: () => _triggerQuickChat(
                              context,
                              'What are my tasks?',
                            ),
                            borderRadius: BorderRadius.circular(26),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 13),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                borderRadius: BorderRadius.circular(26),
                                border: Border.all(
                                  color: AppColors.pastelTeal
                                      .withValues(alpha: 0.45),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.chat_bubble_outline_rounded,
                                      size: 17, color: pal.textPrimary),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Ask Iky',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                      color: pal.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 22),

                // Quick Actions 2x2 Grid (full crisp labels, zero truncation)
                Text(
                  'Quick Actions',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.75,
                  children: [
                    _QuickActionTile(
                      icon: Icons.mail_outline_rounded,
                      label: 'Check emails',
                      bgColor: pal.yellowTint,
                      onTap: () => _triggerQuickChat(
                          context, 'Summarize my unread emails'),
                    ),
                    _QuickActionTile(
                      icon: Icons.calendar_today_rounded,
                      label: "Today's plan",
                      bgColor: pal.tealTint,
                      onTap: () => _triggerQuickChat(
                          context, "Today's schedule"),
                    ),
                    _QuickActionTile(
                      icon: Icons.add_task_rounded,
                      label: 'New task',
                      bgColor: pal.purpleTint,
                      onTap: () =>
                          onNavigateTab?.call(2, openCreateTask: true),
                    ),
                    _QuickActionTile(
                      icon: Icons.check_circle_outline_rounded,
                      label: 'My routines',
                      bgColor: pal.coralTint,
                      onTap: () {
                        taskProvider.setSegment('routines');
                        onNavigateTab?.call(2);
                      },
                    ),
                  ],
                ),

                const SizedBox(height: 20),

                // Single unified "Today" card (to-dos, calendar events, and routines)
                _buildTodayCard(context, pal, taskProvider, settings),

                const SizedBox(height: 24),

                // Recent Chats
                Text(
                  'Recent Activity',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                if (chatProvider.conversations.isEmpty)
                  ActivityCard(
                    title: 'Ready when you are',
                    subtitle: 'Start a conversation with Iky anytime',
                    time: 'Now',
                    icon: Icons.chat_bubble_outline_rounded,
                    iconBg: pal.tealTint,
                    onTap: () => onNavigateTab?.call(1),
                  )
                else
                  ...chatProvider.conversations.take(3).indexed.map(
                        (entry) {
                          final idx = entry.$1;
                          final conv = entry.$2;
                          final lastUser = (conv.lastUserMessage ?? '').trim();
                          final lastReply =
                              (conv.lastAssistantMessage ?? conv.lastMessage ?? '')
                                  .trim();
                          final exchangeTitle = lastUser.isNotEmpty
                              ? _stripMarkdown(lastUser)
                              : _stripMarkdown(conv.title);
                          final exchangeSubtitle = lastReply.isNotEmpty
                              ? _stripMarkdown(lastReply)
                              : '${conv.messageCount} messages';
                          return StaggeredOnce(
                            key: ValueKey<String>('home_act_${conv.id}'),
                            index: idx,
                            child: ActivityCard(
                              title: exchangeTitle,
                              subtitle: exchangeSubtitle,
                              time: TimeFormatter.formatDateTimeTime(
                                conv.updatedAt,
                                use24Hour: settings.use24HourFormat,
                              ),
                              icon: Icons.chat_bubble_outline_rounded,
                              iconBg: pal.yellowTint,
                              onTap: () async {
                                await chatProvider.selectConversation(conv.id);
                                onNavigateTab?.call(1);
                              },
                            ),
                          );
                        },
                      ),
                    ]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTodayCard(
    BuildContext context,
    IkyPalette pal,
    TaskProvider taskProvider,
    SettingsProvider settings,
  ) {
    final todayTodos = taskProvider.todayTodos;
    final upcomingTodos = taskProvider.upcomingTodos;
    final routines = taskProvider.todayTasks;
    final events = taskProvider.todayCalendarEvents;
    final use24 = settings.use24HourFormat;
    final showTodos =
        todayTodos.isNotEmpty ? todayTodos : upcomingTodos.take(3).toList();
    final todoHeading = todayTodos.isNotEmpty
        ? 'Today (${todayTodos.length})'
        : (upcomingTodos.isNotEmpty
            ? 'Upcoming (${upcomingTodos.length})'
            : 'To-dos');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: pal.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Today',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () {
                  taskProvider.setSegment(
                    showTodos.isEmpty && routines.isNotEmpty
                        ? 'routines'
                        : 'todo',
                  );
                  onNavigateTab?.call(2);
                },
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  'View all →',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: pal.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          if (showTodos.isEmpty && routines.isEmpty && events.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Nothing on today\'s plate. Tap "New task" or ask Iky to add a to-do.',
                    style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await taskProvider.addDailyBriefingRoutine(
                        time: settings.briefingTime,
                      );
                    },
                    icon: const Icon(Icons.wb_sunny_outlined, size: 17),
                    label: const Text('Add a daily briefing'),
                  ),
                ],
              ),
            )
          else ...[
            if (showTodos.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                todoHeading,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: pal.textTertiary,
                ),
              ),
              const SizedBox(height: 6),
              ...showTodos.take(4).map((todo) {
                final d = todo.dueDateParsed;
                final now = DateTime.now();
                final todayNorm = DateTime(now.year, now.month, now.day);
                final tomNorm = todayNorm.add(const Duration(days: 1));
                String? meta;
                if (d != null) {
                  if (d == todayNorm) {
                    meta = 'Today';
                  } else if (d == tomNorm) {
                    meta = 'Tomorrow';
                  } else {
                    meta = DateFormat('MMM d').format(d);
                  }
                  if (todo.dueTime != null && todo.dueTime!.isNotEmpty) {
                    meta =
                        '$meta • ${TimeFormatter.formatHhMm(todo.dueTime!, use24Hour: use24)}';
                  }
                }
                return InkWell(
                  onTap: () => taskProvider.toggleTodoDone(todo.id),
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Icon(
                          todo.done
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded,
                          size: 19,
                          color: todo.done
                              ? AppColors.statusActive
                              : pal.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            todo.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                        if (meta != null)
                          Text(
                            meta,
                            style: TextStyle(
                              fontSize: 12,
                              color: pal.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              }),
            ],
            if (events.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Calendar',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: pal.textTertiary,
                ),
              ),
              const SizedBox(height: 4),
              ...events.take(3).map(
                    (e) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Icon(Icons.event_rounded,
                              size: 16, color: AppColors.pastelTeal),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              (e['title'] ?? 'Event').toString(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: pal.textPrimary,
                              ),
                            ),
                          ),
                          Text(
                            TimeFormatter.formatEmbeddedTimes(
                              (e['start_time'] ?? '').toString(),
                              use24Hour: use24,
                            ),
                            style: TextStyle(
                              fontSize: 12,
                              color: pal.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
            ],
            if (routines.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Routines',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: pal.textTertiary,
                ),
              ),
              const SizedBox(height: 4),
              ...routines.take(3).map(
                    (r) => InkWell(
                      onTap: () {
                        taskProvider.setSegment('routines');
                        onNavigateTab?.call(2);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(Icons.alarm_rounded,
                                size: 16, color: pal.textSecondary),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                r.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: pal.textPrimary,
                                ),
                              ),
                            ),
                            Text(
                              r.timeOfDay != null && r.timeOfDay!.isNotEmpty
                                  ? TimeFormatter.formatHhMm(
                                      r.timeOfDay!,
                                      use24Hour: use24,
                                    )
                                  : 'Daily',
                              style: TextStyle(
                                fontSize: 12,
                                color: pal.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
            ],
          ],
        ],
      ),
    );
  }
}

class _QuickActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color bgColor;
  final VoidCallback onTap;

  const _QuickActionTile({
    required this.icon,
    required this.label,
    required this.bgColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    return Pressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: pal.border),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: pal.card,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 17, color: pal.textPrimary),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
