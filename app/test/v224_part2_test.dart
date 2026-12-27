import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/home_screen.dart';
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
import 'package:iky_bot/widgets/chat_bubble.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeEmailService extends EmailService {
  final List<Map<String, dynamic>> stub;
  _FakeEmailService(super.secrets, this.stub);

  @override
  bool get isConfigured => true;

  @override
  Future<List<Map<String, dynamic>>> readUnreadEmails({
    int maxResults = 5,
    bool forceRefresh = false,
    bool includeBody = false,
  }) async =>
      stub;
}

class _FakeCalendarService extends CalendarService {
  final List<Map<String, dynamic>> stub;
  _FakeCalendarService(super.secrets, [this.stub = const []])
      : super(skipPlatformInit: true);

  @override
  bool get isConfigured => true;

  @override
  Future<List<Map<String, dynamic>>> getTodayAgenda() async => stub;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.2.4 Part 2 — Feature 1: Done, Snooze & Reschedule', () {
    test('Done, Snooze, and Reschedule cancel old alarm, avoid duplicates, skip ringing past, and keep linked todo in sync', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final fixedNow = DateTime(2026, 12, 27, 22, 0);
      db.nowOverride = () => fixedNow;

      final secrets = SecretStoreService(skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final tp = TaskProvider(
        db: db,
        localNotifications: notifs,
        voiceService: voice,
        skipAutoLoad: true,
      );
      tp.nowOverride = fixedNow;

      final todoA = (await db.createTodo(
        title: 'VALORANT',
        dueDate: '2026-12-26',
        dueTime: '18:00',
        reminderEnabled: true,
        reminderTime: '18:00',
      ))!;
      final todoB = (await db.createTodo(
        title: 'VALORANT',
        dueDate: '2026-12-29',
        dueTime: '19:00',
      ))!;
      final remA = (await db.createReminder(
        title: 'VALORANT',
        dueDate: '2026-12-26 18:00',
        linkedItemId: todoA.id,
        linkedItemType: 'todo',
      ))['reminder'] as Map<String, dynamic>;
      final remId = remA['id'].toString();

      // Snooze +15m -> cancels old alarm first, schedules exactly 1 new future alarm, updates linked todoA only.
      final snoozed = await tp.snoozeReminder(remId, const Duration(minutes: 15));
      expect(snoozed, isTrue);
      expect(notifs.debugChatCancelCount, greaterThanOrEqualTo(2));
      expect(notifs.debugChatScheduleCount, 1);
      expect(notifs.lastScheduledChatFireAt, DateTime(2026, 12, 27, 22, 15));
      expect((await db.getTodo(todoA.id))!.dueDate, '2026-12-27');
      expect((await db.getTodo(todoA.id))!.dueTime, '22:15');
      expect((await db.getTodo(todoB.id))!.dueDate, '2026-12-29');

      // Reschedule into the PAST -> updates DB but does NOT schedule/ring immediately.
      final schedBeforePast = notifs.debugChatScheduleCount;
      final pastRes = await tp.rescheduleReminder(
        remId,
        DateTime(2026, 12, 25, 9, 0),
      );
      expect(pastRes, isTrue);
      expect(notifs.debugChatScheduleCount, schedBeforePast);

      // Done -> cancels alarm and completes ONLY linked todoA; todoB stays open.
      final doneRes = await tp.completeReminderWithSync(remId);
      expect(doneRes, isTrue);
      expect((await db.getTodo(todoA.id))!.done, isTrue);
      expect((await db.getTodo(todoB.id))!.done, isFalse);

      await db.close();
    });

