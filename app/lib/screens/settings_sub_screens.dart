import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'iky_live_screen.dart';
import '../widgets/iky_intro_overlay.dart';

import '../providers/chat_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/alarm_audio_service.dart';
import '../services/app_updater_service.dart';
import '../services/calendar_service.dart';
import '../services/device_action_service.dart';
import '../services/diagnostic_log_service.dart';
import '../services/feedback_service.dart';
import '../services/gemini_agent_service.dart';
import '../services/local_db_service.dart';
import '../services/local_notification_service.dart';
import '../services/secret_store_service.dart';
import '../services/speed_check_service.dart';
import '../services/voice_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../utils/latency_tracker.dart';
import '../utils/performance_tracker.dart';
import '../utils/startup_trace.dart';
import '../utils/time_formatter.dart';
import '../widgets/api_key_setup_cards.dart';
import '../widgets/email_setup_card.dart';
import '../widgets/iky_logo.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import '../widgets/whats_new_sheet.dart';

Widget settingsSectionTitle(IkyPalette pal, String text) {
  return Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8),
    child: Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.0,
        color: pal.textSecondary,
      ),
    ),
  );
}

Widget settingsCard(IkyPalette pal, {required Widget child}) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: pal.card,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: pal.border),
    ),
    child: child,
  );
}

