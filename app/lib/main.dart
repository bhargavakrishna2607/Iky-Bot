import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'services/feedback_service.dart';
import 'package:provider/provider.dart';
import 'providers/chat_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/task_provider.dart';
import 'screens/main_navigation.dart';
import 'screens/onboarding_screen.dart';
import 'services/alarm_audio_service.dart';
import 'services/app_updater_service.dart';
import 'services/background_worker.dart';
import 'services/briefing_service.dart';
import 'services/calendar_service.dart';
import 'services/device_action_service.dart';
import 'services/diagnostic_log_service.dart';
import 'services/email_service.dart';
import 'services/gemini_agent_service.dart';
import 'services/google_auth_service.dart';
import 'services/local_db_service.dart';
import 'services/local_notification_service.dart';
import 'services/memory_service.dart';
import 'services/secret_store_service.dart';
import 'services/voice_service.dart';
import 'services/wake_word_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'utils/perf_probe.dart';
import 'utils/performance_tracker.dart';
import 'utils/startup_trace.dart';
import 'widgets/iky_intro_overlay.dart';
import 'widgets/iky_logo.dart';
import 'widgets/pressable.dart';

final GlobalKey<ScaffoldMessengerState> ikyMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  StartupTrace.instance.startProcess();

  final secretStore = SecretStoreService();
  final updaterService = AppUpdaterService();
  final feedbackService = FeedbackService();
  CrashReportStore.instance.installGlobalHandlers();
  final dbService = LocalDbService(secrets: secretStore);
  final googleAuthService = GoogleAuthService(secretStore);
  final emailService =
      EmailService(secretStore, googleAuth: googleAuthService);
  final calendarService =
      CalendarService(secretStore, googleAuth: googleAuthService);
  final briefingService =
      BriefingService(dbService, emailService, calendarService);
  final voiceService = VoiceService(secretStore);
  final memoryService = MemoryService(db: dbService, secrets: secretStore);
  final deviceActionService = DeviceActionService();
  final wakeWordService = WakeWordService(secretStore);

  void showSnackHint(String msg) {
    ikyMessengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  voiceService.onVoiceUnavailable = showSnackHint;
  voiceService.onVolumeHint = showSnackHint;

  final localNotificationService = LocalNotificationService();
  final agentService = GeminiAgentService(
    secrets: secretStore,
    db: dbService,
    email: emailService,
    calendar: calendarService,
    notifications: localNotificationService,
    voice: voiceService,
    briefing: briefingService,
    deviceActions: deviceActionService,
  );

  final settingsProvider = SettingsProvider(
    secrets: secretStore,
    db: dbService,
    email: emailService,
    googleAuth: googleAuthService,
    calendar: calendarService,
    voice: voiceService,
    notifications: localNotificationService,
    skipPlatformInit: false,
    autoInit: false,
  );

  localNotificationService.onNotificationTap = (payload) {
    if (payload != null &&
        payload.contains('briefing') &&
        voiceService.readUpdatesAloud) {
      briefingService
          .buildTodayBriefing(
            userName: settingsProvider.userName,
            spokenName: settingsProvider.spokenName,
          )
          .then((b) => voiceService.speak(b.speechText));
    }
  };

  agentService.getUserName = () => settingsProvider.userName;
  agentService.getSpokenName = () => settingsProvider.spokenName;
  agentService.getDefaultTodoReminderHhMm =
      () => settingsProvider.defaultTodoReminderHhMm;

  final taskProvider = TaskProvider(
    db: dbService,
    localNotifications: localNotificationService,
    briefingService: briefingService,
    emailService: emailService,
    voiceService: voiceService,
    calendarService: calendarService,
    getUserName: () => settingsProvider.userName,
    getSpokenName: () => settingsProvider.spokenName,
    skipAutoLoad: true,
  );
  taskProvider.getDefaultTodoReminderHhMm =
      () => settingsProvider.defaultTodoReminderHhMm;

  localNotificationService.onTaskDoneFromNotification =
      () => unawaited(taskProvider.loadTasks());

  final chatProvider = ChatProvider(
    db: dbService,
    agent: agentService,
    voiceService: voiceService,
    taskProvider: taskProvider,
    memoryService: memoryService,
    getUserName: () => settingsProvider.userName,
    skipPlatformInit: false,
    autoInit: false,
  );
  memoryService.isLearnEnabled = () => settingsProvider.learnFromChats;
  chatProvider.getReturnNewChatPolicy =
      () => settingsProvider.returnNewChatPolicy;
  chatProvider.onConversationActivity = (convId) {
    unawaited(settingsProvider.unhideRecentOnNewActivity(convId));
  };

  settingsProvider.onProfileNameChanged = () {
    chatProvider.refreshGreetingIfApplicable();
    unawaited(taskProvider.resyncReminderAudio());
  };
  voiceService.onVoiceSelectionChanged = () {
    unawaited(taskProvider.resyncReminderAudio());
  };

  Future<void> bootstrapApp() async {
    await Future.wait<void>([
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]),
      () async {
        PerformanceTracker.instance.ensureStarted();
      }(),
      DiagnosticLogService.instance.initialize(),
      secretStore.initialize(),
      settingsProvider.initialize(),
      deviceActionService.initialize(),
    ]).timeout(const Duration(seconds: 6));

    await dbService.initialize().timeout(const Duration(seconds: 6));
    await Future.wait<void>([
      settingsProvider.syncDbProfileMirror(),
      taskProvider.loadTasks(),
      chatProvider.initialize(),
    ]).timeout(const Duration(seconds: 5));
    StartupTrace.instance.mark('provider_init');
  }

  Future<void> deferredStartup() async {
    try {
      await Future.wait<void>([
        () async {
          await AlarmAudioService.initialize();
        }(),
        () async {
          await localNotificationService.initialize(requestPermissions: false);
          StartupTrace.instance.mark('notification_init');
        }(),
        () async {
          await calendarService.initialize();
        }(),
        () async {
          await BackgroundWorkerService.initializeAndSchedule();
          StartupTrace.instance.mark('workmanager_init');
        }(),
        () async {
          await updaterService.initialize();
          StartupTrace.instance.mark('updater_check', detail: 'init');
          unawaited(
            updaterService.silentAutoCheckOnStartup(
              notificationService: localNotificationService,
            ),
          );
        }(),
      ]);
      unawaited(agentService.discoverFastestModel());
      unawaited(agentService.prewarmTls());
      unawaited(voiceService.prewarmTls());
      unawaited(emailService.prewarmCache());
      unawaited(wakeWordService.initialize());
      unawaited(feedbackService.retryPendingQueue());
      if (secretStore.hasGoogleAuth) {
        unawaited(googleAuthService.restoreSessionSilently());
      }
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Startup',
        'Deferred init warning (${e.runtimeType})',
      );
    }
  }

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: secretStore),
        ChangeNotifierProvider.value(value: updaterService),
        Provider.value(value: feedbackService),
        Provider.value(value: agentService),
        Provider.value(value: dbService),
        Provider.value(value: googleAuthService),
        Provider.value(value: emailService),
        Provider.value(value: calendarService),
        Provider.value(value: briefingService),
        Provider.value(value: memoryService),
        ChangeNotifierProvider.value(value: voiceService),
        ChangeNotifierProvider.value(value: deviceActionService),
        ChangeNotifierProvider.value(value: wakeWordService),
        ChangeNotifierProvider.value(value: localNotificationService),
        ChangeNotifierProvider.value(value: settingsProvider),
        ChangeNotifierProvider.value(value: taskProvider),
        ChangeNotifierProvider.value(value: chatProvider),
      ],
      child: IkyBotApp(
        bootstrap: bootstrapApp,
        deferredBootstrap: deferredStartup,
      ),
    ),
  );
}

