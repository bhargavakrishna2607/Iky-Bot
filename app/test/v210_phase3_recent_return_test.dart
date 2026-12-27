import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/chat_history_screen.dart';
import 'package:iky_bot/screens/chat_screen.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/local_notification_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<({
  LocalDbService db,
  SecretStoreService secrets,
  VoiceService voice,
  TaskProvider tasks,
  GeminiAgentService agent,
  ChatProvider chat,
  SettingsProvider settings,
  BriefingService briefing,
  AppUpdaterService updater,
})> _makeHarness({
  bool skipChatPlatformInit = true,
  bool skipSettingsPlatformInit = true,
  http.Client? httpClient,
}) async {
  final secrets = SecretStoreService(skipPlatformInit: true);
  await secrets.saveGeminiApiKey('AIzaTestPhase3Key');
  final db = LocalDbService(inMemoryOnly: true);
  await db.initialize();
  final email = EmailService(secrets);
  final cal = CalendarService(secrets, skipPlatformInit: true);
  final voice = VoiceService(secrets, skipPlatformInit: true);
  final notifs = LocalNotificationService(skipPlatformInit: true);
  final tasks = TaskProvider(
    db: db,
    localNotifications: notifs,
    voiceService: voice,
    skipAutoLoad: true,
  );
  final client = httpClient ??
      MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }))),
            200,
          );
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {'text': 'Got it.'}
                    ],
                  },
                }
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

  final agent = GeminiAgentService(
    secrets: secrets,
    db: db,
    email: email,
    calendar: cal,
    httpClient: client,
  );
  final settings = SettingsProvider(
    secrets: secrets,
    db: db,
    email: email,
    calendar: cal,
    voice: voice,
    notifications: notifs,
    skipPlatformInit: skipSettingsPlatformInit,
  );
  final chat = ChatProvider(
    db: db,
    agent: agent,
    voiceService: voice,
    taskProvider: tasks,
    getUserName: () => settings.userName,
    skipPlatformInit: skipChatPlatformInit,
    autoInit: false,
  );
  chat.getReturnNewChatPolicy = () => settings.returnNewChatPolicy;
  chat.onConversationActivity = (id) {
    unawaited(settings.unhideRecentOnNewActivity(id));
  };
  final briefing = BriefingService(db, email, cal);
  final updater = AppUpdaterService(skipPlatformInit: true);

  return (
    db: db,
    secrets: secrets,
    voice: voice,
    tasks: tasks,
    agent: agent,
    chat: chat,
    settings: settings,
    briefing: briefing,
    updater: updater,
  );
}

Widget _wrapApp(
  Widget child, {
  required LocalDbService db,
  required VoiceService voice,
  required TaskProvider tasks,
  required ChatProvider chat,
  required SettingsProvider settings,
  required BriefingService briefing,
  required AppUpdaterService updater,
}) {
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
      home: child,
    ),
  );
}

