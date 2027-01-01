import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/briefing.dart';
import '../providers/chat_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/app_updater_service.dart';
import '../services/briefing_service.dart';
import '../services/voice_service.dart';
import '../theme/app_colors.dart';
import '../utils/performance_tracker.dart';
import '../utils/time_formatter.dart';
import '../widgets/activity_card.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import '../widgets/reminder_action_sheets.dart';
import '../widgets/voice_orb_widget.dart';
import 'iky_live_screen.dart';
import 'settings_sub_screens.dart';

class HomeScreen extends StatelessWidget {
  final Function(int tabIndex, {bool openCreateTask})? onNavigateTab;
  final GlobalKey<ScaffoldMessengerState>? messengerKey;

  const HomeScreen({super.key, this.onNavigateTab, this.messengerKey});

  Widget _buildEveningWrapUpCard(BuildContext context, IkyPalette pal) {
    final tp = context.watch<TaskProvider>();
    final now = (tp.nowOverride ?? DateTime.now()).toLocal();
    if (now.hour < 20) return const SizedBox.shrink();

    bool sameDay(DateTime dt) {
      final local = dt.toLocal();
      return local.year == now.year &&
          local.month == now.month &&
          local.day == now.day;
    }

    final completedTodoTitles = tp.todos
        .where((t) => t.done && t.completedAt != null && sameDay(t.completedAt!))
        .map((t) => t.title)
        .toList();
    final completedTaskTitles = tp.tasks
        .where((t) =>
            t.isCompleted && t.completedAt != null && sameDay(t.completedAt!))
        .map((t) => t.title)
        .toList();
    final completedTitles = [...completedTodoTitles, ...completedTaskTitles];

    final pendingTodoTitles = tp.todos
        .where((t) => !t.done && (t.isOverdue(now) || t.isDueOn(now)))
        .map((t) => t.title)
        .toList();
    final pendingReminderTitles = tp.reminders
        .where((r) {
          final done = r['is_completed'] == true || r['is_completed'] == 1;
          if (done) return false;
          if (TimeFormatter.isReminderOverdue(r, now: now)) return true;
          final due = TimeFormatter.parseReminderDue(
            (r['due_date'] ?? '').toString(),
            now: now,
          );
          return due != null && sameDay(due);
        })
        .map((r) => (r['title'] ?? 'Reminder').toString())
        .toList();
    final pendingTitles = [...pendingTodoTitles, ...pendingReminderTitles];

    final doneCount = completedTitles.length;
    final pendingCount = pendingTitles.length;

    return Padding(
      key: const ValueKey<String>('evening_wrap_up_card'),
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: pal.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: pal.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: pal.purpleTint,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.nights_stay_outlined,
                    size: 18,
                    color: pal.textPrimary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Evening Wrap-Up',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => onNavigateTab?.call(2),
                  child: const Text('Tasks'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Done today: $doneCount (to-dos & tasks)',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: pal.textPrimary,
              ),
            ),
            if (completedTitles.isNotEmpty) ...[
              const SizedBox(height: 4),
              ...completedTitles.take(3).map(
                    (title) => Text(
                      '• $title',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
                    ),
                  ),
            ],
            const SizedBox(height: 10),
            Text(
              'Still pending: $pendingCount',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: pendingCount > 0 ? AppColors.danger : pal.textPrimary,
              ),
            ),
            if (pendingTitles.isNotEmpty) ...[
              const SizedBox(height: 4),
              ...pendingTitles.take(3).map(
                    (title) => Text(
                      '• $title',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
                    ),
                  ),
            ] else
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'All clear for tonight.',
                  style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _triggerQuickChat(BuildContext context, String prompt) {
    final chatProvider = context.read<ChatProvider>();
    onNavigateTab?.call(1);
    chatProvider.sendMessage(prompt);
  }