class IkyBotApp extends StatefulWidget {
  final Future<void> Function()? bootstrap;
  final Future<void> Function()? deferredBootstrap;
  final bool skipIntro;

  const IkyBotApp({
    super.key,
    this.bootstrap,
    this.deferredBootstrap,
    this.skipIntro = false,
  });

  @override
  State<IkyBotApp> createState() => _IkyBotAppState();
}

class _IkyBotAppState extends State<IkyBotApp> with WidgetsBindingObserver {
  bool _obscureInBackground = false;
  late bool _bootstrapReady;
  late bool _introCompleted;
  String? _bootstrapError;
  bool _deferredScheduled = false;
  bool _interactiveFrameRecorded = false;

  @override
  void initState() {
    super.initState();
    _bootstrapReady = widget.bootstrap == null;
    _introCompleted = widget.skipIntro;
    WidgetsBinding.instance.addObserver(this);
    PerfProbe.instance.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      StartupTrace.instance.mark('first_flutter_frame');
    });
    if (widget.bootstrap != null) {
      _runBootstrap();
    }
  }

  Future<void> _runBootstrap() async {
    if (mounted && _bootstrapError != null) {
      setState(() {
        _bootstrapError = null;
        _bootstrapReady = false;
      });
    }
    try {
      await widget.bootstrap!.call();
      if (mounted) {
        final sErr = context.read<SettingsProvider>().initError;
        if (sErr != null) {
          _bootstrapError = sErr;
        }
      }
    } catch (e) {
      _bootstrapError = 'Could not finish loading (${e.runtimeType}).';
      DiagnosticLogService.instance.log(
        'Startup',
        'Bootstrap error: ${e.runtimeType}',
      );
    }
    if (mounted) {
      setState(() => _bootstrapReady = true);
    }
  }

  void _scheduleDeferredOnce() {
    if (_deferredScheduled || _bootstrapError != null) return;
    _deferredScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_interactiveFrameRecorded) {
        _interactiveFrameRecorded = true;
        StartupTrace.instance.mark('first_interactive_frame');
      }
      if (widget.deferredBootstrap != null) {
        unawaited(widget.deferredBootstrap!.call());
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    final settings = context.read<SettingsProvider>();
    if (state == AppLifecycleState.resumed) {
      try {
        unawaited(context.read<TaskProvider>().refreshOnResumeOrDayChange());
      } catch (_) {}
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      settings.markAppBackgrounded();
      if (settings.hideRecentsPreview && !_obscureInBackground) {
        setState(() => _obscureInBackground = true);
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_obscureInBackground) {
        setState(() => _obscureInBackground = false);
      }
      settings.onAppResumed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeMode =
        context.select<SettingsProvider, ThemeMode>((s) => s.themeMode);
    final prefsLoaded =
        context.select<SettingsProvider, bool>((s) => s.prefsLoaded);
    final initErr =
        context.select<SettingsProvider, String?>((s) => s.initError);
    final isAppLocked =
        context.select<SettingsProvider, bool>((s) => s.isAppLocked);
    final onboardingDone =
        context.select<SettingsProvider, bool>((s) => s.onboardingDone);
    final hideRecents =
        context.select<SettingsProvider, bool>((s) => s.hideRecentsPreview);
    final effectiveError = _bootstrapError ?? initErr;
    final ready = _bootstrapReady && (prefsLoaded || effectiveError != null);

    if (ready && effectiveError == null) {
      _scheduleDeferredOnce();
    }

    return MaterialApp(
      title: 'Iky',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: ikyMessengerKey,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      themeAnimationDuration: const Duration(milliseconds: 280),
      themeAnimationCurve: Curves.easeInOutCubic,
      builder: (context, child) {
        final content = LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth > 460) {
              return Container(
                color: const Color(0xFFEAE5D9),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Container(
                  width: 430,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(32),
                    border: Border.all(
                        color: AppColors.borderLight, width: 1.5),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x1A000000),
                        blurRadius: 28,
                        offset: Offset(0, 12),
                      ),
                    ],
                  ),
                  child: child ?? const SizedBox.shrink(),
                ),
              );
            }
            return child ?? const SizedBox.shrink();
          },
        );
        if (_obscureInBackground && hideRecents) {
          final pal = IkyPalette.of(context);
          return Stack(
            children: [
              content,
              Positioned.fill(
                child: ColoredBox(
                  color: pal.bg,
                  child: const Center(child: IkyLogo(size: 84)),
                ),
              ),
            ],
          );
        }
        return content;
      },
      home: _buildHomeStack(
        ready: ready,
        effectiveError: effectiveError,
        isAppLocked: isAppLocked,
        onboardingDone: onboardingDone,
      ),
    );
  }

  Widget _buildHomeStack({
    required bool ready,
    required String? effectiveError,
    required bool isAppLocked,
    required bool onboardingDone,
  }) {
    final destination = !ready
        ? const _SplashLoader(key: ValueKey('loading'))
        : effectiveError != null
            ? _StartupRecoveryScreen(
                key: const ValueKey('startup_recovery'),
                reason: effectiveError,
                onRetry: _runBootstrap,
              )
            : isAppLocked
                ? const _BiometricLockScreen(key: ValueKey('locked'))
                : onboardingDone
                    ? const MainNavigation(key: ValueKey('main_nav'))
                    : const OnboardingScreen(key: ValueKey('onboarding'));

    if (_introCompleted) return destination;

    // Layer IkyIntroOverlay ON TOP of the live destination so 1400–1800ms
    // genuinely crossfades straight into the Home screen with zero flash.
    return Stack(
      fit: StackFit.expand,
      children: [
        if (ready) destination else const ColoredBox(color: Color(0xFF0E1014)),
        Positioned.fill(
          child: IkyIntroOverlay(
            key: const ValueKey('cold_intro'),
            appReady: ready,
            onFinished: () {
              if (mounted) {
                setState(() => _introCompleted = true);
              }
            },
          ),
        ),
      ],
    );
  }
}