Future<void> _seedConversation(
  LocalDbService db, {
  required String userText,
  required String botText,
}) async {
  final conv = await db.createConversation();
  await db.addMessage(
    conversationId: conv.id,
    message: ChatMessage(
      id: 'u_${conv.id}',
      text: userText,
      isUser: true,
      timestamp: DateTime.now(),
    ),
  );
  await db.addMessage(
    conversationId: conv.id,
    message: ChatMessage(
      id: 'b_${conv.id}',
      text: botText,
      isUser: false,
      timestamp: DateTime.now(),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.0 Phase 3 — Recent Activity Delete & New Chat on Return', () {
    testWidgets(
      'Recent Activity supports swipe-dismiss with Undo (keeps DB chat) and Clear button',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final h = await _makeHarness();
        await _seedConversation(
          h.db,
          userText: 'Plan my Friday gym',
          botText: 'Push and pull day ready.',
        );
        await h.chat.refreshConversations();

        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(body: HomeScreen()),
            db: h.db,
            voice: h.voice,
            tasks: h.tasks,
            chat: h.chat,
            settings: h.settings,
            briefing: h.briefing,
            updater: h.updater,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        await tester.scrollUntilVisible(
          find.text('Plan my Friday gym'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        final convId = h.chat.conversations.first.id;
        final dismissFinder =
            find.byKey(ValueKey<String>('recent_dismiss_$convId'));
        await tester.ensureVisible(dismissFinder);
        await tester.pump(const Duration(milliseconds: 200));

        // Swipe to remove from Recent Activity -> shows Undo, conversation stays in DB
        await tester.drag(
          dismissFinder,
          const Offset(-500, 0),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Plan my Friday gym'), findsNothing);
        expect(find.text('Removed from Recent Activity'), findsOneWidget);
        expect(h.chat.conversations.length, 1);

        // Undo restores it immediately
        await tester.tap(find.text('Undo'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Plan my Friday gym'), findsOneWidget);

        // Wait for Undo snackbar to auto-dismiss so it doesn't sit over the section header,
        // or scroll Clear well into view before tapping.
        await tester.pump(const Duration(seconds: 6));
        await tester.ensureVisible(find.text('Clear'));
        await tester.pump(const Duration(milliseconds: 200));

        // Header Clear clears Recent Activity while keeping DB intact + Undo
        await tester.tap(find.text('Clear'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Plan my Friday gym'), findsNothing);
        expect(find.text('Cleared Recent Activity'), findsOneWidget);
        expect(h.chat.conversations.length, 1);

        await h.db.close();
      },
    );

    testWidgets(
      'Recent Activity overflow menu separates Remove from recent vs confirmed Delete chat',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final h = await _makeHarness();
        await _seedConversation(
          h.db,
          userText: 'Weekend errands',
          botText: 'Pick up packages and detergent.',
        );
        await h.chat.refreshConversations();
        final convId = h.chat.conversations.first.id;

        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(body: HomeScreen()),
            db: h.db,
            voice: h.voice,
            tasks: h.tasks,
            chat: h.chat,
            settings: h.settings,
            briefing: h.briefing,
            updater: h.updater,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        await tester.scrollUntilVisible(
          find.byKey(ValueKey<String>('recent_menu_$convId')),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.drag(
          find.byType(Scrollable).first,
          const Offset(0, -180),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Open menu -> Delete chat -> Cancel keeps it
        await tester.tap(find.byKey(ValueKey<String>('recent_menu_$convId')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Remove from recent'), findsOneWidget);
        expect(find.text('Delete chat'), findsOneWidget);

        await tester.tap(find.text('Delete chat'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Delete this chat?'), findsOneWidget);

        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(h.chat.conversations.length, 1);

        // Open menu -> Delete chat -> Delete permanently removes conversation
        await tester.tap(find.byKey(ValueKey<String>('recent_menu_$convId')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('Delete chat'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('Delete'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(h.chat.conversations, isEmpty);
        expect(await h.db.listConversations(), isEmpty);

        await h.db.close();
      },
    );

    test(
      'New chat on return honors Immediately / 2m / 15m / Never and never interrupts active reply, Live, or explicit open',
      () async {
        final h = await _makeHarness(
          skipChatPlatformInit: false,
          skipSettingsPlatformInit: false,
        );
        await h.settings.initialize();
        await h.settings.completeOnboarding(name: 'Sam');

        // Default is After 2 minutes
        expect(h.settings.returnNewChatPolicy, ReturnNewChatPolicy.after2Minutes);

        // Send a message so an active conversation exists
        await h.chat.sendMessage('Hello there');
        expect(h.chat.conversationId, isNotNull);
        final convId = h.chat.conversationId!;

        // Empty 0-msg conv is pruned / never exposed
        await h.db.createConversation(title: 'Empty Ghost');
        await h.chat.refreshConversations();
        expect(h.chat.conversations.length, 1);

        // 1m < 2m -> does NOT reset
        expect(
          await h.chat.applyNewChatOnReturnIfNeeded(
            policy: ReturnNewChatPolicy.after2Minutes,
            backgroundElapsed: const Duration(minutes: 1, seconds: 59),
          ),
          isFalse,
        );
        expect(h.chat.conversationId, convId);

        // Live session active -> does NOT reset even at 20m
        h.chat.setLiveSessionActive(true);
        expect(
          await h.chat.applyNewChatOnReturnIfNeeded(
            policy: ReturnNewChatPolicy.immediately,
            backgroundElapsed: const Duration(minutes: 20),
          ),
          isFalse,
        );
        h.chat.setLiveSessionActive(false);

        // Explicit notification open -> does NOT reset
        expect(
          await h.chat.applyNewChatOnReturnIfNeeded(
            policy: ReturnNewChatPolicy.immediately,
            backgroundElapsed: const Duration(minutes: 20),
            hasPendingNotificationOpen: true,
          ),
          isFalse,
        );

        // 14m under after15Minutes -> false
        expect(
          await h.chat.applyNewChatOnReturnIfNeeded(
            policy: ReturnNewChatPolicy.after15Minutes,
            backgroundElapsed: const Duration(minutes: 14),
          ),
          isFalse,
        );

        // 2m under after2Minutes -> resets cleanly, stores lastResumableConversationId, inserts 0 new DB rows
        expect(
          await h.chat.applyNewChatOnReturnIfNeeded(
            policy: ReturnNewChatPolicy.after2Minutes,
            backgroundElapsed: const Duration(minutes: 2),
          ),
          isTrue,
        );
        expect(h.chat.conversationId, isNull);
        expect(h.chat.lastResumableConversationId, convId);
        expect(h.chat.messages.length, 1);
        expect(h.chat.conversations.length, 1);

        // Continue last chat brings it back
        await h.chat.continueLastChat();
        expect(h.chat.conversationId, convId);
        expect(h.chat.messages.length, greaterThan(1));

        // Sending in a dismissed conversation unhides it from Recent Activity
        await h.settings.dismissRecentConversation(convId);
        expect(h.settings.dismissedRecentIds, contains(convId));
        await h.chat.sendMessage('Un-hide please');
        expect(h.settings.dismissedRecentIds, isNot(contains(convId)));

        // Never keeps the old chat even across cold init
        await h.settings.setReturnNewChatPolicy(ReturnNewChatPolicy.never);
        final hNever = ChatProvider(
          db: h.db,
          agent: h.agent,
          voiceService: h.voice,
          taskProvider: h.tasks,
          getUserName: () => h.settings.userName,
          skipPlatformInit: false,
          autoInit: false,
        );
        hNever.getReturnNewChatPolicy = () => h.settings.returnNewChatPolicy;
        await hNever.initialize();
        expect(hNever.conversationId, convId);
        expect(hNever.messages.length, greaterThan(1));

        // Default (after2Minutes) starts cold init as a fresh empty chat with resumable link
        await h.settings.setReturnNewChatPolicy(ReturnNewChatPolicy.after2Minutes);
        final hFresh = ChatProvider(
          db: h.db,
          agent: h.agent,
          voiceService: h.voice,
          taskProvider: h.tasks,
          getUserName: () => h.settings.userName,
          skipPlatformInit: false,
          autoInit: false,
        );
        hFresh.getReturnNewChatPolicy = () => h.settings.returnNewChatPolicy;
        await hFresh.initialize();
        expect(hFresh.conversationId, isNull);
        expect(hFresh.lastResumableConversationId, convId);
        expect(hFresh.messages.length, 1);

        await h.db.close();
      },
    );

    testWidgets(
      'PrivacySettingsScreen changes return policy and ChatScreen Continue last chat restores chat',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final h = await _makeHarness(
          skipChatPlatformInit: false,
          skipSettingsPlatformInit: true,
        );
        await h.settings.completeOnboarding(name: 'Maya');

        await _seedConversation(
          h.db,
          userText: 'Database homework',
          botText: 'Normalize to 3NF first.',
        );
        await h.chat.initialize();
        expect(h.chat.conversationId, isNull);
        expect(h.chat.lastResumableConversationId, isNotNull);

        // ChatScreen shows "Continue last chat" chip and tapping restores it
        await tester.pumpWidget(
          _wrapApp(
            const ChatScreen(),
            db: h.db,
            voice: h.voice,
            tasks: h.tasks,
            chat: h.chat,
            settings: h.settings,
            briefing: h.briefing,
            updater: h.updater,
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Continue last chat'), findsOneWidget);
        await tester.tap(find.text('Continue last chat'));
        await tester.pump(const Duration(milliseconds: 450));
        expect(find.text('Database homework'), findsOneWidget);

        // PrivacySettingsScreen picker changes return policy
        await tester.pumpWidget(
          _wrapApp(
            const PrivacySettingsScreen(),
            db: h.db,
            voice: h.voice,
            tasks: h.tasks,
            chat: h.chat,
            settings: h.settings,
            briefing: h.briefing,
            updater: h.updater,
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Start a new chat when I return'), findsOneWidget);
        expect(find.text('After 2 minutes'), findsOneWidget);

        await tester.tap(find.text('Start a new chat when I return'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Immediately'));
        await tester.pumpAndSettle();

        expect(h.settings.returnNewChatPolicy, ReturnNewChatPolicy.immediately);
        expect(find.text('Immediately'), findsOneWidget);

        // Empty conversations remain hidden in ChatHistoryScreen
        await h.db.createConversation(title: 'Zero Messages');
        await h.chat.refreshConversations();
        await tester.pumpWidget(
          _wrapApp(
            const ChatHistoryScreen(),
            db: h.db,
            voice: h.voice,
            tasks: h.tasks,
            chat: h.chat,
            settings: h.settings,
            briefing: h.briefing,
            updater: h.updater,
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Zero Messages'), findsNothing);
        expect(find.text('Database homework'), findsOneWidget);

        await h.db.close();
      },
    );
  });
}
