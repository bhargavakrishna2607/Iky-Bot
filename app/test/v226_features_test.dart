import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/memory_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrapHome({
  required LocalDbService db,
  required TaskProvider tasks,
  required SettingsProvider settings,
  required ChatProvider chat,
  required VoiceService voice,
  required BriefingService briefing,
  double textScale = 1.0,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: tasks),
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: chat),
      ChangeNotifierProvider.value(value: voice),
      Provider.value(value: briefing),
      Provider.value(value: db),
    ],
    child: MaterialApp(
      theme: AppTheme.darkTheme,
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 740),
          textScaler: TextScaler.linear(textScale),
        ),
        child: const HomeScreen(),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Iky 2.2.6 — Item 1: Home briefing subtitle wraps to 2 lines', () {
    testWidgets('subtitle allows 2 lines without single-line truncation',
        (tester) async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final briefing = BriefingService(db, email, cal);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      await settings.completeOnboarding(name: 'Alex');
      final tasks = TaskProvider(
        db: db,
        briefingService: briefing,
        emailService: email,
        calendarService: cal,
        skipAutoLoad: true,
      );
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        briefing: briefing,
      );
      final chat = ChatProvider(
        db: db,
        agent: agent,
        voiceService: voice,
        taskProvider: tasks,
        memoryService: MemoryService(db: db, secrets: secrets),
        skipPlatformInit: true,
      );

      tester.view.physicalSize = const Size(1080, 2220);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapHome(
          db: db,
          tasks: tasks,
          settings: settings,
          chat: chat,
          voice: voice,
          briefing: briefing,
          textScale: 1.35,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final subtitle = tester.widget<Text>(
        find.text('Mail, schedule & priorities'),
      );
      expect(subtitle.maxLines, 2);
      expect(tester.takeException(), isNull);
    });
  });

  group('Iky 2.2.6 — Item 2: Evening wrap-up card after 8 PM', () {
    testWidgets(
      'hidden at 19:59, shown at 20:00 with timestamped completions only (no guessed reminders)',
      (tester) async {
        final secrets = SecretStoreService(skipPlatformInit: true);
        final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
        var fakeNow = DateTime(2027, 1, 1, 19, 59);
        db.nowOverride = () => fakeNow;

        final email = EmailService(secrets);
        final cal = CalendarService(secrets, skipPlatformInit: true);
        final voice = VoiceService(secrets, skipPlatformInit: true);
        final briefing = BriefingService(db, email, cal);
        final settings = SettingsProvider(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          skipPlatformInit: true,
        );
        await settings.completeOnboarding(name: 'Alex');

        final doneTodo = await db.createTodo(
          title: 'Send invoice',
          dueDate: '2027-01-01',
        );
        await db.updateTodo(doneTodo!.id, done: true);
        await db.createTodo(
          title: 'Review contract',
          dueDate: '2027-01-01',
        );
        await db.createTodo(
          title: 'Overdue errand',
          dueDate: '2026-12-30',
        );
        final completedRem = await db.createReminder(
          title: 'Legacy done reminder',
          dueDate: '2027-01-01 09:00',
        );
        final completedRemMap = completedRem['reminder'] as Map;
        await db.updateReminder(
          completedRemMap['id'].toString(),
          isCompleted: true,
        );
        await db.createReminder(
          title: 'Evening meds',
          dueDate: '2027-01-01 21:00',
        );

        final tasks = TaskProvider(
          db: db,
          briefingService: briefing,
          emailService: email,
          calendarService: cal,
          skipAutoLoad: true,
        );
        tasks.nowOverride = fakeNow;
        await tasks.loadTasks();

        final agent = GeminiAgentService(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          briefing: briefing,
        );
        final chat = ChatProvider(
          db: db,
          agent: agent,
          voiceService: voice,
          taskProvider: tasks,
          memoryService: MemoryService(db: db, secrets: secrets),
          skipPlatformInit: true,
        );

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 19:59 -> hidden
        await tester.pumpWidget(
          _wrapHome(
            db: db,
            tasks: tasks,
            settings: settings,
            chat: chat,
            voice: voice,
            briefing: briefing,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const ValueKey<String>('evening_wrap_up_card')),
          findsNothing,
        );

        // 20:00 -> visible with exact counts (done=1, NOT counting un-timestamped reminder)
        fakeNow = DateTime(2027, 1, 1, 20, 0);
        tasks.nowOverride = fakeNow;
        await tasks.loadTasks();
        await tester.pumpWidget(
          _wrapHome(
            db: db,
            tasks: tasks,
            settings: settings,
            chat: chat,
            voice: voice,
            briefing: briefing,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const ValueKey<String>('evening_wrap_up_card')),
          findsOneWidget,
        );
        expect(find.text('Done today: 1 (to-dos & tasks)'), findsOneWidget);
        expect(find.text('• Send invoice'), findsOneWidget);
        expect(find.text('• Legacy done reminder'), findsNothing);
        expect(find.text('Still pending: 3'), findsOneWidget);
        expect(find.text('• Review contract'), findsOneWidget);
        expect(find.text('• Overdue errand'), findsOneWidget);
        expect(find.text('• Evening meds'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