class _StartupRecoveryScreen extends StatelessWidget {
  final String reason;
  final VoidCallback onRetry;

  const _StartupRecoveryScreen({
    super.key,
    required this.reason,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    return Scaffold(
      backgroundColor: pal.bg,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const IkyLogo(size: 84),
              const SizedBox(height: 22),
              Text(
                'Starting Iky...',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: pal.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                reason,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
              ),
              const SizedBox(height: 22),
              ElevatedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SplashLoader extends StatelessWidget {
  const _SplashLoader({super.key});

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    return Scaffold(
      backgroundColor: pal.bg,
      body: const Center(child: IkyLogo(size: 82)),
    );
  }
}

class _BiometricLockScreen extends StatefulWidget {
  const _BiometricLockScreen({super.key});

  @override
  State<_BiometricLockScreen> createState() => _BiometricLockScreenState();
}

class _BiometricLockScreenState extends State<_BiometricLockScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<SettingsProvider>().unlockApp();
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    return Scaffold(
      backgroundColor: pal.bg,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const IkyLogo(size: 92),
              const SizedBox(height: 24),
              Text(
                'Iky is Locked',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: pal.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Use your fingerprint or device PIN to continue.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: pal.textSecondary),
              ),
              const SizedBox(height: 28),
              Pressable(
                onTap: () => context.read<SettingsProvider>().unlockApp(),
                borderRadius: BorderRadius.circular(30),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                  decoration: BoxDecoration(
                    color: pal.pillBg,
                    borderRadius: BorderRadius.circular(30),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.fingerprint_rounded, color: pal.pillFg),
                      const SizedBox(width: 8),
                      Text(
                        'Unlock',
                        style: TextStyle(
                          color: pal.pillFg,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
