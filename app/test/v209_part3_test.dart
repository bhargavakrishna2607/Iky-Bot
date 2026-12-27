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
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/diagnostic_log_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/utils/latency_tracker.dart';
import 'package:iky_bot/widgets/chat_bubble.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SecretStoreService> _buildTestSecrets({
  String geminiKey = 'AIzaTestKey123456',
  String elevenKey = 'test-eleven-key-1234',
  String gmailAddress = '',
  String gmailPwd = '',
}) async {
  final s = SecretStoreService(skipPlatformInit: true);
  if (geminiKey.isNotEmpty) {
    await s.saveGeminiApiKey(geminiKey);
  }
  if (elevenKey.isNotEmpty) {
    await s.saveElevenLabsApiKey(elevenKey);
  }
  if (gmailAddress.isNotEmpty && gmailPwd.isNotEmpty) {
    await s.saveLinkedAccounts(
      gmailAddress: gmailAddress,
      gmailAppPassword: gmailPwd,
    );
  }
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LatencyTracker.instance.clearForTest();
  });

  group('v2.0.9 Part 3 - Reply speed & telemetry', () {
    test('LatencyTracker logs IKY_LATENCY trace stages and bounds to 30 entries',
        () async {
      await DiagnosticLogService.instance.clearInMemoryOnly();
      for (var i = 0; i < 35; i++) {
        final t = LatencyTracker.instance.startTrace('turn_$i');
        t.model = 'gemini-2.5-flash';
        t.mark('request_start');
        t.mark('first_gemini_byte');
        t.mark('tool_start');
        t.mark('tool_end');
        t.mark('first_token');
        t.mark('first_audio_byte');
        t.mark('audio_end');
        LatencyTracker.instance.finishTrace(t);
      }

      expect(LatencyTracker.instance.traces.length, 30);
      expect(LatencyTracker.instance.traces.first.turnId, 'turn_34');
      final lastLog = DiagnosticLogService.instance.entries
          .firstWhere((e) => e.category == 'IKY_LATENCY');
      expect(lastLog.message, contains('model=gemini-2.5-flash'));
      expect(lastLog.message, contains('first_token='));
      expect(lastLog.message, contains('first_audio='));
    });

    test('EmailService caches unread headers and skips repeat IMAP fetch',
        () async {
      final secrets = await _buildTestSecrets(
        gmailAddress: 'alex@example.com',
        gmailPwd: 'abcdefghijklmnop',
      );
      var imapCalls = 0;
      final email = EmailService(
        secrets,
        imapSearchOverride: (criteria, maxResults, includeBody) async {
          imapCalls++;
          return [
            {
              'id': 'm1',
              'sender': 'Sam <sam@example.com>',
              'subject': 'Lab schedule',
              'snippet': '',
              'date': '2026-12-15 10:00:00',
            },
          ];
        },
      );

      final first = await email.readUnreadEmails(maxResults: 5);
      expect(first.length, 1);
      expect(email.lastReadUsedCache, isFalse);
      expect(imapCalls, 1);

      final second = await email.readUnreadEmails(maxResults: 5);
      expect(second.length, 1);
      expect(email.lastReadUsedCache, isTrue);
      expect(imapCalls, 1);

      // Sender search must always query the full mailbox (never short-circuit on unread cache).
      final searchHits = await email.searchEmails('Sam');
      expect(searchHits.length, 1);
      expect(imapCalls, 2);

      await email.invalidateCacheAndClosePool();
      final third = await email.readUnreadEmails(maxResults: 5);
      expect(third.length, 1);
      expect(email.lastReadUsedCache, isFalse);
      expect(imapCalls, 3);
    });

    test('GeminiAgentService emits status updates, traces tools & supports cancelToken',
        () async {
      final secrets = await _buildTestSecrets(
        gmailAddress: 'alex@example.com',
        gmailPwd: 'abcdefghijklmnop',
      );
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(
        secrets,
        imapSearchOverride: (criteria, maxResults, includeBody) async => [
          {
            'id': 'm1',
            'sender': 'Prof <prof@example.com>',
            'subject': 'Assignment due',
            'snippet': '',
            'date': '2026-12-15',
          }
        ],
      );
      // Warm cache first
      await email.readUnreadEmails(maxResults: 5);

      var round = 0;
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
        round++;
        if (round == 1) {
          final sse = 'data: ${jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {
                          'functionCall': {
                            'id': 'c1',
                            'name': 'read_unread_emails',
                            'args': {'max_results': 3},
                          },
                        },
                      ],
                    },
                  },
                ],
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'You have one unread email about Assignment due.'},
                    ],
                  },
                },
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: client,
      );

      final trace = LatencyTracker.instance.startTrace('t_agent');
      final statuses = <String>[];
      AgentResponse? resp;
      await for (final ev in agent.streamMessage(
        userMessage: 'Summarize unread emails',
        trace: trace,
      )) {
        if (ev.statusText != null) statuses.add(ev.statusText!);
        if (ev.finalResponse != null) resp = ev.finalResponse;
      }

      expect(statuses, contains('Checking your inbox...'));
      expect(resp?.reply, contains('Assignment due'));
      expect(trace.tools, contains('read_unread_emails'));
      expect(trace.cacheHit, isTrue);
      expect(trace.firstTokenMs, isNotNull);

      // Now verify CancellationToken stops before yielding final reply
      final cancelToken = CancellationToken();
      cancelToken.cancel();
      final eventsAfterCancel = await agent
          .streamMessage(
            userMessage: 'Hello again',
            cancelToken: cancelToken,
          )
          .toList();
      expect(eventsAfterCancel, isEmpty);
      await db.close();
    });

    test('ChatProvider cancels in-flight turn when cancelActiveRequest is called',
        () async {
      final secrets = await _buildTestSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);

      final completer = Completer<void>();
      final slowClient = MockClient.streaming((req, _) async {
        await completer.future;
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Late response'},
                    ],
                  },
                },
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        httpClient: slowClient,
      );
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );

      final sendFuture = cp.sendMessage('Tell me something long');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cp.canStop, isTrue);

      cp.cancelActiveRequest();
      expect(cp.canStop, isFalse);
      expect(cp.statusText, isNull);

      completer.complete();
      await sendFuture;
      // Late reply must NOT appear in chat messages
      expect(cp.messages.any((m) => m.text.contains('Late response')), isFalse);
      await db.close();
    });

    test('Instant local intents answer time and tomorrow schedule without network',
        () async {
      final secrets = await _buildTestSecrets(geminiKey: '');
      final db = LocalDbService(inMemoryOnly: true);
      final tom = DateTime.now().add(const Duration(days: 1));
      final tomYmd =
          '${tom.year.toString().padLeft(4, '0')}-${tom.month.toString().padLeft(2, '0')}-${tom.day.toString().padLeft(2, '0')}';
      await db.createTodo(
        title: 'Dentist appointment',
        dueDate: tomYmd,
        dueTime: '17:00',
      );

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
      );

      final timeEvents =
          await agent.streamMessage(userMessage: 'What time is it?').toList();
      expect(timeEvents.last.finalResponse?.reply, contains("It's **"));

      final tomEvents = await agent
          .streamMessage(userMessage: "What's on my calendar tomorrow?")
          .toList();
      expect(
        tomEvents.last.finalResponse?.reply,
        contains('Dentist appointment'),
      );
      await db.close();
    });

    test('VoiceService short summary condenses long replies and forceFull overrides',
        () async {
      final longText = List.generate(
        8,
        (i) =>
            'Sentence number ${i + 1} gives additional context and helpful schedule information for today.',
      ).join(' ');

      expect(VoiceService.isLongForSpeech(longText), isTrue);
      final summary = VoiceService.buildSpokenSummary(longText);
      expect(summary.length, lessThanOrEqualTo(VoiceService.shortSpeechMaxChars));
      expect(summary, contains('Sentence number 1'));

      final secrets = await _buildTestSecrets();
      final sentTexts = <String>[];
      final mockClient = MockClient((req) async {
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        sentTexts.add((decoded['text'] ?? '').toString());
        return http.Response.bytes(List<int>.filled(256, 7), 200);
      });
      final voice = VoiceService(
        secrets,
        skipPlatformInit: true,
        httpClient: mockClient,
      );

      await voice.speak(longText);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final spokenShort = sentTexts.join(' ');
      expect(
        spokenShort.length,
        lessThanOrEqualTo(VoiceService.shortSpeechMaxChars + 10),
      );

      sentTexts.clear();
      await voice.speak(longText, forceFull: true);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final spokenFull = sentTexts.join(' ');
      expect(spokenFull.length, greaterThan(spokenShort.length));
    });

    testWidgets(
        'ChatBubble shows "Read full answer" for long replies & VoiceSettingsScreen toggles Short summary',
        (tester) async {
      final secrets = await _buildTestSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );

      final longMsg = ChatMessage(
        id: 'b_long',
        text: List.generate(
          8,
          (i) => 'Detailed reply sentence ${i + 1} with plenty of context.',
        ).join(' '),
        isUser: false,
        timestamp: DateTime(2026, 12, 15, 10, 0),
      );

      var readFullTapped = false;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ChatBubble(
                    message: longMsg,
                    onSpeak: () {},
                    onSpeakFull: () => readFullTapped = true,
                  ),
                  const Expanded(child: VoiceSettingsScreen()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Read full answer'), findsOneWidget);
      await tester.tap(find.text('Read full answer'));
      await tester.pump();
      expect(readFullTapped, isTrue);

      expect(find.text('Short summary'), findsOneWidget);
      expect(find.text('Full reply'), findsOneWidget);
      expect(voice.shortSummaryMode, isTrue);

      await tester.tap(find.text('Full reply'));
      await tester.pumpAndSettle();
      expect(voice.shortSummaryMode, isFalse);
      await db.close();
    });

    test('GeminiAgentService prioritizes 3.1-flash-lite, fails over 404 across 3 candidates & skips bad thinkingConfig',
        () async {
      expect(GeminiAgentService.modelPriority.first, 'gemini-3.1-flash-lite');
      expect(
        GeminiAgentService.modelPriority.contains('gemini-3.8-flash'),
        isFalse,
      );

      final secrets = await _buildTestSecrets(geminiKey: 'AIzaTestFailover');
      await secrets.saveDiscoveredGeminiModel('gemini-2.5-flash-lite');
      final db = LocalDbService(inMemoryOnly: true);
      final hitModels = <String>[];
      int latestCalls = 0;

      final client = MockClient.streaming((req, bodyStream) async {
        final body = await bodyStream.bytesToString();
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"error":"offline"}')),
            503,
          );
        }
        final seg = req.url.pathSegments.last;
        final modelName = seg.split(':').first;
        hitModels.add(modelName);
        if (modelName == 'gemini-2.5-flash-lite') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"error":{"code":404,"message":"gone"}}')),
            404,
          );
        }
        if (modelName == 'gemini-3.1-flash-lite') {
          final parsed = jsonDecode(body) as Map<String, dynamic>;
          final genCfg = parsed['generationConfig'] as Map<String, dynamic>?;
          if (genCfg?.containsKey('thinkingConfig') == true) {
            return http.StreamedResponse(
              Stream.value(utf8.encode('{"error":{"code":400}}')),
              400,
            );
          }
          latestCalls++;
          final sse = 'data: ${jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {'text': 'Recovered cleanly!'}
                      ]
                    }
                  }
                ]
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"error":{"code":503}}')),
          503,
        );
      });

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: client,
      );

      final res1 = await agent.processMessage(userMessage: 'Hello there');
      expect(res1.reply, 'Recovered cleanly!');
      expect(hitModels, contains('gemini-2.5-flash-lite'));
      expect(hitModels, contains('gemini-3.1-flash-lite'));
      expect(latestCalls, 1);

      // Second turn must NOT send thinkingConfig again to the remembered model
      final res2 = await agent.processMessage(userMessage: 'Hello again');
      expect(res2.reply, 'Recovered cleanly!');
      expect(latestCalls, 2);
      await db.close();
    });
  });
}
