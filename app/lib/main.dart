import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'services/diagnostic_log_service.dart';
import 'services/email_service.dart';
import 'services/gemini_agent_service.dart';
import 'services/google_auth_service.dart';
import 'services/local_db_service.dart';
import 'services/local_notification_service.dart';
import 'services/memory_service.dart';
import 'services/secret_store_service.dart';
import 'services/voice_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'utils/perf_probe.dart';
import 'widgets/iky_intro_overlay.dart';
import 'widgets/iky_logo.dart';
import 'widgets/pressable.dart';

final GlobalKey<ScaffoldMessengerState> ikyMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  final secretStore = SecretStoreService();
  final updaterService = AppUpdaterService();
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
  );

  final settingsProvider = SettingsProvider(
    secrets: secretStore,
    db: dbService,
    email: emailService,
    googleAuth: googleAuthService,
    calendar: calendarService,
    voice: voiceService,
    notifications: localNotificationService,
    skipPlatformInit: true,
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
    skipPlatformInit: true,
  );
  memoryService.isLearnEnabled = () => settingsProvider.learnFromChats;

  settingsProvider.onProfileNameChanged = chatProvider.refreshGreetingIfApplicable;

  Future<void> bootstrapApp() async {
    await Future.wait<void>([
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]),
      DiagnosticLogService.instance.initialize(),
      secretStore.initialize(),
      updaterService.initialize(),
      AlarmAudioService.initialize(),
    ]);
    await dbService.initialize();
    await Future.wait<void>([
      localNotificationService.initialize(requestPermissions: false),
      BackgroundWorkerService.initializeAndSchedule(),
      settingsProvider.initialize(),
      taskProvider.loadTasks(),
      chatProvider.initialize(),
    ]);
    unawaited(agentService.discoverFastestModel());
    unawaited(
      updaterService.silentAutoCheckOnStartup(
        notificationService: localNotificationService,
      ),
    );
    if (secretStore.hasGoogleAuth) {
      unawaited(googleAuthService.restoreSessionSilently());
    }
  }

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: secretStore),
        ChangeNotifierProvider.value(value: updaterService),
        Provider.value(value: agentService),
        Provider.value(value: dbService),
        Provider.value(value: googleAuthService),
        Provider.value(value: emailService),
        Provider.value(value: calendarService),
        Provider.value(value: briefingService),
        Provider.value(value: memoryService),
        ChangeNotifierProvider.value(value: voiceService),
        ChangeNotifierProvider.value(value: localNotificationService),
        ChangeNotifierProvider.value(value: settingsProvider),
        ChangeNotifierProvider.value(value: taskProvider),
        ChangeNotifierProvider.value(value: chatProvider),
      ],
      child: IkyBotApp(bootstrap: bootstrapApp),
    ),
  );
}

class IkyBotApp extends StatefulWidget {
  final Future<void> Function()? bootstrap;
  final bool skipIntro;

  const IkyBotApp({
    super.key,
    this.bootstrap,
    this.skipIntro = false,
  });

  @override
  State<IkyBotApp> createState() => _IkyBotAppState();
}

class _IkyBotAppState extends State<IkyBotApp> with WidgetsBindingObserver {
  bool _obscureInBackground = false;
  late bool _bootstrapReady;
  late bool _introCompleted;

  @override
  void initState() {
    super.initState();
    _bootstrapReady = widget.bootstrap == null;
    _introCompleted = widget.skipIntro;
    WidgetsBinding.instance.addObserver(this);
    PerfProbe.instance.start();
    if (widget.bootstrap != null) {
      _runBootstrap();
    }
  }

  Future<void> _runBootstrap() async {
    try {
      await widget.bootstrap!.call();
    } catch (_) {
      // Proceed cleanly even if an optional initialization throws.
    }
    if (mounted) {
      setState(() => _bootstrapReady = true);
    }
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
    final isAppLocked =
        context.select<SettingsProvider, bool>((s) => s.isAppLocked);
    final onboardingDone =
        context.select<SettingsProvider, bool>((s) => s.onboardingDone);
    final hideRecents =
        context.select<SettingsProvider, bool>((s) => s.hideRecentsPreview);
    final ready = _bootstrapReady && prefsLoaded;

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
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 240),
        layoutBuilder: (currentChild, previousChildren) =>
            currentChild ?? const SizedBox.shrink(),
        child: !_introCompleted
            ? IkyIntroOverlay(
                key: const ValueKey('cold_intro'),
                appReady: ready,
                onFinished: () {
                  if (mounted) {
                    setState(() => _introCompleted = true);
                  }
                },
              )
            : !ready
                ? const _SplashLoader(key: ValueKey('loading'))
                : isAppLocked
                    ? const _BiometricLockScreen(key: ValueKey('locked'))
                    : onboardingDone
                        ? const MainNavigation(key: ValueKey('main_nav'))
                        : const OnboardingScreen(key: ValueKey('onboarding')),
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