  Future<void> _openBriefingSheet(BuildContext context) async {
    final pal = IkyPalette.of(context);
    final briefingService = context.read<BriefingService>();
    final settings = context.read<SettingsProvider>();
    final voiceService = context.read<VoiceService>();
    var briefingFuture = briefingService.buildTodayBriefing(
      userName: settings.userName,
      spokenName: settings.spokenName,
    );

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.74,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          builder: (_, scrollCtrl) => FutureBuilder<MorningBriefing>(
            future: briefingFuture,
            builder: (ctx, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: pal.border,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(height: 28),
                      const CircularProgressIndicator(strokeWidth: 2.2),
                      const SizedBox(height: 14),
                      Text(
                        'Preparing your briefing...',
                        style: TextStyle(color: pal.textSecondary),
                      ),
                    ],
                  ),
                );
              }
              if (snap.hasError || !snap.hasData) {
                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Could not load your briefing right now.',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () {
                              setSheetState(() {
                                briefingFuture =
                                    briefingService.buildTodayBriefing(
                                  userName: settings.userName,
                                  spokenName: settings.spokenName,
                                );
                              });
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Retry'),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () => Navigator.pop(sheetCtx),
                            child: const Text('Close'),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }
            final b = snap.data!;
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: pal.border,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Daily Briefing',
                              style: TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                              ),
                            ),
                            Text(
                              b.dateText,
                              style: TextStyle(
                                fontSize: 13,
                                color: pal.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => Navigator.pop(sheetCtx),
                        icon: Icon(
                          Icons.close_rounded,
                          color: pal.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _BriefingStatPill(
                        label:
                            '${b.scheduleItemsCount} ${b.scheduleItemsCount == 1 ? 'event' : 'events'}',
                        tint: pal.tealTint,
                        textColor: pal.textPrimary,
                      ),
                      _BriefingStatPill(
                        label:
                            '${b.unreadEmailsCount} ${b.unreadEmailsCount == 1 ? 'important email' : 'important emails'}',
                        tint: pal.yellowTint,
                        textColor: pal.textPrimary,
                      ),
                      _BriefingStatPill(
                        label:
                            '${b.remindersCount} ${b.remindersCount == 1 ? 'open item' : 'open items'}',
                        tint: pal.purpleTint,
                        textColor: pal.textPrimary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: ListView(
                      controller: scrollCtrl,
                      children: [
                        Text(
                          b.speechText,
                          style: TextStyle(
                            fontSize: 14.5,
                            height: 1.48,
                            color: pal.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 18),
                        if (b.items.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: pal.cardSubtle,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              'Nothing urgent right now — enjoy a calm day.',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: pal.textSecondary,
                              ),
                            ),
                          )
                        else
                          ...b.items.map((item) {
                            final (badge, tint) = switch (item.priority) {
                              'urgent' => ('Urgent', pal.coralTint),
                              'next' => ('Next', pal.tealTint),
                              'inbox' => ('Inbox', pal.yellowTint),
                              _ => ('Today', pal.purpleTint),
                            };
                            final icon = switch (item.category) {
                              'calendar' => Icons.event_rounded,
                              'email' => Icons.mail_outline_rounded,
                              'reminder' => Icons.notifications_none_rounded,
                              _ => Icons.check_circle_outline_rounded,
                            };
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: pal.cardSubtle,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: pal.border.withValues(alpha: 0.7),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      icon,
                                      size: 18,
                                      color: pal.textSecondary,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                              color: pal.textPrimary,
                                            ),
                                          ),
                                          if (item.time.trim().isNotEmpty)
                                            Text(
                                              item.time,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: pal.textSecondary,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tint,
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                      child: Text(
                                        badge,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: pal.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () {
                            if (voiceService.isSpeaking) {
                              unawaited(voiceService.stopSpeaking());
                            } else {
                              unawaited(voiceService.speak(b.speechText));
                            }
                          },
                          icon: const Icon(Icons.play_arrow_rounded, size: 19),
                          label: const Text('Listen'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(sheetCtx);
                            _triggerQuickChat(
                              context,
                              'Walk me through my priorities for today',
                            );
                          },
                          icon: const Icon(
                            Icons.auto_awesome_rounded,
                            size: 17,
                          ),
                          label: const Text('Prioritize'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
        ),
      ),
    );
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
    final displayName = context.select<SettingsProvider, String>(
      (s) => s.userName.trim(),
    );
    final emailConnected = context.select<SettingsProvider, bool>(
      (s) => s.emailConnected,
    );
    final use24Hour = context.select<SettingsProvider, bool>(
      (s) => s.use24HourFormat,
    );
    final showHomeBanner = context.select<AppUpdaterService?, bool>(
      (u) => u?.showHomeBanner ?? false,
    );
    final today = DateTime.now();
    final bigDateNum = DateFormat('dd.MM').format(today);
    final bigDayAbbr = DateFormat('EEE').format(today).toUpperCase();
    final initial = displayName.isNotEmpty
        ? displayName[0].toUpperCase()
        : 'I';

    return ScaffoldMessenger(
      key: messengerKey,
      child: Builder(
        builder: (homeCtx) => Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: RefreshIndicator(
          color: AppColors.pastelTeal,
          backgroundColor: pal.card,
          strokeWidth: 2.4,
          onRefresh: () async {
            await Future.wait([
              context.read<TaskProvider>().loadTasks(),
              context.read<ChatProvider>().refreshConversations(),
            ]);
          },
          child: EdgeFadeOverlay(
            bgColor: pal.bg,
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n is ScrollUpdateNotification) {
                  PerformanceTracker.instance.setInteraction(
                    'scroll',
                    ttl: const Duration(milliseconds: 250),
                  );
                }
                return false;
              },
              child: CustomScrollView(
                key: const PageStorageKey<String>('home_scroll'),
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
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
                                      borderRadius: BorderRadius.circular(12),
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
                              border: Border.all(color: pal.card, width: 2.5),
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
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 20),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      if (showHomeBanner)
                        Builder(
                          builder: (context) {
                            final updater = context.watch<AppUpdaterService?>();
                            if (updater == null || !updater.showHomeBanner) {
                              return const SizedBox.shrink();
                            }
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: pal.tealTint,
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                      color: AppColors.pastelTeal),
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
                                          padding: const EdgeInsets.all(10),
                                          constraints: const BoxConstraints(
                                            minWidth: 48,
                                            minHeight: 48,
                                          ),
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
                            );
                          },
                        ),

                if (!emailConnected) ...[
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

                // Assistant Orb + Briefing Card (isolated rebuild scope via Builder/select)
                Builder(
                  builder: (context) {
                    final voiceIsListening = context.select<VoiceService, bool>(
                      (v) => v.isListening,
                    );
                    final voiceIsSpeaking = context.select<VoiceService, bool>(
                      (v) => v.isSpeaking,
                    );
                    final voiceSoundLevel =
                        context.select<VoiceService, double>(
                      (v) => v.soundLevel,
                    );
                    final voiceName = context.select<VoiceService, String>(
                      (v) => v.selectedVoiceProfile.name,
                    );
                    return Container(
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
                                heroTag: 'iky_live_orb_hero',
                                isListening: voiceIsListening,
                                isSpeaking: voiceIsSpeaking,
                                soundLevel: voiceSoundLevel,
                                size: 34,
                                showLabel: false,
                                showIdleOrb: true,
                                onTap: () {
                                  Navigator.of(context).push(
                                    IkyRoute.push(
                                        context, const IkyLiveScreen()),
                                  );
                                },
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Pressable(
                                  onTap: () => _openBriefingSheet(context),
                                  borderRadius: BorderRadius.circular(14),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 2,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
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
                                          voiceIsSpeaking
                                              ? 'Speaking as $voiceName...'
                                              : 'Mail, schedule & priorities',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: pal.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Open written briefing',
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                                onPressed: () => _openBriefingSheet(context),
                                icon: Icon(
                                  Icons.chevron_right_rounded,
                                  color: pal.textSecondary,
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
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          voiceIsSpeaking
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
                                              voiceIsSpeaking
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
                                onTap: () {
                                  Navigator.of(context).push(
                                    IkyRoute.push(
                                        context, const IkyLiveScreen()),
                                  );
                                },
                                borderRadius: BorderRadius.circular(26),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 13),
                                  decoration: BoxDecoration(
                                    color: pal.lavenderTint,
                                    borderRadius: BorderRadius.circular(26),
                                    border: Border.all(
                                      color: AppColors.pastelPurple
                                          .withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.graphic_eq_rounded,
                                          size: 17, color: pal.textPrimary),
                                      const SizedBox(width: 6),
                                      Text(
                                        'Iky Live',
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
                    );
                  },
                ),

                // Gentle, zero-cost on-device proactive suggestion strip
                Builder(
                  builder: (context) {
                    final overdueCount = context.select<TaskProvider, int>(
                      (tp) {
                        final now = DateTime.now();
                        final todayIso = DateFormat('yyyy-MM-dd').format(now);
                        return tp.todos
                            .where(
                              (t) =>
                                  !t.done &&
                                  t.dueDate != null &&
                                  t.dueDate!.compareTo(todayIso) < 0,
                            )
                            .length;
                      },
                    );
                    final dueTodayCount = context.select<TaskProvider, int>(
                      (tp) {
                        final todayIso =
                            DateFormat('yyyy-MM-dd').format(DateTime.now());
                        return tp.todos
                            .where((t) => !t.done && t.dueDate == todayIso)
                            .length;
                      },
                    );
                    final hour = DateTime.now().hour;
                    String? nudgeText;
                    String? nudgePrompt;
                    IconData nudgeIcon = Icons.auto_awesome_rounded;
                    Color nudgeTint = pal.tealTint;

                    if (overdueCount > 0) {
                      nudgeText = overdueCount == 1
                          ? '1 overdue to-do — want to reschedule or knock it out?'
                          : '$overdueCount overdue to-dos — want help prioritizing them?';
                      nudgePrompt =
                          'Show my overdue to-dos and suggest what to tackle first';
                      nudgeIcon = Icons.schedule_rounded;
                      nudgeTint = pal.coralTint;
                    } else if (dueTodayCount >= 3) {
                      nudgeText =
                          '$dueTodayCount to-dos today — want a focused order of attack?';
                      nudgePrompt =
                          'Help me prioritize my to-dos and schedule for today';
                      nudgeIcon = Icons.lightbulb_outline_rounded;
                      nudgeTint = pal.purpleTint;
                    } else if (hour >= 6 && hour < 11 && dueTodayCount > 0) {
                      nudgeText =
                          'Good morning — $dueTodayCount ${dueTodayCount == 1 ? 'item' : 'items'} queued for today.';
                      nudgePrompt = 'Give me a concise morning briefing for today';
                      nudgeIcon = Icons.wb_sunny_outlined;
                      nudgeTint = pal.yellowTint;
                    }

                    if (nudgeText == null) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Pressable(
                        onTap: () => _triggerQuickChat(context, nudgePrompt!),
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: nudgeTint,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: pal.border.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(nudgeIcon, size: 18, color: pal.textPrimary),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  nudgeText,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: pal.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                Icons.arrow_forward_rounded,
                                size: 17,
                                color: pal.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),

                // Evening wrap-up card (local time >= 8:00 PM; zero notifications/jobs)
                Builder(
                  builder: (context) => _buildEveningWrapUpCard(context, pal),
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
                        context.read<TaskProvider>().setSegment('routines');
                        onNavigateTab?.call(2);
                      },
                    ),
                  ],
                ),

                const SizedBox(height: 20),

                // Single unified "Today" card (isolated TaskProvider slice)
                Builder(
                  builder: (context) {
                    final taskProvider = context.watch<TaskProvider>();
                    final settings = context.read<SettingsProvider>();
                    return _buildTodayCard(context, pal, taskProvider, settings);
                  },
                ),

                const SizedBox(height: 24),

                // Recent Chats (isolated ChatProvider + dismissedRecentIds slices)
                Builder(
                  builder: (context) {
                    final allConvs =
                        context.select<ChatProvider, List<dynamic>>(
                      (c) => c.conversations,
                    );
                    final dismissedIds =
                        context.select<SettingsProvider, Set<String>>(
                      (s) => s.dismissedRecentIds,
                    );
                    final visibleConvs = allConvs
                        .where((c) =>
                            (c.messageCount as int) > 0 &&
                            !dismissedIds.contains(c.id.toString()))
                        .toList();

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                'Recent Activity',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: pal.textPrimary,
                                ),
                              ),
                            ),
                            if (visibleConvs.isNotEmpty)
                              TextButton(
                                onPressed: () {
                                  final ids = visibleConvs
                                      .map((c) => c.id.toString())
                                      .toList();
                                  final settings =
                                      context.read<SettingsProvider>();
                                  unawaited(
                                    settings.dismissAllRecentConversations(ids),
                                  );
                                  ScaffoldMessenger.of(homeCtx)
                                    ..hideCurrentSnackBar()
                                    ..showSnackBar(
                                      SnackBar(
                                        content: const Text(
                                          'Cleared Recent Activity',
                                        ),
                                        duration: const Duration(seconds: 4),
                                        action: SnackBarAction(
                                          label: 'Undo',
                                          onPressed: () {
                                            for (final id in ids) {
                                              unawaited(
                                                settings
                                                    .restoreRecentConversation(
                                                  id,
                                                ),
                                              );
                                            }
                                          },
                                        ),
                                      ),
                                    );
                                },
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                child: Text(
                                  'Clear',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: pal.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (visibleConvs.isEmpty)
                          ActivityCard(
                            title: 'Ready when you are',
                            subtitle: 'Start a conversation with Iky anytime',
                            time: 'Now',
                            icon: Icons.chat_bubble_outline_rounded,
                            iconBg: pal.tealTint,
                            onTap: () => onNavigateTab?.call(1),
                          )
                        else
                          ...visibleConvs.take(3).indexed.map(
                            (entry) {
                              final idx = entry.$1;
                              final conv = entry.$2;
                              final convId = conv.id.toString();
                              final lastUser =
                                  (conv.lastUserMessage ?? '').toString().trim();
                              final lastReply = (conv.lastAssistantMessage ??
                                      conv.lastMessage ??
                                      '')
                                  .toString()
                                  .trim();
                              final exchangeTitle = lastUser.isNotEmpty
                                  ? _stripMarkdown(lastUser)
                                  : _stripMarkdown(conv.title.toString());
                              final exchangeSubtitle = lastReply.isNotEmpty
                                  ? _stripMarkdown(lastReply)
                                  : '${conv.messageCount} messages';
                              final timeText =
                                  TimeFormatter.formatFriendlyDateTime(
                                (conv.updatedAt as DateTime).toIso8601String(),
                                use24Hour: use24Hour,
                              );

                              void hideFromRecent() {
                                final settings =
                                    context.read<SettingsProvider>();
                                unawaited(
                                  settings.dismissRecentConversation(convId),
                                );
                                ScaffoldMessenger.of(homeCtx)
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(
                                    SnackBar(
                                      content: const Text(
                                        'Removed from Recent Activity',
                                      ),
                                      duration: const Duration(seconds: 4),
                                      action: SnackBarAction(
                                        label: 'Undo',
                                        onPressed: () {
                                          unawaited(
                                            settings.restoreRecentConversation(
                                              convId,
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                              }

                              Future<void> confirmPermanentDelete() async {
                                final ok = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    backgroundColor: pal.card,
                                    title: const Text('Delete this chat?'),
                                    content: const Text(
                                      'This permanently deletes the conversation from your chat history.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, false),
                                        child: const Text('Cancel'),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, true),
                                        child: const Text(
                                          'Delete',
                                          style: TextStyle(
                                            color: AppColors.danger,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                                if (ok == true && context.mounted) {
                                  await context
                                      .read<ChatProvider>()
                                      .deleteConversation(convId);
                                }
                              }

                              return StaggeredOnce(
                                key: ValueKey<String>('home_act_$convId'),
                                index: idx,
                                child: Dismissible(
                                  key: ValueKey<String>(
                                    'recent_dismiss_$convId',
                                  ),
                                  direction: DismissDirection.endToStart,
                                  background: Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    padding: const EdgeInsets.only(right: 20),
                                    alignment: Alignment.centerRight,
                                    decoration: BoxDecoration(
                                      color: pal.cardSubtle,
                                      borderRadius: BorderRadius.circular(22),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.visibility_off_outlined,
                                          size: 18,
                                          color: pal.textSecondary,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          'Remove',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                            color: pal.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  onDismissed: (_) => hideFromRecent(),
                                  child: Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    decoration: BoxDecoration(
                                      color: pal.card,
                                      borderRadius: BorderRadius.circular(22),
                                      border: Border.all(color: pal.border),
                                    ),
                                    child: Pressable(
                                      borderRadius: BorderRadius.circular(22),
                                      onTap: () async {
                                        await context
                                            .read<ChatProvider>()
                                            .selectConversation(convId);
                                        onNavigateTab?.call(1);
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          14,
                                          12,
                                          8,
                                          12,
                                        ),
                                        child: Row(
                                          children: [
                                            Container(
                                              width: 40,
                                              height: 40,
                                              decoration: BoxDecoration(
                                                color: pal.yellowTint,
                                                shape: BoxShape.circle,
                                              ),
                                              child: Icon(
                                                Icons.chat_bubble_outline_rounded,
                                                size: 18,
                                                color: pal.textPrimary,
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    exchangeTitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 14.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: pal.textPrimary,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 3),
                                                  Text(
                                                    exchangeSubtitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      color: pal.textSecondary,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  timeText,
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    color: pal.textTertiary,
                                                  ),
                                                ),
                                                PopupMenuButton<String>(
                                                  key: ValueKey<String>(
                                                    'recent_menu_$convId',
                                                  ),
                                                  tooltip: 'Recent actions',
                                                  padding: EdgeInsets.zero,
                                                  constraints:
                                                      const BoxConstraints(
                                                    minWidth: 48,
                                                    minHeight: 48,
                                                  ),
                                                  icon: Icon(
                                                    Icons.more_horiz_rounded,
                                                    size: 19,
                                                    color: pal.textSecondary,
                                                  ),
                                                  color: pal.card,
                                                  onSelected: (choice) {
                                                    if (choice == 'remove') {
                                                      hideFromRecent();
                                                    } else if (choice ==
                                                        'delete') {
                                                      unawaited(
                                                        confirmPermanentDelete(),
                                                      );
                                                    }
                                                  },
                                                  itemBuilder: (ctx) => [
                                                    const PopupMenuItem<String>(
                                                      value: 'remove',
                                                      child: Text(
                                                        'Remove from recent',
                                                      ),
                                                    ),
                                                    const PopupMenuItem<String>(
                                                      value: 'delete',
                                                      child: Text(
                                                        'Delete chat',
                                                        style: TextStyle(
                                                          color:
                                                              AppColors.danger,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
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
    final now = (taskProvider.nowOverride ?? DateTime.now()).toLocal();
    final overdueTodos = taskProvider.overdueTodos;
    final overdueReminders = taskProvider.reminders
        .where((r) => TimeFormatter.isReminderOverdue(r, now: now))
        .toList();
    final todayTodos = taskProvider.todayTodos
        .where((t) => !t.isOverdue(now))
        .toList();
    final upcomingTodos = taskProvider.upcomingTodos;
    final routines = taskProvider.todayTasks;
    final events = taskProvider.todayCalendarEvents;
    final nextEvent = taskProvider.nextUpcomingEventToday;
    final overdueTotal = overdueTodos.length + overdueReminders.length;
    final importantMailCount = taskProvider.importantUnreadMailCount;
    final use24 = settings.use24HourFormat;
    final showTodos = overdueTodos.isNotEmpty || todayTodos.isNotEmpty
        ? [...overdueTodos, ...todayTodos]
        : upcomingTodos.take(3).toList();
    final todoHeading = overdueTodos.isNotEmpty && todayTodos.isEmpty
        ? 'Overdue (${overdueTodos.length})'
        : (overdueTodos.isNotEmpty
            ? 'Overdue (${overdueTodos.length}) & Today (${todayTodos.length})'
            : (todayTodos.isNotEmpty
                ? 'Today (${todayTodos.length})'
                : (upcomingTodos.isNotEmpty
                    ? 'Upcoming (${upcomingTodos.length})'
                    : 'To-dos')));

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
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'View all',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: pal.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 16,
                      color: pal.textSecondary,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _BriefingStatPill(
                label: nextEvent != null
                    ? 'Next: ${(nextEvent['title'] ?? 'Event').toString()}${((nextEvent['start_time'] ?? '').toString().trim().isNotEmpty) ? ', ${TimeFormatter.formatEmbeddedTimes((nextEvent['start_time'] ?? '').toString(), use24Hour: use24)}' : ''}'
                    : 'No upcoming events',
                tint: pal.tealTint,
                textColor: pal.textPrimary,
              ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () {
                  taskProvider.setSegment(
                    overdueReminders.isNotEmpty ? 'reminders' : 'todo',
                  );
                  onNavigateTab?.call(2);
                },
                child: _BriefingStatPill(
                  label: '$overdueTotal overdue',
                  tint: overdueTotal > 0 ? pal.coralTint : pal.cardSubtle,
                  textColor: overdueTotal > 0
                      ? AppColors.danger
                      : pal.textSecondary,
                ),
              ),
              if (importantMailCount != null)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => _triggerQuickChat(
                    context,
                    'Summarize my unread emails',
                  ),
                  child: _BriefingStatPill(
                    label:
                        '$importantMailCount important ${importantMailCount == 1 ? 'email' : 'emails'}',
                    tint: importantMailCount > 0
                        ? pal.yellowTint
                        : pal.cardSubtle,
                    textColor: pal.textPrimary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (showTodos.isEmpty &&
              overdueReminders.isEmpty &&
              routines.isEmpty &&
              events.isEmpty)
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
            if (overdueReminders.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Overdue reminders (${overdueReminders.length})',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.danger,
                ),
              ),
              const SizedBox(height: 4),
              ...overdueReminders.take(3).map(
                    (rem) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: pal.coralTint.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: AppColors.danger.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            InkWell(
                              onTap: () {
                                taskProvider.setSegment('reminders');
                                onNavigateTab?.call(2);
                              },
                              borderRadius: BorderRadius.circular(8),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.notifications_active_outlined,
                                    size: 17,
                                    color: AppColors.danger,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      (rem['title'] ?? 'Reminder').toString(),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    TimeFormatter.formatReminderDue(
                                      rem,
                                      now: now,
                                      use24Hour: use24,
                                    ),
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.danger,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                CompactActionChip(
                                  icon: Icons.check_rounded,
                                  label: 'Done',
                                  color: AppColors.statusActive,
                                  onTap: () => handleOverdueReminderAction(
                                    context,
                                    action: 'done',
                                    reminder: rem,
                                    messengerOverride:
                                        ScaffoldMessenger.maybeOf(context),
                                  ),
                                ),
                                CompactActionChip(
                                  icon: Icons.snooze_rounded,
                                  label: 'Snooze',
                                  onTap: () => handleOverdueReminderAction(
                                    context,
                                    action: 'snooze',
                                    reminder: rem,
                                    messengerOverride:
                                        ScaffoldMessenger.maybeOf(context),
                                  ),
                                ),
                                CompactActionChip(
                                  icon: Icons.schedule_rounded,
                                  label: 'Reschedule',
                                  onTap: () => handleOverdueReminderAction(
                                    context,
                                    action: 'reschedule',
                                    reminder: rem,
                                    messengerOverride:
                                        ScaffoldMessenger.maybeOf(context),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
            ],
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
                final todayNorm = DateTime(now.year, now.month, now.day);
                final tomNorm = todayNorm.add(const Duration(days: 1));
                final isOverdue = todo.isOverdue(now);
                String? meta;
                if (d != null) {
                  if (isOverdue) {
                    meta = 'Overdue (${DateFormat('MMM d').format(d)})';
                  } else if (d == todayNorm) {
                    meta = 'Today';
                  } else if (d == tomNorm) {
                    meta = 'Tomorrow';
                  } else {
                    meta = DateFormat('MMM d').format(d);
                  }
                  if (todo.dueTime != null && todo.dueTime!.isNotEmpty) {
                    meta =
                        '$meta, ${TimeFormatter.formatHhMm(todo.dueTime!, use24Hour: use24)}';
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
                              : (isOverdue
                                  ? AppColors.danger
                                  : pal.textSecondary),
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
                              fontWeight: isOverdue
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: isOverdue
                                  ? AppColors.danger
                                  : pal.textSecondary,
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

class _BriefingStatPill extends StatelessWidget {
  final String label;
  final Color tint;
  final Color textColor;

  const _BriefingStatPill({
    required this.label,
    required this.tint,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
    );
  }
}
