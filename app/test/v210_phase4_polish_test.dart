import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/chat_screen.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/screens/settings_screen.dart';
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/screens/tasks_screen.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:iky_bot/widgets/iky_motion.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.0 Phase 4 — UI Polish Pass', () {
    testWidgets(
      'Home, Chat, Tasks, Settings, and Privacy render with zero overflow in light & dark at 1.3x',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final secrets = SecretStoreService(skipPlatformInit: true);
        final db = LocalDbService(inMemoryOnly: true);
        await db.initialize();
        final conv = await db.createConversation();
        await db.addMessage(
          conversationId: conv.id,
          message: ChatMessage(
            id: 'm1',
            text: 'Summary test',
            isUser: true,
            timestamp: DateTime.now(),
          ),
        );
        await db.addMessage(
          conversationId: conv.id,
          message: ChatMessage(
            id: 'm2',
            text: 'Here is a clean summary:\n\n- **Item 1**\n- Item 2',
            isUser: false,
            timestamp: DateTime.now(),
          ),
        );

        final email = EmailService(secrets);
        final cal = CalendarService(secrets, skipPlatformInit: true);
        final voice = VoiceService(secrets, skipPlatformInit: true);
        final tasks = TaskProvider(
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
        final settings = SettingsProvider(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          skipPlatformInit: true,
        );
        await settings.completeOnboarding(name: 'Sam');
        final chat = ChatProvider(
          db: db,
          agent: agent,
          voiceService: voice,
          taskProvider: tasks,
          getUserName: () => settings.userName,
          skipPlatformInit: true,
          autoInit: false,
        );
        await chat.refreshConversations();
        final briefing = BriefingService(db, email, cal);
        final updater = AppUpdaterService(skipPlatformInit: true);

        Widget wrap(Widget child, ThemeMode mode) {
          return MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: tasks),
              ChangeNotifierProvider.value(value: chat),
              ChangeNotifierProvider.value(value: voice),
              ChangeNotifierProvider.value(value: updater),
              Provider.value(value: briefing),
              Provider.value(value: db),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: mode,
              builder: (ctx, c) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.3),
                ),
                child: c!,
              ),
              home: child,
            ),
          );
        }

        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          for (final screen in [
            const Scaffold(body: HomeScreen()),
            const ChatScreen(),
            const TasksScreen(),
            const SettingsScreen(),
            const PrivacySettingsScreen(),
          ]) {
            await tester.pumpWidget(wrap(screen, mode));
            await tester.pump(const Duration(milliseconds: 250));
            expect(tester.takeException(), isNull);
          }
        }

        // Verify Home Recent Activity overflow menu honors 48dp minimum touch target
        await tester.pumpWidget(
          wrap(const Scaffold(body: HomeScreen()), ThemeMode.light),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.scrollUntilVisible(
          find.byKey(ValueKey<String>('recent_menu_${conv.id}')),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        final menuSize = tester.getSize(
          find.byKey(ValueKey<String>('recent_menu_${conv.id}')),
        );
        expect(menuSize.width, greaterThanOrEqualTo(48));
        expect(menuSize.height, greaterThanOrEqualTo(48));

        await db.close();
      },
    );

    testWidgets('IkyRoute.push uses 400-500ms transition duration', (tester) async {
      late Route<void> route;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              route = IkyRoute.push<void>(ctx, const SizedBox());
              return const SizedBox();
            },
          ),
        ),
      );
      final transitionRoute = route as TransitionRoute<void>;
      expect(transitionRoute.transitionDuration.inMilliseconds, inInclusiveRange(400, 500));
    });
  });
}
