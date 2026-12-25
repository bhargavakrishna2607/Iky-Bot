import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/screens/memory_screen.dart';
import 'package:iky_bot/screens/settings_screen.dart';
import 'package:iky_bot/screens/tasks_screen.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/local_notification_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_colors.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:iky_bot/widgets/iky_intro_overlay.dart';
import 'package:iky_bot/widgets/voice_orb_widget.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.0.9 Part 6 - Design, Motion & Home Top Spacing', () {
    test('Midnight Charcoal + Lavender/Mint palette and trimmed 2-weight Poppins assets', () {
      expect(AppColors.darkBackground, const Color(0xFF0E1014));
      expect(AppColors.darkCard, const Color(0xFF171A21));
      expect(AppColors.pastelPurple, const Color(0xFF9E8CFC));
      expect(AppColors.pastelTeal, const Color(0xFF6EE7C8));
      expect(AppColors.creamBackground, const Color(0xFFF7F5EF));

      final fontsDir = Directory('assets/fonts');
      if (fontsDir.existsSync()) {
        final files = fontsDir
            .listSync()
            .whereType<File>()
            .map((f) => f.uri.pathSegments.last)
            .toList();
        expect(files.length, 2);
        expect(files, containsAll(['Poppins-Regular.ttf', 'Poppins-SemiBold.ttf']));
      }
    });

    testWidgets('IkyIntroOverlay choreographs full ~2.8s animation before exiting',
        (tester) async {
      bool done = false;
      const overlay = IkyIntroOverlay(
        appReady: true,
        onFinished: _noop,
      );
      expect(overlay.duration.inMilliseconds, inInclusiveRange(2600, 3000));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: IkyIntroOverlay(
            appReady: true,
            onFinished: () => done = true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1500));
      expect(done, isFalse);
      expect(find.text('Iky'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1400));
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });

    testWidgets(
        'HomeScreen header has compact top padding without SliverAppBar gap and launches Iky Live via Hero orb at 1.3x dark mode',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      voice.micPermissionOverride = () async => false;
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final tp = TaskProvider(
        db: db,
        voiceService: voice,
        skipAutoLoad: true,
      );
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        notifications: notifs,
        skipPlatformInit: true,
      );
      final briefing = BriefingService(db, email, cal);
      final updater = AppUpdaterService(skipPlatformInit: true);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: voice),
            ChangeNotifierProvider.value(value: updater),
            Provider.value(value: briefing),
            Provider.value(value: db),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: ThemeMode.dark,
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                textScaler: const TextScaler.linear(1.3),
              ),
              child: child!,
            ),
            home: const HomeScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      // Header sits neatly near the top without oversized gap below the date row
      final helloBox = tester.getRect(find.text('Hello!'));
      final dateStr = DateFormat('dd.MM').format(DateTime.now());
      final dateBox = tester.getRect(find.text(dateStr));
      final emailBannerBox =
          tester.getRect(find.text('Link your email for inbox updates & drafts'));
      expect(helloBox.top, lessThan(48));
      expect(emailBannerBox.top - dateBox.bottom, lessThan(44));
      expect(find.byType(SliverAppBar), findsNothing);
      expect(find.text('Iky Live'), findsOneWidget);
      expect(find.byType(IkyOrb), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Tap Hero orb / Iky Live opens IkyLiveScreen cleanly
      await tester.tap(find.byType(IkyOrb));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(find.byKey(const Key('iky_live_keyboard_btn')), findsOneWidget);

      await db.close();
    });

    testWidgets('Tasks, Memory, and Settings screens render at 1.3x scale cleanly without overflow',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final tp = TaskProvider(
        db: db,
        voiceService: voice,
        skipAutoLoad: true,
      );
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        notifications: notifs,
        skipPlatformInit: true,
      );
      final updater = AppUpdaterService(skipPlatformInit: true);

      for (final screen in const <Widget>[
        TasksScreen(),
        MemoryScreen(),
        SettingsScreen(),
      ]) {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: tp),
              ChangeNotifierProvider.value(value: cp),
              ChangeNotifierProvider.value(value: voice),
              ChangeNotifierProvider.value(value: notifs),
              ChangeNotifierProvider.value(value: updater),
              Provider.value(value: db),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.3),
                ),
                child: child!,
              ),
              home: screen,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);
      }

      await db.close();
    });
  });
}

void _noop() {}