void showDiagnosticLogSheet(BuildContext context, IkyPalette pal) {
  final db = context.read<LocalDbService?>();
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: pal.bg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) => DefaultTabController(
      length: 8,
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.72,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Diagnostic & Task Audit',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: pal.textPrimary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      await DiagnosticLogService.instance.clear();
                      if (ctx.mounted) (ctx as Element).markNeedsBuild();
                    },
                    child: const Text('Clear log'),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            TabBar(
              isScrollable: true,
              labelColor: pal.textPrimary,
              unselectedLabelColor: pal.textSecondary,
              indicatorColor: AppColors.pastelTeal,
              tabs: const [
                Tab(text: 'Diagnostics'),
                Tab(text: 'Task History'),
                Tab(text: 'Startup report'),
                Tab(text: 'Scheduled alarms'),
                Tab(text: 'Fire log'),
                Tab(text: 'Latency report'),
                Tab(text: 'Performance'),
                Tab(text: 'Update check'),
              ],
            ),
            Divider(height: 1, color: pal.border),
            Expanded(
              child: TabBarView(
                children: [
                  AnimatedBuilder(
                    animation: DiagnosticLogService.instance,
                    builder: (_, __) {
                      final items = DiagnosticLogService.instance.entries;
                      if (items.isEmpty) {
                        return Center(
                          child: Text(
                            'No recent log events recorded.',
                            style: TextStyle(color: pal.textSecondary),
                          ),
                        );
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: items.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 12,
                          color: pal.border.withValues(alpha: 0.6),
                        ),
                        itemBuilder: (_, i) {
                          return SelectableText(
                            items[i].formatted,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: pal.textPrimary,
                            ),
                          );
                        },
                      );
                    },
                  ),
                  FutureBuilder<List<Map<String, dynamic>>>(
                    future: db?.listTaskAuditLogs(limit: 80) ??
                        Future.value(const <Map<String, dynamic>>[]),
                    builder: (_, snap) {
                      if (!snap.hasData) {
                        return const Center(
                            child: CircularProgressIndicator());
                      }
                      final rows = snap.data!;
                      if (rows.isEmpty) {
                        return Center(
                          child: Text(
                            'No task changes logged yet.',
                            style: TextStyle(color: pal.textSecondary),
                          ),
                        );
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: rows.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 12,
                          color: pal.border.withValues(alpha: 0.6),
                        ),
                        itemBuilder: (_, i) {
                          final r = rows[i];
                          final line =
                              '[${r['timestamp'] ?? ''}] ${r['action'] ?? ''} "${r['title'] ?? ''}" (${r['caller'] ?? ''}) ${r['reason'] ?? ''}';
                          return SelectableText(
                            line.trim(),
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: pal.textPrimary,
                            ),
                          );
                        },
                      );
                    },
                  ),
                  FutureBuilder<DataCountsSnapshot>(
                    future: db?.readDataSummaryCounts() ??
                        Future.value(const DataCountsSnapshot()),
                    builder: (_, snap) {
                      final upgradeCheck = db?.lastUpgradeCheck;
                      final summaryText = snap.hasData
                          ? snap.data!.toSummaryLine()
                          : 'Loading data summary...';
                      return AnimatedBuilder(
                        animation: StartupTrace.instance,
                        builder: (_, __) {
                          final lines = StartupTrace.instance.reportLines;
                          return ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: pal.cardSubtle,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: pal.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SelectableText(
                                      upgradeCheck?.summaryLine ??
                                          'Upgrade check: all data preserved',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: (upgradeCheck?.preserved ?? true)
                                            ? AppColors.statusActive
                                            : AppColors.statusPaused,
                                      ),
                                    ),
                                    if (upgradeCheck != null &&
                                        upgradeCheck.details.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      SelectableText(
                                        upgradeCheck.details,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: pal.textSecondary,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 6),
                                    SelectableText(
                                      'Data summary: $summaryText',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              if (lines.isEmpty)
                                Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Text(
                                      'No startup trace captured yet.',
                                      style: TextStyle(color: pal.textSecondary),
                                    ),
                                  ),
                                )
                              else
                                ...lines.map((line) => Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 4),
                                      child: SelectableText(
                                        line,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          height: 1.35,
                                          color: pal.textPrimary,
                                        ),
                                      ),
                                    )),
                            ],
                          );
                        },
                      );
                    },
                  ),
                  FutureBuilder<List<Map<String, dynamic>>>(
                    future: AlarmAudioService.getScheduledAlarmsSnapshot(),
                    builder: (_, snap) {
                      if (!snap.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final rows = snap.data!;
                      if (rows.isEmpty) {
                        return Center(
                          child: Text(
                            'No native alarms currently armed.',
                            style: TextStyle(color: pal.textSecondary),
                          ),
                        );
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: rows.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 10,
                          color: pal.border.withValues(alpha: 0.6),
                        ),
                        itemBuilder: (_, i) {
                          final r = rows[i];
                          final ms = (r['fire_at_ms'] as num?)?.toInt() ?? 0;
                          final at = ms > 0
                              ? DateTime.fromMillisecondsSinceEpoch(ms)
                                  .toLocal()
                                  .toString()
                              : 'unset';
                          return SelectableText(
                            '[alarm=${r['alarm_id']}] ${r['task_title']} (${r['mode']}, task=${r['task_id']}) -> $at',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: pal.textPrimary,
                            ),
                          );
                        },
                      );
                    },
                  ),
                  FutureBuilder<List<Map<String, dynamic>>>(
                    future: AlarmAudioService.getFireLogSnapshot(),
                    builder: (_, snap) {
                      if (!snap.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final rows = snap.data!;
                      if (rows.isEmpty) {
                        return Center(
                          child: Text(
                            'No reminder triggers recorded yet.',
                            style: TextStyle(color: pal.textSecondary),
                          ),
                        );
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: rows.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 10,
                          color: pal.border.withValues(alpha: 0.6),
                        ),
                        itemBuilder: (_, i) {
                          final r = rows[i];
                          final ms = (r['ts_ms'] as num?)?.toInt() ?? 0;
                          final ts = ms > 0
                              ? DateTime.fromMillisecondsSinceEpoch(ms)
                                  .toLocal()
                                  .toIso8601String()
                              : '';
                          return SelectableText(
                            '[$ts] id=${r['id']} src=${r['source']} trigger=${r['trigger']} — ${r['outcome']}',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: pal.textPrimary,
                            ),
                          );
                        },
                      );
                    },
                  ),
                  AnimatedBuilder(
                    animation: LatencyTracker.instance,
                    builder: (_, __) {
                      final traces = LatencyTracker.instance.traces;
                      if (traces.isEmpty) {
                        return Center(
                          child: Text(
                            'No reply latency traces recorded yet.',
                            style: TextStyle(color: pal.textSecondary),
                          ),
                        );
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: traces.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 10,
                          color: pal.border.withValues(alpha: 0.6),
                        ),
                        itemBuilder: (_, i) {
                          final t = traces[i];
                          return SelectableText(
                            '[${t.startedAt.toLocal().toIso8601String()}] ${t.toLogSummary()}',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: pal.textPrimary,
                            ),
                          );
                        },
                      );
                    },
                  ),
                  AnimatedBuilder(
                    animation: PerformanceTracker.instance,
                    builder: (_, __) {
                      final tracker = PerformanceTracker.instance;
                      final settings = ctx.read<SettingsProvider?>();
                      final buckets = tracker.snapshotBuckets();
                      final overall = tracker.overallStats();
                      final smoothLabel = settings?.smoothModeLabel ?? 'Auto';
                      final reportText =
                          tracker.formatReport(smoothModeLabel: smoothLabel);
                      return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: reportText),
                                  );
                                  if (ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Performance report copied',
                                        ),
                                        duration: Duration(seconds: 2),
                                      ),
                                    );
                                  }
                                },
                                icon: const Icon(Icons.copy_rounded, size: 16),
                                label: const Text('Copy/share report'),
                              ),
                              OutlinedButton.icon(
                                onPressed: tracker.resetStats,
                                icon: const Icon(Icons.refresh_rounded, size: 16),
                                label: const Text('Reset stats'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: pal.cardSubtle,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: pal.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  'Device: ${tracker.deviceModel}\n'
                                  'Display: ${tracker.refreshRateHz.toStringAsFixed(0)} Hz '
                                  '(budget ${tracker.frameBudgetMs.toStringAsFixed(1)} ms)\n'
                                  'Smooth mode: $smoothLabel',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: pal.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                SelectableText(
                                  overall.frameCount == 0
                                      ? 'No frame timings captured yet.'
                                      : overall.formatLine(),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: pal.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          for (final b in buckets) ...[
                            SelectableText(
                              b.formatLine(),
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.35,
                                color: pal.textPrimary,
                              ),
                            ),
                            Divider(
                              height: 12,
                              color: pal.border.withValues(alpha: 0.6),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                  Builder(
                    builder: (c) {
                      final upd = c.watch<AppUpdaterService?>();
                      return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: pal.cardSubtle,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: pal.border),
                            ),
                            child: SelectableText(
                              'Source: ${upd?.lastCheckSource ?? 'none'}\n'
                              'HTTP status: ${upd?.lastCheckStatusCode ?? '-'}\n'
                              'Duration: ${upd?.lastCheckDurationMs ?? '-'} ms\n'
                              'Status: ${upd?.status.name ?? 'unknown'}\n\n'
                              '${upd?.lastCheckDetailsText ?? 'No update check recorded yet.'}',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11.5,
                                height: 1.4,
                                color: pal.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final fb = c.read<FeedbackService?>() ??
                                      FeedbackService();
                                  final upd = c.read<AppUpdaterService?>();
                                  final sec = c.read<SecretStoreService?>();
                                  final set = c.read<SettingsProvider?>();
                                  final res = await fb.sendTestReport(
                                    updater: upd,
                                    secrets: sec,
                                    emailConnected: set?.emailConnected ?? false,
                                  );
                                  if (!c.mounted) return;
                                  ScaffoldMessenger.of(c).showSnackBar(
                                    SnackBar(content: Text(res.message)),
                                  );
                                },
                                icon: const Icon(Icons.bug_report_outlined, size: 17),
                                label: const Text('Send test report'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final fb = c.read<FeedbackService?>() ??
                                      FeedbackService();
                                  final upd = c.read<AppUpdaterService?>();
                                  final sec = c.read<SecretStoreService?>();
                                  final set = c.read<SettingsProvider?>();
                                  final diag = await fb.buildDiagnosticsPayload(
                                    updater: upd,
                                    secrets: sec,
                                    emailConnected: set?.emailConnected ?? false,
                                  );
                                  if (!c.mounted) return;
                                  final pretty =
                                      const JsonEncoder.withIndent('  ')
                                          .convert(diag);
                                  showDialog<void>(
                                    context: c,
                                    builder: (dCtx) => AlertDialog(
                                      backgroundColor: pal.card,
                                      title: const Text('Raw feedback JSON'),
                                      content: SizedBox(
                                        width: double.maxFinite,
                                        height: 320,
                                        child: SingleChildScrollView(
                                          child: SelectableText(
                                            pretty,
                                            style: const TextStyle(
                                              fontFamily: 'monospace',
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(dCtx),
                                          child: const Text('Close'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.data_object_rounded, size: 17),
                                label: const Text('Preview feedback JSON'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.of(c).push(
                                    PageRouteBuilder<void>(
                                      opaque: false,
                                      pageBuilder: (rCtx, _, __) =>
                                          IkyIntroOverlay(
                                        appReady: true,
                                        onFinished: () =>
                                            Navigator.of(rCtx).maybePop(),
                                      ),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.replay_rounded, size: 17),
                                label: const Text('Replay intro'),
                              ),
                            ],
                          ),
                        ],
                      );
                    },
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

// ---------------------------------------------------------------------------
// 1. PROFILE SUB-SCREEN
// ---------------------------------------------------------------------------
class ProfileSettingsScreen extends StatelessWidget {
  const ProfileSettingsScreen({super.key});

  void _showEditProfileSheet(
    BuildContext context,
    IkyPalette pal,
    SettingsProvider settings,
  ) {
    final nameCtrl = TextEditingController(text: settings.userName);
    final pronCtrl = TextEditingController(text: settings.userPronunciation);
    String? err = SettingsProvider.validateName(nameCtrl.text);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (modalCtx, setModal) => Padding(
          padding: EdgeInsets.fromLTRB(
            22,
            20,
            22,
            20 + MediaQuery.of(modalCtx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Edit Profile',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: pal.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(modalCtx),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 24,
                  onChanged: (v) {
                    setModal(() => err = SettingsProvider.validateName(v));
                  },
                  decoration: InputDecoration(
                    labelText: 'Your name',
                    hintText: 'e.g. Alex',
                    errorText: nameCtrl.text.isEmpty ? null : err,
                    errorMaxLines: 2,
                    suffixIcon: nameCtrl.text.isNotEmpty
                        ? IconButton(
                            onPressed: () {
                              nameCtrl.clear();
                              setModal(() => err = 'Enter your name');
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: pronCtrl,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 32,
                  decoration: const InputDecoration(
                    labelText: 'Pronunciation (optional)',
                    hintText: 'e.g. Sah-koo-tah',
                    helperText: 'Used only when speaking aloud.',
                    helperMaxLines: 2,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(modalCtx),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: err == null
                            ? () async {
                                final cleanName =
                                    SettingsProvider.normalizeDisplayName(
                                  nameCtrl.text,
                                );
                                await settings.setProfileName(
                                  name: cleanName,
                                  pronunciation: pronCtrl.text.trim(),
                                );
                                if (modalCtx.mounted) Navigator.pop(modalCtx);
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        "Done - I'll call you $cleanName",
                                      ),
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                }
                              }
                            : null,
                        child: const Text('Save'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final settings = context.watch<SettingsProvider>();
    final cleanDisplayName = settings.userName.trim();
    final avatarInitial =
        cleanDisplayName.isNotEmpty ? cleanDisplayName[0].toUpperCase() : 'I';

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_profile_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Profile'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 54,
                            height: 54,
                            decoration: BoxDecoration(
                              color: AppColors.pastelTeal,
                              shape: BoxShape.circle,
                              border: Border.all(color: pal.border, width: 1.5),
                            ),
                            child: Center(
                              child: Text(
                                avatarInitial,
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.blackPill,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  cleanDisplayName.isNotEmpty
                                      ? cleanDisplayName
                                      : 'Your name not set',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                    color: cleanDisplayName.isNotEmpty
                                        ? pal.textPrimary
                                        : pal.textSecondary,
                                  ),
                                ),
                                if (settings.userPronunciation.isNotEmpty)
                                  Text(
                                    'Pronounced: "${settings.userPronunciation}"',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: pal.textSecondary,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: () =>
                                _showEditProfileSheet(context, pal, settings),
                            child: const Text('Edit'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Material(
                        color: pal.cardSubtle,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: ListTile(
                          leading: const Icon(Icons.wb_sunny_outlined),
                          title: const Text(
                            'Morning Briefing Time',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          trailing: Text(
                            TimeFormatter.formatTimeOfDay(
                              settings.briefingTime,
                              use24Hour: settings.use24HourFormat,
                            ),
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          onTap: () async {
                            final picked = await showTimePicker(
                              context: context,
                              initialTime: settings.briefingTime,
                              builder: (pCtx, child) => MediaQuery(
                                data: MediaQuery.of(pCtx).copyWith(
                                  alwaysUse24HourFormat:
                                      settings.use24HourFormat,
                                ),
                                child: child ?? const SizedBox.shrink(),
                              ),
                            );
                            if (picked != null) {
                              await settings.setBriefingTime(picked);
                            }
                          },
                        ),
                      ),
                      const SizedBox(height: 10),
                      Material(
                        color: pal.cardSubtle,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: ListTile(
                          leading: const Icon(Icons.notifications_none_rounded),
                          title: const Text(
                            'Default To-do Reminder',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          trailing: Text(
                            TimeFormatter.formatTimeOfDay(
                              settings.defaultTodoReminderTime,
                              use24Hour: settings.use24HourFormat,
                            ),
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          onTap: () async {
                            final picked = await showTimePicker(
                              context: context,
                              initialTime: settings.defaultTodoReminderTime,
                              builder: (pCtx, child) => MediaQuery(
                                data: MediaQuery.of(pCtx).copyWith(
                                  alwaysUse24HourFormat:
                                      settings.use24HourFormat,
                                ),
                                child: child ?? const SizedBox.shrink(),
                              ),
                            );
                            if (picked != null) {
                              await settings.setDefaultTodoReminderTime(picked);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. VOICE SUB-SCREEN
// ---------------------------------------------------------------------------
class VoiceSettingsScreen extends StatelessWidget {
  const VoiceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final voice = context.watch<VoiceService>();
    final spokenName =
        context.select<SettingsProvider, String>((s) => s.spokenName);

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_voice_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Voice'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Read my updates aloud',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Speaks replies & morning briefings automatically',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: voice.readUpdatesAloud,
                          onChanged: voice.toggleReadUpdatesAloud,
                        ),
                      ),
                      if (voice.readUpdatesAloud) ...[
                        const SizedBox(height: 6),
                        Text(
                          'Spoken reply length',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: pal.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment<bool>(
                              value: true,
                              label: Text('Short summary'),
                            ),
                            ButtonSegment<bool>(
                              value: false,
                              label: Text('Full reply'),
                            ),
                          ],
                          selected: {voice.shortSummaryMode},
                          onSelectionChanged: (sel) {
                            if (sel.isNotEmpty) {
                              voice.setShortSummaryMode(sel.first);
                            }
                          },
                        ),
                        const SizedBox(height: 4),
                        Text(
                          voice.shortSummaryMode
                              ? 'Long replies play a ~20s summary; tap "Read full answer" on any bubble for everything.'
                              : 'Reads the full text aloud automatically.',
                          style: TextStyle(
                            fontSize: 12,
                            color: pal.textSecondary,
                          ),
                        ),
                      ],
                      Divider(color: pal.border, height: 22),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            "Choose Iky's Voice",
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: pal.textPrimary,
                            ),
                          ),
                          if (!voice.hasVoiceKey) const NeedsKeyChip(),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ...VoiceService.curatedVoices.map((v) {
                        final sel = voice.selectedVoiceId == v.id;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: sel ? pal.tealTint : pal.cardSubtle,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: sel ? AppColors.pastelTeal : pal.border,
                            ),
                          ),
                          child: Pressable(
                            onTap: () async {
                              await voice.selectVoice(v.id);
                              if (!voice.hasVoiceKey && context.mounted) {
                                await showVoiceKeySetupSheet(
                                  context,
                                  spokenName: spokenName,
                                );
                              }
                            },
                            borderRadius: BorderRadius.circular(14),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 11,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    sel
                                        ? Icons.radio_button_checked_rounded
                                        : Icons.radio_button_off_rounded,
                                    size: 20,
                                    color: sel
                                        ? AppColors.statusActive
                                        : pal.textTertiary,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          v.name,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            color: pal.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          v.description,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: pal.textSecondary,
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
                      }),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            if (!voice.hasVoiceKey) {
                              await showVoiceKeySetupSheet(
                                context,
                                spokenName: spokenName,
                              );
                              return;
                            }
                            if (voice.isSpeaking) {
                              voice.stopSpeaking();
                            } else {
                              final cleanSpoken = spokenName.trim();
                              final line = cleanSpoken.isNotEmpty
                                  ? "Hello $cleanSpoken, I'm Iky. Ready whenever you are."
                                  : "Hello, I'm Iky. Ready whenever you are.";
                              voice.speak(line, isPreview: true);
                            }
                          },
                          icon: Icon(
                            voice.isSpeaking
                                ? Icons.stop_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(
                            voice.isSpeaking ? 'Stop Preview' : 'Preview Voice',
                          ),
                        ),
                      ),
                      if (voice.unavailableMessage != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: pal.yellowTint,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: pal.border),
                          ),
                          child: Text(
                            voice.unavailableMessage!,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Microphone & Dictation',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Pause before finishing (silence wait)',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SegmentedButton<double>(
                        segments: const [
                          ButtonSegment<double>(value: 1.5, label: Text('1.5s')),
                          ButtonSegment<double>(value: 3.0, label: Text('3s')),
                          ButtonSegment<double>(value: 5.0, label: Text('5s')),
                        ],
                        selected: {voice.micSilenceSeconds},
                        onSelectionChanged: (sel) {
                          if (sel.isNotEmpty) {
                            voice.setMicSilenceSeconds(sel.first);
                          }
                        },
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Speech language',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment<String>(
                            value: 'en_IN',
                            label: Text('English (India)'),
                          ),
                          ButtonSegment<String>(
                            value: 'en_US',
                            label: Text('English (US)'),
                          ),
                        ],
                        selected: {voice.micLocaleId},
                        onSelectionChanged: (sel) {
                          if (sel.isNotEmpty) {
                            voice.setMicLocaleId(sel.first);
                          }
                        },
                      ),
                      const SizedBox(height: 8),
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Auto-send when I finish',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Wait 2 seconds with a Cancel option before sending voice text',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: voice.autoSendVoiceTranscript,
                          onChanged: voice.setAutoSendVoiceTranscript,
                        ),
                      ),
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Auto-listen in Iky Live',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Keep hands-free listening active after each reply',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: voice.liveAutoListenAfterReply,
                          onChanged: voice.setLiveAutoListenAfterReply,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () {
                            Navigator.of(context).push(
                              IkyRoute.push(
                                context,
                                const IkyLiveScreen(),
                              ),
                            );
                          },
                          icon: const Icon(Icons.graphic_eq_rounded),
                          label: const Text('Start Iky Live'),
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. CONNECTIONS SUB-SCREEN (with Calendar picker fix)
// ---------------------------------------------------------------------------
class ConnectionsSettingsScreen extends StatefulWidget {
  const ConnectionsSettingsScreen({super.key});

  @override
  State<ConnectionsSettingsScreen> createState() =>
      _ConnectionsSettingsScreenState();
}

class _ConnectionsSettingsScreenState extends State<ConnectionsSettingsScreen>
    with WidgetsBindingObserver {
  bool _calendarBusy = false;
  bool _testingKey = false;
  bool _speedChecking = false;
  SpeedCheckReport? _speedReport;

  Future<void> _testSavedAiKey(BuildContext context, SecretStoreService? secrets) async {
    if (_testingKey || secrets == null) return;
    setState(() => _testingKey = true);
    final agent = context.read<GeminiAgentService?>();
    final res = agent != null
        ? await agent.testSavedGeminiKey()
        : const ApiKeyVerifyResult(ok: false, message: 'Assistant unavailable.');
    if (!context.mounted) return;
    setState(() => _testingKey = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _runSpeedCheck(SecretStoreService? secrets) async {
    if (_speedChecking || secrets == null) return;
    setState(() => _speedChecking = true);
    final report = await SpeedCheckService(secrets).run();
    if (!mounted) return;
    setState(() {
      _speedChecking = false;
      _speedReport = report;
    });
  }

  Widget _buildSpeedCheckRow(IkyPalette pal, SpeedCheckItem item) {
    final color = switch (item.status) {
      'good' => AppColors.statusActive,
      'warn' => AppColors.statusPaused,
      'error' => AppColors.danger,
      _ => pal.textTertiary,
    };
    final icon = switch (item.status) {
      'good' => Icons.check_circle_rounded,
      'warn' => Icons.speed_rounded,
      'error' => Icons.error_outline_rounded,
      _ => Icons.remove_circle_outline_rounded,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: pal.textPrimary,
                  ),
                ),
                Text(
                  item.summary,
                  style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
                ),
                if (item.fixHint != null && item.fixHint!.isNotEmpty)
                  Text(
                    item.fixHint!,
                    style: TextStyle(fontSize: 12, color: pal.textTertiary),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<SettingsProvider>().refreshCalendarAccess();
      context.read<LocalNotificationService?>()?.refreshPermissionStatus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _showAiKeyDialog(BuildContext context, IkyPalette pal) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          22,
          20,
          22,
          20 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Google Gemini Key',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Stored encrypted on this phone. Requests go directly to Google.',
                style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
              ),
              const SizedBox(height: 14),
              AiKeySetupCard(
                onVerified: () async {
                  await Future.delayed(const Duration(milliseconds: 450));
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showVoiceKeyDialog(BuildContext context, IkyPalette pal) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          22,
          20,
          22,
          20 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'ElevenLabs Voice Key',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Optional. Add your free ElevenLabs key with Text to Speech permission to unlock spoken replies.',
                style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
              ),
              const SizedBox(height: 14),
              VoiceKeySetupCard(
                onVerified: () async {
                  await Future.delayed(const Duration(milliseconds: 450));
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showEmailLinkDialog(BuildContext context, IkyPalette pal) {
    final settings = context.read<SettingsProvider>();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          22,
          20,
          22,
          20 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Connect Email',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Let Iky summarize unread mail and send replies when you confirm.',
                style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
              ),
              const SizedBox(height: 14),
              EmailSetupCard(
                onVerified: () async {
                  await Future.delayed(const Duration(milliseconds: 450));
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
              if (settings.emailConnected) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () async {
                      await settings.disconnectEmail();
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    child: const Text(
                      'Disconnect',
                      style: TextStyle(color: AppColors.danger),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleCalendarTap(SettingsProvider settings) async {
    if (_calendarBusy) return;
    setState(() => _calendarBusy = true);
    final res = await settings.requestCalendarAccessWithStatus();
    if (!mounted) return;
    setState(() => _calendarBusy = false);

    if (res == CalendarPermResult.granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Calendar connected'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    if (res == CalendarPermResult.permanentlyDenied) {
      final pal = IkyPalette.of(context);
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: pal.card,
          title: const Text('Calendar access is blocked'),
          content: const Text(
            'Android blocked the permission prompt. Open Settings, tap Permissions -> Calendar, and choose Allow.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Not now'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await settings.openPhoneAppSettings();
              },
              child: const Text('Open Settings'),
            ),
          ],
        ),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Calendar permission is needed to read your schedule.'),
        duration: Duration(seconds: 3),
      ),
    );
  }

  Future<void> _handleGoogleCalendarTap(SettingsProvider settings) async {
    final res = await settings.enableGoogleCalendarRest();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        backgroundColor: res.ok ? AppColors.statusActive : AppColors.danger,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  /// Phase 2 #2 fix: Sticky header cleanly separated above list (never overlaps items),
  /// sectioned by account, with account/calendar title on ONE line + ellipsis (no mid-word wrapping).
  void _showWritableCalendarPicker(
    BuildContext context,
    IkyPalette pal,
    SettingsProvider settings,
    CalendarService calendar,
  ) async {
    final writable = await calendar.listWritableCalendars(refresh: true);
    if (!context.mounted) return;
    if (writable.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No writable calendars found. Add a Google account in your phone settings first.',
          ),
        ),
      );
      return;
    }

    // Group calendars cleanly by account name
    final Map<String, List<DeviceCalendarInfo>> grouped = {};
    for (final cal in writable) {
      final acct =
          cal.accountName.trim().isNotEmpty ? cal.accountName.trim() : 'Device';
      grouped.putIfAbsent(acct, () => <DeviceCalendarInfo>[]).add(cal);
    }

    final currentId = calendar.selectedWritableCalendar?.id;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Save new events to',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                    Text(
                      'New events created by Iky will be saved to this calendar.',
                      style: TextStyle(
                        fontSize: 13,
                        color: pal.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: pal.border),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                  children: [
                    for (final entry in grouped.entries) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
                        child: Text(
                          entry.key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.3,
                            color: pal.textSecondary,
                          ),
                        ),
                      ),
                      ...entry.value.map((cal) {
                        final selected = cal.id == currentId;
                        final lineLabel = (cal.accountName.isNotEmpty &&
                                cal.accountName.toLowerCase() !=
                                    cal.name.toLowerCase())
                            ? '${cal.name} · ${cal.accountName}'
                            : cal.name;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: selected ? pal.tealTint : pal.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: selected
                                  ? AppColors.pastelTeal
                                  : pal.border,
                            ),
                          ),
                          child: Pressable(
                            onTap: () async {
                              await settings
                                  .setSelectedWritableCalendarId(cal.id);
                              if (ctx.mounted) Navigator.pop(ctx);
                            },
                            borderRadius: BorderRadius.circular(14),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    selected
                                        ? Icons.check_circle_rounded
                                        : Icons.event_available_outlined,
                                    size: 20,
                                    color: selected
                                        ? AppColors.statusActive
                                        : pal.textSecondary,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      lineLabel,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (cal.isPrimaryGoogle) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: pal.cardSubtle,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        'Primary',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: pal.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                      const SizedBox(height: 6),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmRemoveGeminiKey(
    BuildContext context,
    IkyPalette pal,
    SecretStoreService secrets,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.card,
        title: const Text('Remove your Gemini key?'),
        content: const Text(
          'Iky will not be able to answer messages until you add a key again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Remove',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await secrets.removeGeminiApiKey(reason: 'settings_user_confirmed');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Gemini key removed')),
        );
      }
    }
  }

  Future<void> _confirmRemoveVoiceKey(
    BuildContext context,
    IkyPalette pal,
    SecretStoreService secrets,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.card,
        title: const Text('Remove your voice key?'),
        content: const Text(
          'Spoken replies and voice previews will pause until you add an ElevenLabs key again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Remove',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await secrets.removeElevenLabsApiKey(reason: 'settings_user_confirmed');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Voice key removed')),
        );
      }
    }
  }

  Future<void> _confirmDisconnectEmail(
    BuildContext context,
    IkyPalette pal,
    SettingsProvider settings,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.card,
        title: const Text('Disconnect email?'),
        content: const Text(
          'Iky will stop checking your inbox until you connect an email again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Disconnect',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await settings.disconnectEmail();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Email disconnected')),
        );
      }
    }
  }

  Widget _buildConnectionRow({
    required IkyPalette pal,
    required IconData icon,
    required String title,
    required bool connected,
    required String statusText,
    String? maskedValue,
    required List<Widget> actions,
    List<PopupMenuEntry<String>>? overflowItems,
    void Function(String value)? onOverflowSelected,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 22, color: pal.textPrimary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                  color: pal.textPrimary,
                ),
              ),
            ),
            if (overflowItems != null && overflowItems.isNotEmpty)
              PopupMenuButton<String>(
                icon: Icon(
                  Icons.more_horiz_rounded,
                  color: pal.textSecondary,
                  size: 20,
                ),
                tooltip: '$title options',
                color: pal.card,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                onSelected: onOverflowSelected,
                itemBuilder: (_) => overflowItems,
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 34),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: connected
                          ? AppColors.statusActive
                          : pal.textTertiary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      statusText,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: connected
                            ? AppColors.statusActive
                            : pal.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              if (maskedValue != null && maskedValue.trim().isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  maskedValue,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: pal.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: actions,
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final settings = context.watch<SettingsProvider>();
    final secrets = context.watch<SecretStoreService?>();
    final voice = context.watch<VoiceService>();
    final calendar = context.watch<CalendarService?>();

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_connections_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Connections'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // AI (Gemini)
                      _buildConnectionRow(
                        pal: pal,
                        icon: Icons.auto_awesome_outlined,
                        title: 'AI (Gemini)',
                        connected: (secrets?.hasGemini ?? false) &&
                            !(secrets?.isGeminiKeyKnownRejected ?? false),
                        statusText: (secrets?.hasGemini ?? false)
                            ? ((secrets?.isGeminiKeyKnownRejected ?? false)
                                ? 'Needs attention'
                                : 'Connected')
                            : 'Not connected',
                        maskedValue: (secrets?.hasGemini ?? false)
                            ? secrets!.maskedGeminiKey
                            : 'Required for chat and task help',
                        actions: [
                          OutlinedButton(
                            onPressed: () => _showAiKeyDialog(context, pal),
                            child: Text(
                              (secrets?.hasGemini ?? false)
                                  ? 'Change key'
                                  : 'Add key',
                            ),
                          ),
                        ],
                        overflowItems: (secrets?.hasGemini ?? false)
                            ? const [
                                PopupMenuItem<String>(
                                  value: 'remove',
                                  child: Text(
                                    'Remove key',
                                    style: TextStyle(color: AppColors.danger),
                                  ),
                                ),
                              ]
                            : null,
                        onOverflowSelected: (val) {
                          if (val == 'remove' && secrets != null) {
                            _confirmRemoveGeminiKey(context, pal, secrets);
                          }
                        },
                      ),
                      Divider(color: pal.border, height: 24),

                      // Voice (ElevenLabs)
                      _buildConnectionRow(
                        pal: pal,
                        icon: Icons.record_voice_over_outlined,
                        title: 'Voice (ElevenLabs)',
                        connected: voice.hasVoiceKey,
                        statusText: voice.hasVoiceKey
                            ? 'Connected'
                            : 'Text-only mode',
                        maskedValue: voice.hasVoiceKey
                            ? secrets!.maskedElevenLabsKey
                            : 'Optional · spoken replies & briefings',
                        actions: [
                          OutlinedButton(
                            onPressed: () => _showVoiceKeyDialog(context, pal),
                            child: Text(
                              voice.hasVoiceKey ? 'Change key' : 'Add key',
                            ),
                          ),
                        ],
                        overflowItems: voice.hasVoiceKey
                            ? const [
                                PopupMenuItem<String>(
                                  value: 'remove',
                                  child: Text(
                                    'Remove key',
                                    style: TextStyle(color: AppColors.danger),
                                  ),
                                ),
                              ]
                            : null,
                        onOverflowSelected: (val) {
                          if (val == 'remove' && secrets != null) {
                            _confirmRemoveVoiceKey(context, pal, secrets);
                          }
                        },
                      ),
                      Divider(color: pal.border, height: 24),

                      // Email
                      _buildConnectionRow(
                        pal: pal,
                        icon: Icons.mail_outline_rounded,
                        title: 'Email',
                        connected: settings.emailConnected,
                        statusText: settings.emailConnected
                            ? (settings.emailAuthMode == 'google'
                                ? 'Connected via Google'
                                : 'Connected via App Password')
                            : 'Not connected',
                        maskedValue: settings.emailConnected &&
                                settings.emailAddress.isNotEmpty
                            ? settings.emailAddress
                            : 'Optional · email summaries & replies',
                        actions: [
                          OutlinedButton(
                            onPressed: () => _showEmailLinkDialog(context, pal),
                            child: Text(
                              settings.emailConnected ? 'Change' : 'Connect',
                            ),
                          ),
                        ],
                        overflowItems: settings.emailConnected
                            ? const [
                                PopupMenuItem<String>(
                                  value: 'disconnect',
                                  child: Text(
                                    'Disconnect email',
                                    style: TextStyle(color: AppColors.danger),
                                  ),
                                ),
                              ]
                            : null,
                        onOverflowSelected: (val) {
                          if (val == 'disconnect') {
                            _confirmDisconnectEmail(context, pal, settings);
                          }
                        },
                      ),
                      Divider(color: pal.border, height: 24),

                      // Calendar
                      _buildConnectionRow(
                        pal: pal,
                        icon: Icons.calendar_today_rounded,
                        title: 'Calendar',
                        connected: settings.calendarConnected,
                        statusText: settings.calendarConnected
                            ? (settings.calendarDeviceGranted
                                ? 'Phone calendar connected'
                                : 'Google Calendar connected')
                            : (settings.calendarPermanentlyDenied
                                ? 'Blocked in system settings'
                                : 'Not connected'),
                        maskedValue: settings.calendarConnected
                            ? (calendar?.selectedWritableCalendar != null
                                ? 'Saving to ${calendar!.selectedWritableCalendar!.name}'
                                : 'Read-only access active')
                            : 'Allow access to read & add events',
                        actions: [
                          OutlinedButton(
                            onPressed: _calendarBusy
                                ? null
                                : () {
                                    if (settings.calendarConnected) {
                                      settings.refreshCalendarAccess();
                                    } else {
                                      _handleCalendarTap(settings);
                                    }
                                  },
                            child: Text(
                              settings.calendarConnected
                                  ? 'Refresh'
                                  : 'Allow',
                            ),
                          ),
                          if (settings.calendarDeviceGranted &&
                              calendar != null)
                            OutlinedButton(
                              onPressed: () => _showWritableCalendarPicker(
                                context,
                                pal,
                                settings,
                                calendar,
                              ),
                              child: const Text('Save new events to'),
                            ),
                        ],
                      ),
                      if (settings.hasGoogleClientId &&
                          !settings.calendarDeviceGranted) ...[
                        const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.only(left: 34),
                          child: OutlinedButton.icon(
                            onPressed: () =>
                                _handleGoogleCalendarTap(settings),
                            icon: const Icon(Icons.event_available_rounded,
                                size: 17),
                            label: Text(
                              settings.googleCalendarConnected
                                  ? 'Google Calendar active'
                                  : 'Use my Google Calendar',
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.network_check_rounded,
                            size: 20,
                            color: pal.textPrimary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Check connection',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Checks your AI key, internet, and voice service in one tap.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: pal.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: (_speedChecking || _testingKey)
                              ? null
                              : () async {
                                  if (secrets?.hasGemini ?? false) {
                                    await _testSavedAiKey(context, secrets);
                                  }
                                  if (mounted) {
                                    await _runSpeedCheck(secrets);
                                  }
                                },
                          icon: (_speedChecking || _testingKey)
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.check_circle_outline_rounded,
                                  size: 18),
                          label: Text(
                            (_speedChecking || _testingKey)
                                ? 'Checking...'
                                : 'Check connection',
                          ),
                        ),
                      ),
                      if (_speedReport != null) ...[
                        _buildSpeedCheckRow(pal, _speedReport!.internet),
                        _buildSpeedCheckRow(pal, _speedReport!.gemini),
                        _buildSpeedCheckRow(pal, _speedReport!.elevenLabs),
                      ],
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 4. NOTIFICATIONS & REMINDERS SUB-SCREEN
// ---------------------------------------------------------------------------
class NotificationsSettingsScreen extends StatefulWidget {
  const NotificationsSettingsScreen({super.key});

  @override
  State<NotificationsSettingsScreen> createState() =>
      _NotificationsSettingsScreenState();
}

class _NotificationsSettingsScreenState extends State<NotificationsSettingsScreen>
    with WidgetsBindingObserver {
  Map<String, dynamic> _checklist = const {};
  Map<String, dynamic> _lastStatus = const {
    'status': 'none',
    'reason': 'No reminder fired yet',
  };
  bool _resyncing = false;
  bool _healthExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshChecklist();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<LocalNotificationService?>()?.refreshPermissionStatus();
      _refreshChecklist();
    }
  }

  Future<void> _refreshChecklist() async {
    final checks = await AlarmAudioService.getReminderVoiceChecklist();
    final last = await AlarmAudioService.getLastReminderStatus();
    if (!mounted) return;
    setState(() {
      if (checks.isNotEmpty) _checklist = checks;
      if (last.isNotEmpty) _lastStatus = last;
    });
  }

  String _oemHint(String manufacturer) {
    final m = manufacturer.toLowerCase();
    if (m.contains('xiaomi') || m.contains('redmi') || m.contains('poco')) {
      return 'Xiaomi/MIUI: Turn on Autostart and set Battery saver to No restrictions.';
    }
    if (m.contains('oppo') || m.contains('realme') || m.contains('oneplus')) {
      return 'ColorOS/OxygenOS: Enable Auto-launch & Allow background activity.';
    }
    if (m.contains('vivo') || m.contains('iqoo')) {
      return 'Vivo: Enable Autostart and High background power consumption.';
    }
    if (m.contains('samsung')) {
      return 'Samsung: Remove Iky from Sleeping & Deep sleeping apps.';
    }
    return 'Allow background execution and autostart if your phone restricts apps.';
  }

  Widget _permTile(
    IkyPalette pal, {
    required String title,
    required bool granted,
    required VoidCallback onFix,
    String? subtitle,
    String readyLabel = 'Ready',
    String fixLabel = 'Fix',
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            granted
                ? Icons.check_circle_rounded
                : Icons.warning_amber_rounded,
            color: granted ? AppColors.statusActive : AppColors.statusPaused,
            size: 21,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: pal.textPrimary,
                  ),
                ),
                if (subtitle != null && subtitle.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: pal.textSecondary,
                        height: 1.3,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!granted)
            OutlinedButton(
              onPressed: onFix,
              child: Text(fixLabel),
            )
          else
            Text(
              readyLabel,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.statusActive,
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final localNotif = context.watch<LocalNotificationService?>();
    final settings = context.read<SettingsProvider>();
    final voice = context.watch<VoiceService?>();
    final taskProvider = context.watch<TaskProvider?>();

    final ringerMode = (_checklist['ringerMode'] as num?)?.toInt() ?? 2;
    final alarmVol = (_checklist['alarmVolume'] as num?)?.toInt() ?? 5;
    final dndFilter = (_checklist['dndFilter'] as num?)?.toInt() ?? 1;
    final batteryIgnored = _checklist.containsKey('batteryIgnored')
        ? (_checklist['batteryIgnored'] == true)
        : (localNotif?.batteryOptIgnored ?? true);
    final exactAlarms = _checklist.containsKey('exactAlarms')
        ? (_checklist['exactAlarms'] == true)
        : (localNotif?.exactAlarmsGranted ?? true);
    final chImportance = (_checklist['channelImportance'] as num?)?.toInt() ?? 4;
    final manufacturer = (_checklist['manufacturer'] ?? 'Android').toString();

    final ringerOk = ringerMode == 2;
    final ringerText =
        ringerMode == 2 ? 'Normal' : (ringerMode == 1 ? 'Vibrate' : 'Silent');
    final alarmVolOk = alarmVol > 0;
    final dndOk = dndFilter <= 1;
    final channelOk = chImportance >= 4;
    final voiceKeyOk = voice?.hasVoiceKey ?? false;
    final hasNext = taskProvider?.nextScheduledReminderTitle != null;
    final nextClipOk =
        !hasNext || (taskProvider?.isNextReminderVoiceReady ?? false);

    final lastStatusRaw = (_lastStatus['status'] ?? 'none').toString();
    final lastReason =
        (_lastStatus['reason'] ?? 'No reminder fired yet').toString();
    final lastLabel = switch (lastStatusRaw) {
      'spoke' => 'Spoke aloud',
      'backup_channel' => 'Used backup voice channel',
      'message_only' => 'Message only',
      _ => 'No reminder yet',
    };
    final lastColor = switch (lastStatusRaw) {
      'spoke' => AppColors.statusActive,
      'backup_channel' => AppColors.pastelTeal,
      'message_only' => AppColors.statusPaused,
      _ => pal.textSecondary,
    };

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_notifications_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Notifications & Reminders'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                Builder(
                  builder: (_) {
                    final notifOk = localNotif?.notificationsGranted ?? true;
                    final issueCount = [
                      notifOk,
                      exactAlarms,
                      batteryIgnored,
                      ringerOk,
                      alarmVolOk,
                      dndOk,
                      channelOk,
                      voiceKeyOk,
                      nextClipOk,
                    ].where((ok) => !ok).length;
                    final allSet = issueCount == 0;
                    final badgeColor =
                        allSet ? AppColors.statusActive : AppColors.statusPaused;
                    return settingsCard(
                      pal,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: allSet
                                ? null
                                : () => setState(
                                    () => _healthExpanded = !_healthExpanded),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Icon(
                                    allSet
                                        ? Icons.check_circle_rounded
                                        : Icons.error_outline_rounded,
                                    color: badgeColor,
                                    size: 26,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          allSet
                                              ? 'All set'
                                              : '$issueCount ${issueCount == 1 ? 'thing' : 'things'} to fix',
                                          style: TextStyle(
                                            fontSize: 16.5,
                                            fontWeight: FontWeight.w700,
                                            color: pal.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          allSet
                                              ? 'Alerts and spoken reminders are ready.'
                                              : 'Tap to expand and fix reminder delivery.',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: pal.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!allSet)
                                    Icon(
                                      _healthExpanded
                                          ? Icons.expand_less_rounded
                                          : Icons.expand_more_rounded,
                                      color: pal.textSecondary,
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (!allSet && _healthExpanded) ...[
                            Divider(color: pal.border, height: 22),
                            if (!notifOk)
                              _permTile(
                                pal,
                                title: 'Notifications',
                                granted: false,
                                onFix: () => localNotif?.requestSinglePermission(
                                    Permission.notification),
                              ),
                            if (!exactAlarms)
                              _permTile(
                                pal,
                                title: 'Exact reminder alarms',
                                subtitle: 'Delayed unless granted',
                                granted: false,
                                onFix: () => AlarmAudioService.openFixSetting(
                                    'openExactAlarmSettings'),
                              ),
                            if (!batteryIgnored)
                              _permTile(
                                pal,
                                title: 'Battery optimization',
                                subtitle: 'Restricted — set to Unrestricted',
                                granted: false,
                                onFix: () async {
                                  await AlarmAudioService.openFixSetting(
                                      'openBatteryOptimizationSettings');
                                  await _refreshChecklist();
                                },
                              ),
                            if (!ringerOk)
                              _permTile(
                                pal,
                                title: 'Ringer mode',
                                subtitle:
                                    '$ringerText (reminders use alarm audio)',
                                granted: false,
                                onFix: () => AlarmAudioService.openFixSetting(
                                    'openSoundSettings'),
                              ),
                            if (!alarmVolOk)
                              _permTile(
                                pal,
                                title: 'Alarm volume',
                                subtitle: 'Muted (0%) — turn up Alarm volume',
                                granted: false,
                                onFix: () => AlarmAudioService.openFixSetting(
                                    'openSoundSettings'),
                              ),
                            if (!dndOk)
                              _permTile(
                                pal,
                                title: 'Do Not Disturb',
                                subtitle: 'On — may silence alerts',
                                granted: false,
                                onFix: () => AlarmAudioService.openFixSetting(
                                    'openDndPolicySettings'),
                              ),
                            if (!channelOk)
                              _permTile(
                                pal,
                                title: 'Notification channel sound',
                                subtitle:
                                    'Channel sound/importance lowered in settings',
                                granted: false,
                                onFix: () => AlarmAudioService.openFixSetting(
                                    'openNotificationChannelSettings'),
                              ),
                            if (!voiceKeyOk)
                              _permTile(
                                pal,
                                title: 'Voice key',
                                subtitle:
                                    'Add an ElevenLabs key to speak reminders',
                                granted: false,
                                fixLabel: 'Add key',
                                onFix: () => Navigator.of(context).push(
                                  IkyRoute.push(
                                      context, const VoiceSettingsScreen()),
                                ),
                              ),
                            if (!nextClipOk)
                              _permTile(
                                pal,
                                title: 'Next reminder audio',
                                subtitle: _resyncing
                                    ? 'Preparing audio...'
                                    : 'Tap Cache to prepare offline audio',
                                granted: false,
                                fixLabel: _resyncing ? 'Wait...' : 'Cache',
                                onFix: () async {
                                  if (_resyncing || taskProvider == null) return;
                                  setState(() => _resyncing = true);
                                  await taskProvider.resyncReminderAudio();
                                  if (mounted) setState(() => _resyncing = false);
                                },
                              ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _oemHint(manufacturer),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: pal.textSecondary,
                                    ),
                                  ),
                                ),
                                OutlinedButton(
                                  onPressed: () =>
                                      AlarmAudioService.openFixSetting(
                                          'openOemAutostartSettings'),
                                  child: const Text('Autostart'),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final ok = await settings
                                    .scheduleThirtySecondSpokenReminder();
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      ok
                                          ? 'Test reminder scheduled for 30 seconds from now.'
                                          : 'Enable notification permissions to test.',
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.alarm_add_rounded, size: 18),
                              label: const Text('Test now'),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 14),
                if (lastStatusRaw != 'none')
                  settingsCard(
                    pal,
                    child: Row(
                      children: [
                        Icon(
                          lastStatusRaw == 'spoke'
                              ? Icons.volume_up_rounded
                              : Icons.notifications_active_rounded,
                          color: lastColor,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Last reminder: $lastLabel',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                        Flexible(
                          child: Text(
                            lastReason,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: pal.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 5. APPEARANCE SUB-SCREEN
// ---------------------------------------------------------------------------
class AppearanceSettingsScreen extends StatelessWidget {
  const AppearanceSettingsScreen({super.key});

  Widget _themeOption(
    IkyPalette pal,
    SettingsProvider settings,
    ThemeMode mode,
    String label,
    IconData icon,
  ) {
    final selected = settings.themeMode == mode;
    return Expanded(
      child: Pressable(
        onTap: () => settings.setThemeMode(mode),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: selected ? pal.pillBg : pal.cardSubtle,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? pal.pillBg : pal.border,
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                size: 20,
                color: selected ? pal.pillFg : pal.textPrimary,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: selected ? pal.pillFg : pal.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final settings = context.watch<SettingsProvider>();

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_appearance_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Appearance'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    children: [
                      Row(
                        children: [
                          _themeOption(
                            pal,
                            settings,
                            ThemeMode.light,
                            'Light',
                            Icons.light_mode_rounded,
                          ),
                          const SizedBox(width: 8),
                          _themeOption(
                            pal,
                            settings,
                            ThemeMode.dark,
                            'Dark',
                            Icons.dark_mode_rounded,
                          ),
                          const SizedBox(width: 8),
                          _themeOption(
                            pal,
                            settings,
                            ThemeMode.system,
                            'System',
                            Icons.brightness_auto_rounded,
                          ),
                        ],
                      ),
                      Divider(color: pal.border, height: 22),
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '24-hour time',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            settings.use24HourFormat
                                ? 'Using 24-hour clock (e.g. 14:30)'
                                : 'Using 12-hour clock with AM/PM (default)',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: settings.use24HourFormat,
                          onChanged: settings.setUse24HourFormat,
                        ),
                      ),
                      Divider(color: pal.border, height: 22),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Smooth mode',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: pal.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          settings.isSmoothModeActive
                              ? 'Simplified orb, glows and secondary animations active (${settings.smoothModeLabel}).'
                              : 'Auto detects frame drops (>20% over 3s) and simplifies heavy visuals automatically.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: pal.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          for (final opt in [
                            (
                              mode: SmoothModePreference.auto,
                              label: 'Auto',
                            ),
                            (
                              mode: SmoothModePreference.on,
                              label: 'On',
                            ),
                            (
                              mode: SmoothModePreference.off,
                              label: 'Off',
                            ),
                          ])
                            Expanded(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  right: opt.mode == SmoothModePreference.off
                                      ? 0
                                      : 8,
                                ),
                                child: Pressable(
                                  onTap: () => settings.setSmoothMode(opt.mode),
                                  borderRadius: BorderRadius.circular(14),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 11,
                                    ),
                                    decoration: BoxDecoration(
                                      color: settings.smoothMode == opt.mode
                                          ? pal.pillBg
                                          : pal.cardSubtle,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: settings.smoothMode == opt.mode
                                            ? pal.pillBg
                                            : pal.border,
                                      ),
                                    ),
                                    child: Center(
                                      child: Text(
                                        opt.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: settings.smoothMode == opt.mode
                                              ? pal.pillFg
                                              : pal.textPrimary,
                                        ),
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
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 6. PRIVACY & DATA SUB-SCREEN
// ---------------------------------------------------------------------------
class PrivacySettingsScreen extends StatelessWidget {
  const PrivacySettingsScreen({super.key});

  void _showReturnPolicyPicker(
    BuildContext context,
    IkyPalette pal,
    SettingsProvider settings,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            Text(
              'Start a new chat when I return',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: pal.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Previous chats stay saved under Conversations. Active voice or live sessions are never interrupted.',
              style: TextStyle(fontSize: 13, color: pal.textSecondary),
            ),
            const SizedBox(height: 12),
            for (final policy in ReturnNewChatPolicy.values)
              RadioListTile<ReturnNewChatPolicy>(
                value: policy,
                groupValue: settings.returnNewChatPolicy,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  policy.label,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: pal.textPrimary,
                  ),
                ),
                onChanged: (val) async {
                  if (val == null) return;
                  await settings.setReturnNewChatPolicy(val);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showWhatIkySharesSheet(BuildContext context, IkyPalette pal) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 28),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'What Iky shares',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: pal.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '• Messages go directly to Google Gemini using your own key to generate replies.\n'
                '• Short snippets of your saved memories are sent with your question so Iky answers personally; all memories stay on this phone.\n'
                '• Reply text is sent to ElevenLabs only if you add a voice key.\n'
                '• Email and calendar data are read on the phone and only sent to Gemini when you ask about them.\n'
                '• Optional "Hey Iky" wake word audio stays 100% on-device; nothing is recorded or sent until you trigger it.\n'
                '• Feedback reports are sent only when you tap Send: your message, optional screenshot, and (if toggled on) scrubbed app version, device model, speed, and permission status — never chats, keys, emails, or names.\n'
                '• No analytics, and no ads.',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: pal.textPrimary,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Got it'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final settings = context.watch<SettingsProvider>();
    final chat = context.read<ChatProvider>();

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_privacy_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Privacy & Data'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    children: [
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'App Lock',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Require fingerprint or PIN when opening Iky',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: settings.appLockEnabled,
                          onChanged: (v) async {
                            final ok = await settings.toggleAppLock(v);
                            if (!ok && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Device authentication is not set up.',
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                      ),
                      Divider(color: pal.border, height: 18),
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Hide content in recent apps',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Blanks Iky from Android app switcher previews',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: settings.hideRecentsToggle,
                          onChanged: settings.toggleHideRecentsPreview,
                        ),
                      ),
                      Divider(color: pal.border, height: 18),
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.shield_outlined),
                          title: const Text(
                            'What Iky shares',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            'Plain-language privacy summary',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _showWhatIkySharesSheet(context, pal),
                        ),
                      ),
                      Divider(color: pal.border, height: 18),
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.forum_outlined),
                          title: Text(
                            'Start a new chat when I return',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            settings.returnNewChatPolicy.label,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () =>
                              _showReturnPolicyPicker(context, pal, settings),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    'Danger zone',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                      color: AppColors.danger,
                    ),
                  ),
                ),
                settingsCard(
                  pal,
                  child: Column(
                    children: [
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.delete_sweep_outlined,
                            color: AppColors.danger,
                          ),
                          title: const Text(
                            'Clear chat history',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppColors.danger,
                            ),
                          ),
                          subtitle: Text(
                            'Keeps tasks, memories, and connected accounts',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          onTap: () async {
                            final confirm = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: pal.card,
                                title: const Text('Clear all conversations?'),
                                content: const Text(
                                  'Your messages will be deleted. Iky will still remember your saved facts (manage in Settings -> Memory).',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('Cancel'),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text(
                                      'Clear',
                                      style: TextStyle(color: AppColors.danger),
                                    ),
                                  ),
                                ],
                              ),
                            );
                            if (confirm == true) {
                              await chat.clearAllChats();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Chat history cleared'),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                      ),
                      Divider(color: pal.border, height: 18),
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.delete_forever_outlined,
                            color: AppColors.danger,
                          ),
                          title: const Text(
                            'Delete all my data',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppColors.danger,
                            ),
                          ),
                          subtitle: Text(
                            'Erases database, keys, memories, audio, and restarts onboarding',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          onTap: () async {
                            final confirm = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: pal.card,
                                title: const Text('Delete all my data?'),
                                content: const Text(
                                  'This removes all tasks, memories, chat history, keys, and cached audio from this phone.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('Cancel'),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text(
                                      'Delete Everything',
                                      style: TextStyle(color: AppColors.danger),
                                    ),
                                  ),
                                ],
                              ),
                            );
                            if (confirm == true && context.mounted) {
                              await context
                                  .read<WakeWordService?>()
                                  ?.wipeForDataReset();
                              await settings.deleteAllUserData();
                              if (context.mounted) {
                                Navigator.of(context)
                                    .popUntil((route) => route.isFirst);
                              }
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 7. UPDATES & ABOUT SUB-SCREEN (Phase 4 full in-app updater UI)
// ---------------------------------------------------------------------------
class UpdatesAboutScreen extends StatefulWidget {
  final bool autoCheckOnOpen;

  const UpdatesAboutScreen({super.key, this.autoCheckOnOpen = false});

  @override
  State<UpdatesAboutScreen> createState() => _UpdatesAboutScreenState();
}

class _UpdatesAboutScreenState extends State<UpdatesAboutScreen>
    with WidgetsBindingObserver {
  int _versionTapCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.autoCheckOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<AppUpdaterService?>()?.checkForUpdates();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      final updater = context.read<AppUpdaterService?>();
      if (updater?.downloadStage == ApkDownloadStage.needsInstallPermission) {
        updater!.launchDownloadedInstaller();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _buildUpdaterCard(
    BuildContext context,
    IkyPalette pal,
    AppUpdaterService updater,
  ) {
    final stage = updater.downloadStage;
    final hasUpdate = updater.hasAvailableUpdate;
    final isChecking = updater.status == UpdateCheckStatus.checking;
    final release = updater.latestRelease;

    return settingsCard(
      pal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                hasUpdate
                    ? Icons.system_update_rounded
                    : Icons.verified_outlined,
                color: hasUpdate ? AppColors.statusPaused : AppColors.statusActive,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  hasUpdate && release != null
                      ? 'Update available: v${release.version}'
                      : 'App Updates',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
              ),
              if (updater.isVersionSkipped && hasUpdate)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: pal.cardSubtle,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    'Skipped',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: pal.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            updater.statusMessage.isNotEmpty
                ? updater.statusMessage
                : 'Current version: v${updater.currentVersion} (${updater.buildNumber})',
            style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
          ),
          if (updater.lastCheckedAt != null) ...[
            const SizedBox(height: 4),
            Text(
              'Last checked: ${TimeFormatter.formatDateTimeTime(updater.lastCheckedAt!)}',
              style: TextStyle(fontSize: 12, color: pal.textTertiary),
            ),
          ],

          if (hasUpdate &&
              release != null &&
              release.releaseNotes.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: pal.cardSubtle,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: pal.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "What's new",
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    release.releaseNotes,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: pal.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (stage == ApkDownloadStage.downloading ||
              stage == ApkDownloadStage.verifying) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: stage == ApkDownloadStage.verifying
                    ? null
                    : updater.downloadProgress,
                minHeight: 8,
                backgroundColor: pal.cardSubtle,
                color: AppColors.pastelTeal,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              stage == ApkDownloadStage.verifying
                  ? 'Verifying SHA-256 checksum...'
                  : 'Downloading ${updater.downloadedAssetName ?? 'update'} (${(updater.downloadProgress * 100).round()}%)',
              style: TextStyle(fontSize: 12, color: pal.textSecondary),
            ),
          ],

          if (stage == ApkDownloadStage.error) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppColors.danger.withValues(alpha: 0.4),
                ),
              ),
              child: Text(
                updater.downloadError ??
                    'Update verification failed. Download directly from GitHub Releases instead.',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.danger,
                ),
              ),
            ),
          ],

          if (stage == ApkDownloadStage.needsInstallPermission) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: pal.yellowTint,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: pal.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Allow "Install unknown apps" for Iky so the installer can open, then come back to Iky.',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ElevatedButton(
                    onPressed: updater.openUnknownAppSourcesSettings,
                    child: const Text('Allow installs from Iky'),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: isChecking
                    ? null
                    : () => updater.checkForUpdates(forceRefresh: true),
                icon: isChecking
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: Text(
                  isChecking
                      ? 'Checking...'
                      : (updater.status == UpdateCheckStatus.unknown ||
                              updater.status == UpdateCheckStatus.offline ||
                              updater.status == UpdateCheckStatus.rateLimited)
                          ? 'Retry'
                          : 'Check for updates',
                ),
              ),
              if (hasUpdate &&
                  stage != ApkDownloadStage.downloading &&
                  stage != ApkDownloadStage.verifying)
                ElevatedButton.icon(
                  onPressed: () async {
                    if (stage == ApkDownloadStage.readyToInstall) {
                      await updater.launchDownloadedInstaller();
                    } else {
                      await updater.downloadAndInstallUpdate();
                    }
                  },
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: Text(
                    stage == ApkDownloadStage.readyToInstall
                        ? 'Install update'
                        : 'Download update',
                  ),
                ),
              if (hasUpdate && !updater.isVersionSkipped) ...[
                OutlinedButton(
                  onPressed: updater.remindMeLater,
                  child: const Text('Remind me later'),
                ),
                TextButton(
                  onPressed: updater.skipThisVersion,
                  child: const Text('Skip this version'),
                ),
              ],
              if (release != null)
                TextButton(
                  onPressed: updater.openReleaseNotes,
                  child: const Text('View release notes'),
                ),
              if (updater.checksumAsset != null)
                TextButton.icon(
                  onPressed: () async {
                    final sum = await updater.fetchChecksumText();
                    if (!context.mounted) return;
                    if (sum == null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Could not fetch checksums.'),
                        ),
                      );
                      return;
                    }
                    await Clipboard.setData(ClipboardData(text: sum));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Checksum copied')),
                    );
                  },
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy checksum'),
                ),
              OutlinedButton.icon(
                onPressed: updater.openReleasesPage,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Open release page'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final link = updater.bestDownloadUrl;
                  await Clipboard.setData(ClipboardData(text: link));
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Download link copied')),
                  );
                },
                icon: const Icon(Icons.link_rounded, size: 16),
                label: const Text('Copy download link'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final updater = context.watch<AppUpdaterService?>();
    final settings = context.read<SettingsProvider>();
    final versionLabel = updater != null
        ? 'v${updater.currentVersion} (${updater.buildNumber})'
        : 'v2.2.6 (225)';

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_updates_about_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Updates & About'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (updater != null) ...[
                  _buildUpdaterCard(context, pal, updater),
                  const SizedBox(height: 18),
                ],
                settingsCard(
                  pal,
                  child: Column(
                    children: [
                      Row(
                        children: [
                          const IkyLogo(size: 40),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Iky',
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                    color: pal.textPrimary,
                                  ),
                                ),
                                GestureDetector(
                                  onTap: () {
                                    _versionTapCount++;
                                    if (_versionTapCount >= 7) {
                                      _versionTapCount = 0;
                                      showDiagnosticLogSheet(context, pal);
                                    }
                                  },
                                  child: Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 4),
                                    child: Text(
                                      versionLabel,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: pal.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuButton<String>(
                            tooltip: 'More options',
                            icon: Icon(Icons.more_vert_rounded,
                                color: pal.textSecondary),
                            onSelected: (val) async {
                              if (val == 'copy_info') {
                                final svc = context.read<FeedbackService?>() ??
                                    FeedbackService();
                                final info = await svc.buildAppInfoSummary(
                                  updater: updater,
                                );
                                await Clipboard.setData(
                                    ClipboardData(text: info));
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Copied: $info')),
                                  );
                                }
                              } else if (val == 'replay') {
                                settings.replayOnboarding();
                              } else if (val == 'releases') {
                                await launchUrl(
                                  Uri.parse(AppUpdaterService.releasesPageUrl),
                                  mode: LaunchMode.externalApplication,
                                );
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem<String>(
                                value: 'copy_info',
                                child: Text('Copy app info'),
                              ),
                              PopupMenuItem<String>(
                                value: 'replay',
                                child: Text('Replay Welcome Guide'),
                              ),
                              PopupMenuItem<String>(
                                value: 'releases',
                                child: Text('View Releases on GitHub'),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => showWhatsNewFullScreenSheet(context),
                          icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                          label: const Text("What's new"),
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 8. DEVICE ACTIONS SUB-SCREEN (Lock screen + uninstall guidance)
// ---------------------------------------------------------------------------
class DeviceActionsSettingsScreen extends StatelessWidget {
  const DeviceActionsSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final actions = context.watch<DeviceActionService>();

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_device_actions_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Device actions'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.phonelink_lock_rounded,
                            color: actions.deviceAdminActive
                                ? AppColors.statusActive
                                : pal.textSecondary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Lock phone screen',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: pal.textPrimary,
                                  ),
                                ),
                                Text(
                                  actions.deviceAdminActive
                                      ? 'Active — say "lock the screen" anytime'
                                      : 'Permission needed to lock screen',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: actions.deviceAdminActive
                                        ? AppColors.statusActive
                                        : pal.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (!actions.deviceAdminActive)
                            ElevatedButton.icon(
                              onPressed: actions.requestPermission,
                              icon: const Icon(Icons.verified_user_outlined, size: 18),
                              label: const Text('Enable Screen Lock'),
                            )
                          else ...[
                            ElevatedButton.icon(
                              onPressed: () async {
                                final res = await actions.lockScreen();
                                if (!res.ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(res.message)),
                                  );
                                }
                              },
                              icon: const Icon(Icons.lock_rounded, size: 18),
                              label: const Text('Test Lock Now'),
                            ),
                            OutlinedButton(
                              onPressed: actions.deactivatePermission,
                              child: const Text('Turn Off Admin'),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 10),
                      Divider(color: pal.border, height: 18),
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Ask before locking',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Show a confirmation card instead of locking right away',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: actions.askBeforeLocking,
                          onChanged: actions.setAskBeforeLocking,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'How to uninstall later',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Android requires deactivating Device Admin before uninstalling Iky. Tap "Turn Off Admin" above, or open Android Settings -> Security -> Device admin apps and turn off Iky first.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          color: pal.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 9. WAKE WORD SUB-SCREEN ("Hey Iky" optional offline wake word)
// ---------------------------------------------------------------------------
class WakeWordSettingsScreen extends StatefulWidget {
  const WakeWordSettingsScreen({super.key});

  @override
  State<WakeWordSettingsScreen> createState() => _WakeWordSettingsScreenState();
}

class _WakeWordSettingsScreenState extends State<WakeWordSettingsScreen> {
  final TextEditingController _keyController = TextEditingController();
  bool _obscure = true;
  bool _saving = false;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _saveKey() async {
    final clean = _keyController.text.trim();
    if (clean.isEmpty) return;
    setState(() => _saving = true);
    try {
      await context.read<SecretStoreService>().savePicovoiceAccessKey(clean);
      _keyController.clear();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Picovoice AccessKey saved')),
        );
      }
      if (mounted) {
        final wake = context.read<WakeWordService>();
        if (wake.enabled) {
          await wake.startListeningIfConfigured();
        }
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Color _statusColor(IkyPalette pal, WakeWordStatus status) {
    switch (status) {
      case WakeWordStatus.listening:
        return AppColors.statusActive;
      case WakeWordStatus.pausedForSpeech:
        return AppColors.pastelPurple;
      case WakeWordStatus.needsKey:
      case WakeWordStatus.needsRestart:
        return AppColors.statusPaused;
      case WakeWordStatus.stoppedByAndroid:
      case WakeWordStatus.error:
        return AppColors.danger;
      case WakeWordStatus.off:
        return pal.textSecondary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final wake = context.watch<WakeWordService>();
    final secrets = context.watch<SecretStoreService>();
    final sColor = _statusColor(pal, wake.status);

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_wake_word_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Hey Iky wake word'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Listen for "Hey Iky"',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'Off by default · Opens Iky Live hands-free',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: wake.enabled,
                          onChanged: (v) async {
                            final res = await wake.setEnabled(v);
                            if (!res.ok && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(res.message)),
                              );
                            }
                          },
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: sColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: sColor.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          'Status: ${wake.statusLabel}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: sColor,
                          ),
                        ),
                      ),
                      if (wake.lastError != null &&
                          wake.lastError!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          wake.lastError!,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.danger,
                          ),
                        ),
                      ],
                      if (wake.status == WakeWordStatus.stoppedByAndroid ||
                          wake.status == WakeWordStatus.needsRestart) ...[
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: wake.startListeningIfConfigured,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Restart Wake Word'),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Text(
                        'Audio stays on-device. Nothing is recorded or sent unless the wake word triggers Iky Live.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: pal.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Setup (Picovoice)',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '1. Sign in at console.picovoice.ai and copy your free AccessKey.\n'
                        '2. Under Porcupine Wake Word, train "Hey Iky" for Android and download the .ppn file.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          color: pal.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: () => launchUrl(
                          Uri.parse('https://console.picovoice.ai/'),
                          mode: LaunchMode.externalApplication,
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 17),
                        label: const Text('Open Picovoice Console'),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        secrets.hasPicovoiceKey
                            ? 'AccessKey saved (${secrets.maskedPicovoiceKey})'
                            : 'Picovoice AccessKey',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _keyController,
                        obscureText: _obscure,
                        decoration: InputDecoration(
                          hintText: 'Paste Picovoice AccessKey',
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                            onPressed: () =>
                                setState(() => _obscure = !_obscure),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ElevatedButton(
                            onPressed: _saving ? null : _saveKey,
                            child: Text(_saving ? 'Saving...' : 'Save Key'),
                          ),
                          if (secrets.hasPicovoiceKey)
                            OutlinedButton(
                              onPressed: () async {
                                await secrets.removePicovoiceAccessKey();
                                await wake.setEnabled(false);
                              },
                              child: const Text('Remove Key'),
                            ),
                        ],
                      ),
                      Divider(color: pal.border, height: 22),
                      Text(
                        wake.hasKeywordFile
                            ? 'Keyword file: ${wake.keywordName}'
                            : 'No .ppn file selected yet',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final res = await wake.pickKeywordFile();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(res.message)),
                            );
                          }
                        },
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                        label: const Text('Choose .ppn file'),
                      ),
                      Material(
                        color: Colors.transparent,
                        child: Theme(
                          data: Theme.of(context).copyWith(
                            dividerColor: Colors.transparent,
                          ),
                          child: ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text(
                            'Advanced',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: pal.textSecondary,
                            ),
                          ),
                          children: [
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Detection sensitivity (${(wake.sensitivity * 100).round()}%)',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                            ),
                            Slider(
                              value: wake.sensitivity,
                              min: 0.2,
                              max: 0.9,
                              divisions: 7,
                              onChanged: (v) => wake.setSensitivity(v),
                            ),
                          ],
                        ),
                      ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                settingsCard(
                  pal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Battery & OEM reliability',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: pal.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'While active, Android shows a persistent notification so the system does not kill background listening. Allow unrestricted battery usage in Android App Info for reliable wake detection.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          color: pal.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => openAppSettings(),
                        icon: const Icon(Icons.battery_saver_rounded, size: 18),
                        label: const Text('Battery & App Settings'),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
