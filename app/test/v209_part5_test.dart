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
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/widgets/chat_bubble.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SecretStoreService> _buildSecrets() async {
  final s = SecretStoreService(skipPlatformInit: true);
  await s.saveGeminiApiKey('AIzaTestKey123456');
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.0.9 Part 5 - Chat redesign & conversations cleanup', () {
    test('pruneEmptyConversations deletes ONLY 0-message rows and strips markdown in titles',
        () async {
      final db = LocalDbService(inMemoryOnly: true);
      await db.initialize();

      // Create 2 empty conversations and 1 real conversation with markdown
      await db.createConversation(title: 'New Chat');
      await db.createConversation(title: 'New Chat');
      final real = await db.createConversation(title: 'New Chat');
      await db.addMessage(
        conversationId: real.id,
        message: ChatMessage(
          id: 'u1',
          text: '**Check** my [exam](https://example.com) plan',
          isUser: true,
          timestamp: DateTime.now(),
        ),
      );
      await db.addMessage(
        conversationId: real.id,
        message: ChatMessage(
          id: 'b1',
          text: '### Schedule\n- **Math** at 9:00 AM',
          isUser: false,
          timestamp: DateTime.now(),
        ),
      );

      final removed = await db.pruneEmptyConversations();
      expect(removed, 2);

      final list = await db.listConversations();
      expect(list.length, 1);
      expect(list.first.id, real.id);
      expect(list.first.title, 'Check my exam plan');
      expect(list.first.lastMessage, 'Schedule Math at 9:00 AM');
      await db.close();
    });

    test('ChatProvider lazy startNewChat, editAndResend, regenerateLastReply, deleteMessage',
        () async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      var callCount = 0;
      final client = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-2.5-flash',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }))),
            200,
          );
        }
        callCount++;
        final rawBody = await bodyStream.bytesToString();
        final body = jsonDecode(rawBody) as Map<String, dynamic>;
        final contents = body['contents'] as List<dynamic>? ?? [];
        final lastUser = contents.isNotEmpty
            ? ((contents.last['parts'] as List).first['text'] ?? '').toString()
            : '';
        final reply = 'Reply #$callCount for: $lastUser';
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': reply},
                    ],
                  },
                },
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: client,
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );

      // startNewChat must NOT create an empty DB row
      await cp.startNewChat();
      expect(await db.listConversations(), isEmpty);

      await cp.sendMessage('First question');
      await cp.sendMessage('Follow-up question');
      final firstUserId = cp.messages.firstWhere((m) => m.isUser).id;

      // Edit first message -> truncates Follow-up turn and regenerates!
      await cp.editAndResendMessage(firstUserId, 'Edited first question');
      expect(
        cp.messages.where((m) => m.isUser).map((m) => m.text).toList(),
        ['Edited first question'],
      );
      expect(
        cp.messages.last.text,
        contains('Edited first question'),
      );

      // Regenerate produces a brand-new reply
      final beforeRegen = cp.messages.last.text;
      await cp.regenerateLastReply();
      expect(cp.messages.last.text, isNot(beforeRegen));
      expect(cp.messages.last.text, contains('Reply #4'));

      // Delete a message cleanly updates state & DB
      final botId = cp.messages.last.id;
      await cp.deleteMessage(botId);
      expect(cp.messages.any((m) => m.id == botId), isFalse);

      await db.close();
    });

    testWidgets(
        'ChatBubble renders clickable links/emails/phones, code blocks with Copy code, and tables',
        (tester) async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        voice: voice,
        skipPlatformInit: true,
      );

      final tappedLinks = <String>[];
      var edited = false;
      var regenerated = false;

      final richBotMsg = ChatMessage(
        id: 'bot_rich',
        isUser: false,
        timestamp: DateTime(2026, 12, 15, 11, 0),
        text: '''
Reach out at help@example.com, visit https://example.com, or call +91 98765 43210.

```dart
final greeting = "hello";
```

| Day | Task |
| --- | --- |
| Mon | Study |
''',
      );

      final userMsg = ChatMessage(
        id: 'user_1',
        isUser: true,
        timestamp: DateTime(2026, 12, 15, 10, 59),
        text: 'Give me details',
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  ChatBubble(
                    message: userMsg,
                    onEdit: () => edited = true,
                  ),
                  ChatBubble(
                    message: richBotMsg,
                    showRegenerate: true,
                    onRegenerate: () => regenerated = true,
                    onLinkTapOverride: tappedLinks.add,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Copy code'), findsOneWidget);
      await tester.tap(find.text('Copy code'));
      await tester.pump();
      expect(find.text('Code copied'), findsOneWidget);

      expect(find.text('Day'), findsOneWidget);
      expect(find.text('Study'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pump();
      expect(edited, isTrue);

      await tester.tap(find.text('Regenerate'));
      await tester.pump();
      expect(regenerated, isTrue);

      final linkified = ChatBubble.linkifyPlainEntities(richBotMsg.text);
      expect(linkified, contains('[help@example.com](mailto:help@example.com)'));
      expect(linkified, contains('[https://example.com](https://example.com)'));
      expect(linkified, contains('tel:+919876543210'));

      expect(tester.takeException(), isNull);
      await db.close();
    });

    testWidgets(
        'ChatHistoryScreen hides empty chats, searches cleanly, and supports swipe-to-delete',
        (tester) async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      await db.initialize();
      await db.createConversation(title: 'New Chat'); // 0 messages -> ignored
      final c1 = await db.createConversation(title: 'New Chat');
      await db.addMessage(
        conversationId: c1.id,
        message: ChatMessage(
          id: 'u1',
          text: 'Study **algorithms** plan',
          isUser: true,
          timestamp: DateTime.now(),
        ),
      );
      final c2 = await db.createConversation(title: 'New Chat');
      await db.addMessage(
        conversationId: c2.id,
        message: ChatMessage(
          id: 'u2',
          text: 'Buy **groceries** list',
          isUser: true,
          timestamp: DateTime.now(),
        ),
      );

      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );
      await cp.refreshConversations();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: const MaterialApp(home: ChatHistoryScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Plain-text titles shown, empty row hidden
      expect(find.text('New Chat'), findsNothing);
      expect(find.text('Study algorithms plan'), findsWidgets);
      expect(find.text('Buy groceries list'), findsWidgets);

      // Search narrows to matching conversation
      await tester.enterText(find.byType(TextField), 'grocer');
      await tester.pumpAndSettle();
      expect(find.text('Study algorithms plan'), findsNothing);
      expect(find.text('Buy groceries list'), findsWidgets);

      // Clear search -> swipe delete c1
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(ValueKey<String>('conv_${c1.id}')),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('Study algorithms plan'), findsNothing);

      await db.close();
    });

    testWidgets(
        'ChatScreen shows Today date divider and Stop generating button when active',
        (tester) async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final completer = Completer<void>();
      final slowClient = MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-2.5-flash',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }))),
            200,
          );
        }
        await completer.future;
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Done'},
                    ],
                  },
                },
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: slowClient,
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
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        voice: voice,
        skipPlatformInit: true,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: const MaterialApp(home: ChatScreen()),
        ),
      );
      await tester.pumpAndSettle();

      unawaited(cp.sendMessage('Wait for stop'));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Today'), findsOneWidget);
      expect(find.byKey(const Key('composer_stop_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('composer_stop_btn')));
      await tester.pump();
      expect(cp.canStop, isFalse);
      completer.complete();
      await tester.pumpAndSettle();
      await db.close();
    });
  });
}