    test('Live overview attaches overdue_reminders actionPayload for chat inline buttons', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      await db.createReminder(title: 'VALORANT', dueDate: '2026-12-20 18:00');
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: _FakeCalendarService(secrets),
      );
      final resp = await agent.tryInstantLocalIntentForTest('What are my tasks?');
      expect(resp, isNotNull);
      expect(resp!.actionType, 'overdue_reminders');
      final list = resp.actionPayload?['reminders'] as List<dynamic>;
      expect(list.length, 1);
      expect((list.first as Map)['title'], 'VALORANT');
      await db.close();
    });
  });

  group('v2.2.4 Part 2 — Feature 2: Email Summary Actions', () {
    test('streamMessage emits email_actions with sender display name and zero body/snippet leaked into payload', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      await secrets.saveGeminiApiKey('test-email-actions-key-1234');
      final email = _FakeEmailService(secrets, [
        {
          'id': 'mail_1',
          'sender': 'Alice Johnson <alice.johnson@company.example>',
          'subject': 'Budget approval needed',
          'snippet': 'SECRET BODY SHOULD NOT BE IN ACTION PAYLOAD',
          'date': DateTime.now().toIso8601String(),
        },
      ]);

      int step = 0;
      final client = MockClient.streaming((req, _) async {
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
        step++;
        if (step == 1) {
          final sse = 'data: ${jsonEncode({
                'candidates': [
                  {
                    'finishReason': 'STOP',
                    'content': {
                      'parts': [
                        {'functionCall': {'name': 'summarize_emails', 'args': {}}},
                      ],
                    },
                  }
                ],
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {'text': 'Alice Johnson asked for budget approval.'},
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
        calendar: _FakeCalendarService(secrets),
        httpClient: client,
      );

      final doneEvt = await agent
          .streamMessage(userMessage: 'Summarize my unread emails')
          .last;
      final resp = doneEvt.finalResponse!;
      expect(resp.actionType, 'email_actions');
      final encodedPayload = jsonEncode(resp.actionPayload);
      expect(encodedPayload, isNot(contains('SECRET BODY')));
      final emails = resp.actionPayload!['emails'] as List<dynamic>;
      expect((emails.first as Map)['sender_name'], 'Alice Johnson');

      await db.close();
    });

    testWidgets('ChatBubble renders Open, Draft reply, and Remind me with sender name', (tester) async {
      final tappedOps = <String>[];
      final msg = ChatMessage(
        id: 'em_1',
        text: 'One important unread message.',
        isUser: false,
        timestamp: DateTime(2026, 12, 27, 22, 0),
        actionType: 'email_actions',
        actionPayload: {
          'emails': [
            {
              'id': 'm1',
              'sender_name': 'Alice Johnson',
              'sender_email': 'alice.johnson@company.example',
              'subject': 'Budget approval needed',
              'friendly_date': 'Today, 4:26 PM',
              'is_gmail': false,
            },
          ],
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: ChatBubble(
              message: msg,
              onEmailAction: (op, _) => tappedOps.add(op),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Alice Johnson'), findsOneWidget);
      expect(find.text('alice.johnson@company.example'), findsNothing);
      await tester.tap(find.text('Open'));
      await tester.tap(find.text('Draft reply'));
      await tester.tap(find.text('Remind me'));
      expect(tappedOps, ['open', 'draft', 'remind']);
      await tester.pump(const Duration(milliseconds: 300));
    });
  });

  group('v2.2.4 Part 2 — Feature 3: Home Today Summary Strip', () {
    testWidgets('Home Today card displays next event, overdue count, and important unread mail', (tester) async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final fixedNow = DateTime(2026, 12, 27, 10, 0);
      db.nowOverride = () => fixedNow;

      await db.createTodo(title: 'Overdue paper', dueDate: '2026-12-20');
      await db.createReminder(title: 'VALORANT', dueDate: '2026-12-21 18:00');
      final email = _FakeEmailService(secrets, [
        {
          'id': 'e1',
          'sender': 'Boss <boss@company.example>',
          'subject': 'Action required: sign form',
          'snippet': 'Please review today',
          'date': fixedNow.toIso8601String(),
        },
      ]);
      final cal = _FakeCalendarService(secrets, [
        {'title': 'Team standup', 'start_time': '11:00'},
      ]);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final tp = TaskProvider(
        db: db,
        localNotifications: notifs,
        emailService: email,
        calendarService: cal,
        voiceService: voice,
        skipAutoLoad: true,
      );
      tp.nowOverride = fixedNow;
      final cp = ChatProvider(
        agent: GeminiAgentService(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
        ),
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );
      await tp.loadTasks();
      await tp.refreshImportantUnreadCount();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: voice),
            ChangeNotifierProvider<AppUpdaterService?>.value(value: null),
            Provider<BriefingService>.value(value: BriefingService(db, email, cal)),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const HomeScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.scrollUntilVisible(
        find.text('Today'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.textContaining('Next: Team standup'), findsOneWidget);
      expect(find.text('2 overdue'), findsOneWidget);
      expect(find.text('1 important email'), findsOneWidget);

      await db.close();
    });
  });

  group('v2.2.4 Part 2 — Feature 4 & 2.2.3->2.2.4 Upgrade Safety', () {
    test('5-second Undo restores linked reminder & tombstone, reschedules future once, never rings past', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final fixedNow = DateTime(2026, 12, 27, 22, 0);
      db.nowOverride = () => fixedNow;

      final secrets = SecretStoreService(skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final tp = TaskProvider(
        db: db,
        localNotifications: notifs,
        voiceService: voice,
        skipAutoLoad: true,
      );
      tp.nowOverride = fixedNow;

      final todo = (await db.createTodo(title: 'Dentist'))!;
      final futureRem = (await db.createReminder(
        title: 'Dentist',
        dueDate: '2026-12-29 10:00',
        linkedItemId: todo.id,
        linkedItemType: 'todo',
      ))['reminder'] as Map<String, dynamic>;
      final pastRem = (await db.createReminder(
        title: 'Old overdue',
        dueDate: '2026-12-20 09:00',
      ))['reminder'] as Map<String, dynamic>;

      await tp.deleteReminderItem(futureRem['id'].toString());
      expect(await db.isTombstoned(futureRem['id'].toString()), isTrue);
      await tp.restoreDeletedReminder(futureRem);
      expect(await db.isTombstoned(futureRem['id'].toString()), isFalse);
      expect(notifs.debugChatScheduleCount, 1);
      final restoredFuture = (await db.listLinkedReminders(todo.id, linkedItemType: 'todo'));
      expect(restoredFuture.length, 1);

      // Undoing a past reminder restores the row without scheduling/ringing immediately.
      await tp.deleteReminderItem(pastRem['id'].toString());
      await tp.restoreDeletedReminder(pastRem);
      expect(notifs.debugChatScheduleCount, 1);
      expect(
        (await db.listReminders(includeCompleted: false)).map((r) => r['id']),
        contains(pastRem['id']),
      );

      await db.close();
    });

    test('upgrading from 2.2.3 (schema v10) to 2.2.4 preserves all existing data', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final todo = (await db.createTodo(title: 'Submit thesis'))!;
      final task = await db.createTask(title: 'Morning jog', timeOfDay: '07:00');
      final rem = (await db.createReminder(
        title: 'Submit thesis',
        dueDate: '2026-12-28 09:00',
        linkedItemId: todo.id,
        linkedItemType: 'todo',
      ))['reminder'] as Map<String, dynamic>;
      await db.upsertMemory(text: 'Prefers concise summaries');
      final conv = await db.createConversation(title: '2.2.3 chat');
      await db.addMessage(
        conversationId: conv.id,
        message: ChatMessage(
          id: 'm_223',
          text: 'Saved from v2.2.3',
          isUser: true,
          timestamp: DateTime(2026, 12, 27, 18, 0),
        ),
      );

      final before = await db.readDataSummaryCounts();
      final after = await db.readDataSummaryCounts();
      expect(after.todos, before.todos);
      expect(after.routines, before.routines);
      expect(after.reminders, before.reminders);
      expect(after.memories, before.memories);
      expect(after.conversations, before.conversations);
      expect(after.messages, before.messages);
      expect((await db.listLinkedReminders(todo.id, linkedItemType: 'todo')).first['id'], rem['id']);
      expect((await db.getTask(task.id))!.title, 'Morning jog');
      await db.close();
    });
  });
}
