import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:quick_actions/quick_actions.dart';
import '../providers/chat_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/alarm_audio_service.dart';
import '../services/app_updater_service.dart';
import '../services/briefing_service.dart';
import '../services/device_action_service.dart';
import '../services/feedback_service.dart';
import '../services/google_auth_service.dart';
import '../services/local_db_service.dart';
import '../services/local_notification_service.dart';
import '../services/secret_store_service.dart';
import '../services/voice_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../utils/perf_probe.dart';
import '../utils/performance_tracker.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import '../widgets/whats_new_sheet.dart';
import 'chat_screen.dart';
import 'help_feedback_screen.dart';
import 'home_screen.dart';
import 'iky_live_screen.dart';
import 'settings_screen.dart';
import 'settings_sub_screens.dart';
import 'tasks_screen.dart';

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key});

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  final GlobalKey<ScaffoldMessengerState> _homeMessengerKey =
      GlobalKey<ScaffoldMessengerState>();
  Timer? _briefingCheckTimer;
  String? _spokenDateKey;
  late final List<Widget> _screens;
  late final AnimationController _tabFadeCtrl;
  late final Animation<double> _tabFadeAnim;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _screens = [
      HomeScreen(
        onNavigateTab: _onTabSelected,
        messengerKey: _homeMessengerKey,
      ),
      ChatScreen(onNavigateTab: _onTabSelected),
      const TasksScreen(),
      const SettingsScreen(),
    ];
    _tabFadeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
      value: 1.0,
    );
    _tabFadeAnim = CurvedAnimation(
      parent: _tabFadeCtrl,
      curve: Curves.easeOutCubic,
    );
    _initLauncherShortcuts();
    _briefingCheckTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => _checkForegroundBriefing(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notif = context.read<LocalNotificationService?>();
      final wakeWord = context.read<WakeWordService?>();
      if (wakeWord != null) {
        wakeWord.onWakeWordTriggered = () {
          if (!mounted) return;
          Navigator.of(context).push(
            IkyRoute.push(context, const IkyLiveScreen(autoStartListening: true)),
          );
        };
      }
      if (notif != null) {
        if (notif.pendingOpenUpdate) {
          notif.clearPendingOpenUpdate();
          _openUpdateScreen();
        } else if (notif.pendingOpenChat) {
          notif.clearPendingOpenChat();
          _openChatFromNotification();
        }
        notif.onOpenUpdate = () {
          if (mounted) _openUpdateScreen();
        };
        notif.onNotificationTap = (payload) {
          if (!mounted) return;
          if (payload != null && payload.contains('briefing')) {
            final voice = context.read<VoiceService>();
            final settings = context.read<SettingsProvider>();
            if (voice.readUpdatesAloud) {
              context
                  .read<BriefingService>()
                  .buildTodayBriefing(
                    userName: settings.userName,
                    spokenName: settings.spokenName,
                  )
                  .then((b) => voice.speak(b.speechText));
            }
          }
          _openChatFromNotification();
        };
        notif.onTaskDoneFromNotification = () {
          if (mounted) {
            context.read<TaskProvider>().loadTasks();
          }
        };
      }
      final voice = context.read<VoiceService>();
      voice.onVolumeHint = (msg) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(msg),
              duration: const Duration(seconds: 4),
            ),
          );
      };
      _maybeShowWhatsNewSheet();
      _maybePromptPendingCrash();
      unawaited(_syncNativeReminderState(openChatIfRequested: true));
    });
  }

  Future<void> _syncNativeReminderState({
    bool openChatIfRequested = false,
  }) async {
    if (!mounted) return;
    if (context.read<LocalNotificationService?>()?.isPlatformInitSkipped ==
        true) {
      return;
    }
    try {
      final db = context.read<LocalDbService?>();
      final chat = context.read<ChatProvider?>();
      final tasks = context.read<TaskProvider?>();
      if (db != null) {
        final applied = await AlarmAudioService.syncPendingNativeEvents(db);
        if (applied > 0 && mounted) {
          await chat?.reloadActiveConversation();
          await tasks?.loadTasks();
        }
      }
      if (openChatIfRequested && mounted) {
        final shouldOpenChat = await AlarmAudioService.consumeOpenChatIntent();
        if (shouldOpenChat && mounted) {
          _openChatFromNotification();
          await context
              .read<ChatProvider>()
              .reloadActiveConversation(openLatestIfNone: true);
        }
      }
    } catch (_) {}
  }

  void _openUpdateScreen() {
    if (!mounted) return;
    Navigator.of(context).push(
      IkyRoute.push(context, const UpdatesAboutScreen()),
    );
  }

  Future<void> _maybePromptPendingCrash() async {
    if (!mounted) return;
    final crash = await CrashReportStore.instance.loadPending();
    if (crash == null || !mounted) return;
    final pal = IkyPalette.of(context);
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.card,
        title: const Text('Iky closed unexpectedly'),
        content: const Text(
          'Would you like to send a crash report? Nothing is sent automatically.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Dismiss'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send report'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (send == true) {
      openHelpFeedbackScreen(context, fromCrashPrompt: true);
    } else if (send == false) {
      await CrashReportStore.instance.clearPending();
    }
  }

  Future<void> _maybeShowWhatsNewSheet() async {
    final updater = context.read<AppUpdaterService?>();
    final settings = context.read<SettingsProvider?>();
    if (updater == null ||
        !updater.shouldShowWhatsNew ||
        settings?.onboardingDone != true ||
        !mounted) {
      return;
    }
    await updater.markWhatsNewSeen();
    if (!mounted) return;
    await showWhatsNewFullScreenSheet(
      context,
      onTryItAction: _handleWhatsNewAction,
    );
  }

  void _handleWhatsNewAction(String action) {
    if (!mounted) return;
    switch (action) {
      case 'open_chat':
        _onTabSelected(1);
        break;
      case 'open_live':
        Navigator.of(context).push(
          IkyRoute.push(context, const IkyLiveScreen()),
        );
        break;
      case 'open_reminders':
        context.read<TaskProvider>().setSegment('reminders');
        _onTabSelected(2);
        break;
      case 'open_voice_settings':
        Navigator.of(context).push(
          IkyRoute.push(context, const VoiceSettingsScreen()),
        );
        break;
      case 'open_device_actions':
        Navigator.of(context).push(
          IkyRoute.push(context, const DeviceActionsSettingsScreen()),
        );
        break;
      case 'open_wake_word':
        Navigator.of(context).push(
          IkyRoute.push(context, const WakeWordSettingsScreen()),
        );
        break;
    }
  }

  void _openChatFromNotification() {
    if (!mounted) return;
    unawaited(
      context
          .read<ChatProvider>()
          .reloadActiveConversation(openLatestIfNone: true),
    );
    context.read<TaskProvider>().loadTasks();
    _onTabSelected(1);
  }

  void _initLauncherShortcuts() {
    if (kIsWeb) return;
    try {
      const quickActions = QuickActions();
      quickActions.initialize((type) {
        if (!mounted) return;
        if (type == 'new_task') {
          _onTabSelected(2, openCreateTask: true);
        } else if (type == 'ask_iky') {
          _onTabSelected(1);
        }
      });
      quickActions.setShortcutItems(const <ShortcutItem>[
        ShortcutItem(
          type: 'new_task',
          localizedTitle: 'New task',
          icon: 'ic_launcher',
        ),
        ShortcutItem(
          type: 'ask_iky',
          localizedTitle: 'Ask Iky',
          icon: 'ic_launcher',
        ),
      ]);
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _briefingCheckTimer?.cancel();
    _tabFadeCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      final settings = context.read<SettingsProvider>();
      final chat = context.read<ChatProvider>();
      final elapsed = settings.consumeResumeElapsedForNewChat();
      unawaited(_handleAppResume(settings, chat, elapsed));
    }
  }

  Future<void> _handleAppResume(
    SettingsProvider settings,
    ChatProvider chat,
    Duration? backgroundElapsed,
  ) async {
    settings.refreshCalendarAccess();
    unawaited(
      context.read<DeviceActionService?>()?.refreshStatus() ??
          Future<void>.value(),
    );
    unawaited(
      context.read<WakeWordService?>()?.refreshNativeStatus() ??
          Future<void>.value(),
    );
    await _syncNativeReminderState(openChatIfRequested: true);
    if (!mounted) return;
    unawaited(context.read<TaskProvider>().resyncReminderAudio());
    final resetToNew = await chat.applyNewChatOnReturnIfNeeded(
      policy: settings.returnNewChatPolicy,
      backgroundElapsed: backgroundElapsed,
    );
    if (!resetToNew && mounted) {
      await chat.reloadActiveConversation();
    }
    if (!mounted) return;
    final secrets = context.read<SecretStoreService?>();
    if (secrets != null && secrets.hasGoogleAuth) {
      unawaited(context.read<GoogleAuthService?>()?.restoreSessionSilently());
    }
    _checkForegroundBriefing();
  }

  Future<void> _checkForegroundBriefing() async {
    if (!mounted) return;
    final voiceService = context.read<VoiceService>();
    if (!voiceService.readUpdatesAloud || voiceService.isSpeaking) return;

    final taskProvider = context.read<TaskProvider>();
    final now = DateTime.now();
    final todayKey = '${now.year}-${now.month}-${now.day}';
    if (_spokenDateKey == todayKey) return;

    final briefingTask = taskProvider.tasks.where(
      (t) => t.isActive && t.taskType == 'briefing' && t.timeOfDay != null,
    );
    for (final t in briefingTask) {
      final parts = t.timeOfDay!.split(':');
      final hh = int.tryParse(parts[0]);
      final mm = parts.length > 1 ? int.tryParse(parts[1]) : 0;
      if (hh == now.hour && mm == now.minute) {
        _spokenDateKey = todayKey;
        final settings = context.read<SettingsProvider>();
        final briefing = await context
            .read<BriefingService>()
            .buildTodayBriefing(
              userName: settings.userName,
              spokenName: settings.spokenName,
            );
        await voiceService.speak(briefing.speechText);
        break;
      }
    }
  }

  void _onTabSelected(int index, {bool openCreateTask = false}) {
    const screenNames = ['Home', 'Chat', 'Tasks', 'Settings'];
    if (_currentIndex != index) {
      HapticFeedback.selectionClick();
      _homeMessengerKey.currentState?.clearSnackBars();
      ScaffoldMessenger.maybeOf(context)?.clearSnackBars();
      Stopwatch? sw;
      if (kProfileMode) {
        sw = Stopwatch()..start();
      }
      final smoothActive =
          context.read<SettingsProvider?>()?.isSmoothModeActive ?? false;
      final disableAnims =
          smoothActive || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
      final nextScreen =
          index >= 0 && index < screenNames.length ? screenNames[index] : 'Home';
      PerformanceTracker.instance.setScreen(nextScreen);
      CrashReportStore.instance.recordBreadcrumb(nextScreen, 'tab_open');
      PerformanceTracker.instance.setInteraction(
        'tab_switch',
        ttl: const Duration(milliseconds: 350),
      );
      setState(() => _currentIndex = index);
      if (!disableAnims) {
        _tabFadeCtrl.forward(from: 0.72);
      } else {
        _tabFadeCtrl.value = 1.0;
      }
      if (kProfileMode && sw != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          sw!.stop();
          PerfProbe.instance.recordTabSwitch(index, sw.elapsedMilliseconds);
        });
      }
    }
    if (openCreateTask && index == 2) {
      context.read<TaskProvider>().setSegment('todo');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          TasksScreen.showCreateSheet(context, todoMode: true);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final disableAnims =
        (context.select<SettingsProvider?, bool>(
              (s) => s?.isSmoothModeActive ?? false,
            )) ||
            (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    final showUpdateDot = context.select<AppUpdaterService?, bool>(
      (u) => u?.showSettingsDot ?? false,
    );

    const navItems = [
      (icon: Icons.home_rounded, label: 'Home'),
      (icon: Icons.chat_bubble_rounded, label: 'Chat'),
      (icon: Icons.check_circle_rounded, label: 'Tasks'),
      (icon: Icons.settings_rounded, label: 'Settings'),
    ];
    const double activeWeight = 1.7;
    const double inactiveWeight = 1.0;
    const double totalWeight = activeWeight + (3 * inactiveWeight);

    return PopScope(
      canPop: _currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _currentIndex != 0) {
          _onTabSelected(0);
        }
      },
      child: Scaffold(
        backgroundColor: pal.bg,
        body: FadeTransition(
          opacity: _tabFadeAnim,
          child: IndexedStack(
            index: _currentIndex,
            children: List.generate(_screens.length, (i) {
              return TickerMode(
                enabled: _currentIndex == i,
                child: RepaintBoundary(child: _screens[i]),
              );
            }),
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            padding: const EdgeInsets.all(6),
            height: 64,
            decoration: BoxDecoration(
              color: pal.card,
              borderRadius: BorderRadius.circular(32),
              border: Border.all(color: pal.border, width: 1.2),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final unit = constraints.maxWidth / totalWeight;
                final pillWidth = unit * activeWeight;
                final pillLeft = _currentIndex * unit;

                return Stack(
                  children: [
                    AnimatedPositioned(
                      duration: disableAnims
                          ? Duration.zero
                          : const Duration(milliseconds: 280),
                      curve: Curves.easeOutBack,
                      left: pillLeft,
                      top: 0,
                      bottom: 0,
                      width: pillWidth,
                      child: Container(
                        decoration: BoxDecoration(
                          color: pal.pillBg,
                          borderRadius: BorderRadius.circular(26),
                        ),
                      ),
                    ),
                    Row(
                      children: List.generate(navItems.length, (index) {
                        final active = _currentIndex == index;
                        final item = navItems[index];
                        return Expanded(
                          flex: active ? 170 : 100,
                          child: Pressable(
                            enableHaptic: false,
                            onTap: () => _onTabSelected(index),
                            borderRadius: BorderRadius.circular(26),
                            child: SizedBox(
                              height: double.infinity,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    AnimatedScale(
                                      scale: active ? 1.06 : 0.96,
                                      duration: disableAnims
                                          ? Duration.zero
                                          : const Duration(milliseconds: 220),
                                      curve: Curves.easeOutBack,
                                      child: Stack(
                                        clipBehavior: Clip.none,
                                        children: [
                                          Icon(
                                            item.icon,
                                            size: 18,
                                            color: active
                                                ? pal.pillFg
                                                : pal.textSecondary,
                                          ),
                                          if (index == 3 && showUpdateDot)
                                            Positioned(
                                              right: -3,
                                              top: -2,
                                              child: Container(
                                                width: 8,
                                                height: 8,
                                                decoration:
                                                    const BoxDecoration(
                                                  color: AppColors.danger,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (active) ...[
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                            item.label,
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              color: pal.pillFg,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
