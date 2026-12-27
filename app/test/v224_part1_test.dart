import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/utils/time_formatter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.2.4 Part 1 — Item 1: Live Task Consistency & Follow-up Context', () {
    test('follow-up "I guess it is not there right?" sees the live VALORANT reminder', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      await secrets.saveGeminiApiKey('test-consistency-key-1234');
      await db.createReminder(title: 'VALORANT', dueDate: '2026-12-26 18:00');

      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
      );

      final firstReply = await agent.tryInstantLocalIntentForTest(
        'What are my tasks?',
      );
      expect(firstReply, isNotNull);
      expect(firstReply!.reply, contains('VALORANT'));
      expect(firstReply.reply, contains('Tasks > Reminders'));

      final history = [
        ChatMessage(
          id: 'u1',
          text: 'What are my tasks?',
          isUser: true,
          timestamp: DateTime(2026, 12, 27, 10, 0),
        ),
        ChatMessage(
          id: 'a1',
          text: firstReply.reply,
          isUser: false,
          timestamp: DateTime(2026, 12, 27, 10, 0, 1),
        ),
      ];

      final followUp = await agent.tryInstantLocalIntentForTest(
        'I guess it is not there right?',
        history: history,
      );
      expect(followUp, isNotNull);
      expect(followUp!.reply, contains('VALORANT'));
      expect(followUp.reply.toLowerCase(), isNot(contains('no active tasks')));

      await db.close();
    });

    test('Gemini list_tasks tool returns reminders and todos alongside recurring tasks', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      await secrets.saveGeminiApiKey('test-list-tasks-key-1234');
      await db.createReminder(title: 'VALORANT', dueDate: '2026-12-26 18:00');
      await db.createTodo(title: 'Submit lab report');

      Map<String, dynamic>? capturedToolResponse;
      int callCount = 0;
      final client = MockClient.streaming((req, bodyStream) async {
        final bodyStr = await bodyStream.bytesToString();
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
        if (callCount == 1) {
          final sse = 'data: ${jsonEncode({
                'candidates': [
                  {
                    'finishReason': 'STOP',
                    'content': {
                      'parts': [
                        {'functionCall': {'name': 'list_tasks', 'args': {}}},
                      ],
                    },
                  }
                ],
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        }
        final decoded = jsonDecode(bodyStr) as Map<String, dynamic>;
        final contents = decoded['contents'] as List<dynamic>;
        for (final c in contents) {
          final parts = (c as Map)['parts'] as List<dynamic>? ?? const [];
          for (final p in parts) {
            if (p is Map && p['functionResponse'] is Map) {
              final rawResp =
                  (p['functionResponse'] as Map)['response'] as Map;
              capturedToolResponse = Map<String, dynamic>.from(
                (rawResp['result'] ?? rawResp) as Map,
              );
            }
          }
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {'text': 'You have VALORANT and Submit lab report saved.'},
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
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: client,
      );

      final result = await agent
          .streamMessage(
            userMessage: 'check my active items',
            history: [
              ChatMessage(
                id: 'a0',
                text: 'Here is what is saved right now: VALORANT reminder',
                isUser: false,
                timestamp: DateTime(2026, 12, 27, 10, 0),
              ),
            ],
          )
          .last;
      expect(result.finalResponse, isNotNull);
      expect(capturedToolResponse, isNotNull);
      expect(capturedToolResponse!['reminders_count'], 1);
      expect(capturedToolResponse!['todos_count'], 1);
      expect(capturedToolResponse!['total_active_count'], 2);

      await db.close();
    });
  });

  group('v2.2.4 Part 1 — Item 2: Overdue Reminder Rules', () {
    test('date-only reminder becomes overdue only after that day ends; recurring never overdue', () {
      final dec26End = DateTime(2026, 12, 26, 23, 59, 0);
      final dec27Start = DateTime(2026, 12, 27, 0, 1, 0);

      final dateOnly = {
        'title': 'VALORANT',
        'due_date': '2026-12-26',
        'is_completed': false,
      };
      expect(TimeFormatter.isReminderOverdue(dateOnly, now: dec26End), isFalse);
      expect(TimeFormatter.isReminderOverdue(dateOnly, now: dec27Start), isTrue);
      expect(
        TimeFormatter.formatReminderDue(dateOnly, now: dec27Start),
        startsWith('Overdue · '),
      );

      final naturalDateOnly = {
        'title': 'VALORANT',
        'due_date': '26 Dec',
        'is_completed': false,
      };
      expect(
        TimeFormatter.isReminderOverdue(naturalDateOnly, now: dec26End),
        isFalse,
      );
      expect(
        TimeFormatter.isReminderOverdue(naturalDateOnly, now: dec27Start),
        isTrue,
      );

      final recurring = {
        'title': 'Hydrate',
        'due_date': 'Daily 09:00',
        'schedule_type': 'daily',
        'is_completed': false,
      };
      expect(TimeFormatter.isReminderOverdue(recurring, now: dec27Start), isFalse);

      final recurringByText = {
        'title': 'Stretch',
        'due_date': 'Every weekday at 8:00 AM',
        'is_completed': false,
      };
      expect(
        TimeFormatter.isReminderOverdue(recurringByText, now: dec27Start),
        isFalse,
      );

      final completedPast = {
        'title': 'Old done',
        'due_date': '2026-12-20 10:00',
        'is_completed': true,
      };
      expect(
        TimeFormatter.isReminderOverdue(completedPast, now: dec27Start),
        isFalse,
      );
    });
  });
}
