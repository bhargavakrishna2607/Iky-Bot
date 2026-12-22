import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/iky_live_screen.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/utils/latency_tracker.dart';
import 'package:iky_bot/widgets/chat_bubble.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SecretStoreService> _buildSecrets({
  String geminiKey = 'AIzaSyFakeKey1234567890',
}) async {
  SharedPreferences.setMockInitialValues({});
  final s = SecretStoreService(skipPlatformInit: true);
  if (geminiKey.isNotEmpty) {
    await s.saveGeminiApiKey(geminiKey);
  }
  return s;
}

http.StreamedResponse _modelsResponse() {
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
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LatencyTracker.instance.clearForTest();
  });

  group('v2.0.9+213 Hotfix — SSE parser, completion & history', () {
    test('parseSseByteStream handles split UTF-8 bytes and split JSON lines', () async {
      final fullSse = 'data: ${jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'Hello 🌍 '}
                  ],
                },
              }
            ],
            'usageMetadata': {'promptTokenCount': 42, 'candidatesTokenCount': 3},
          })}\n\n'
          'data: ${jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {'text': 'world!'}
                  ],
                },
              }
            ],
            'usageMetadata': {
              'promptTokenCount': 42,
              'candidatesTokenCount': 7,
              'thoughtsTokenCount': 0,
            },
          })}\n\n';

      final rawBytes = utf8.encode(fullSse);
      // Slice every 7 bytes so TCP chunks cut right through UTF-8 emoji bytes and JSON tokens.
      final chunks = <List<int>>[];
      for (int i = 0; i < rawBytes.length; i += 7) {
        final end = (i + 7) > rawBytes.length ? rawBytes.length : (i + 7);
        chunks.add(rawBytes.sublist(i, end));
      }

      final events = await GeminiAgentService.parseSseByteStream(
        Stream.fromIterable(chunks),
      ).toList();

      final combined = events.map((e) => e.textDelta ?? '').join();
      expect(combined, 'Hello 🌍 world!');
      expect(combined.contains('\uFFFD'), isFalse);
      expect(events.where((e) => e.finishReason != null).last.finishReason, 'STOP');
      expect(events.last.usage?['promptTokenCount'], 42);
      expect(events.last.usage?['candidatesTokenCount'], 7);
      expect(events.last.sseChunkCount, 2);
      expect(events.any((e) => e.malformedSse), isFalse);
    });

    test('parseSseByteStream flags truncated malformed JSON at EOF', () async {
      final brokenSse = 'data: ${jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'Partial start '}
                  ],
                },
              }
            ],
          })}\n\ndata: {"candidates":[{"content":{"parts":[{"text":"cut off';

      final events = await GeminiAgentService.parseSseByteStream(
        Stream.value(utf8.encode(brokenSse)),
      ).toList();

      expect(events.map((e) => e.textDelta ?? '').join(), 'Partial start ');
      expect(events.any((e) => e.malformedSse), isTrue);
    });

    test('streamMessage auto-continues on MAX_TOKENS and logs finishReason/tokens', () async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      int calls = 0;
      Map<String, dynamic>? capturedGenConfig;

      final client = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          return _modelsResponse();
        }
        calls++;
        final bodyStr = await bodyStream.bytesToString();
        final body = jsonDecode(bodyStr) as Map<String, dynamic>;
        capturedGenConfig = Map<String, dynamic>.from(body['generationConfig'] as Map);

        if (calls == 1) {
          final sse = 'data: ${jsonEncode({
                'candidates': [
                  {
                    'finishReason': 'MAX_TOKENS',
                    'content': {
                      'parts': [
                        {'text': 'First half of '}
                      ],
                    },
                  }
                ],
                'usageMetadata': {
                  'promptTokenCount': 100,
                  'candidatesTokenCount': 50,
                  'thoughtsTokenCount': 0,
                },
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {'text': 'the complete answer.'}
                    ],
                  },
                }
              ],
              'usageMetadata': {
                'promptTokenCount': 160,
                'candidatesTokenCount': 58,
                'thoughtsTokenCount': 0,
              },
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

      final trace = LatencyTrace(turnId: 't_max_tokens');
      final events = await agent
          .streamMessage(userMessage: 'Explain briefly', trace: trace)
          .toList();
      final finalRes = events.last.finalResponse!;

      expect(calls, 2);
      expect(capturedGenConfig?['maxOutputTokens'], 2048);
      expect(capturedGenConfig?['thinkingConfig'], {'thinkingBudget': 0});
      expect(finalRes.reply, 'First half of the complete answer.');
      expect(finalRes.isIncomplete, isFalse);
      expect(finalRes.finishReason, 'STOP');
      expect(trace.finishReason, 'STOP');
      expect(trace.promptTokens, 160);
      expect(trace.candidatesTokens, 58);
      expect(trace.toLogSummary(), contains('finish=STOP'));
      expect(trace.toLogSummary(), contains('tokens=160/58/0'));
      await db.close();
    });

    test('streamMessage marks isIncomplete=true when cut reply stays MAX_TOKENS after continuation', () async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);

      final client = MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('/models')) {
          return _modelsResponse();
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'MAX_TOKENS',
                  'content': {
                    'parts': [
                      {'text': 'Cut chunk '}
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

      final events = await agent.streamMessage(userMessage: 'Write a very long story').toList();
      final finalRes = events.last.finalResponse!;
      expect(finalRes.isIncomplete, isTrue);
      expect(finalRes.incompleteReason, 'Cut off at length limit');
      expect(finalRes.reply, contains('Cut chunk'));
      await db.close();
    });

    test('buildCleanHistoryContents excludes incomplete/stopped/error messages and orphan prompts', () {
      final now = DateTime.now();
      final clean = GeminiAgentService.buildCleanHistoryContents([
        ChatMessage(id: 'u1', text: 'Valid Q1', isUser: true, timestamp: now),
        ChatMessage(id: 'b1', text: 'Valid A1', isUser: false, timestamp: now),
        ChatMessage(id: 'u2', text: 'Cut question', isUser: true, timestamp: now),
        ChatMessage(
          id: 'b2',
          text: 'I run on direct instructions, you give a',
          isUser: false,
          timestamp: now,
          isIncomplete: true,
          incompleteReason: 'Incomplete',
        ),
        ChatMessage(id: 'u3', text: 'what ?', isUser: true, timestamp: now),
        ChatMessage(id: 'b3', text: 'My message', isUser: false, timestamp: now),
        ChatMessage(id: 'u4', text: 'Failed Q', isUser: true, timestamp: now),
        ChatMessage(
          id: 'b4',
          text: 'Something went wrong — please try again in a moment.',
          isUser: false,
          timestamp: now,
        ),
        ChatMessage(id: 'u5', text: 'Valid Q2', isUser: true, timestamp: now),
        ChatMessage(id: 'b5', text: 'Valid A2', isUser: false, timestamp: now),
      ]);

      final texts = clean.map((c) => ((c['parts'] as List).first as Map)['text']).toList();
      expect(texts, contains('Valid Q1'));
      expect(texts, contains('Valid A1'));
      expect(texts, contains('Valid Q2'));
      expect(texts, contains('Valid A2'));
      expect(texts.any((t) => t.toString().contains('direct instructions')), isFalse);
      expect(texts.contains('My message'), isFalse);
      expect(texts.any((t) => t.toString().contains('Something went wrong')), isFalse);
    });
  });

  group('v2.0.9+213 Hotfix — Strict Intent Routing (30+ phrases)', () {
    test('Conversational/ambiguous prompts bypass local shortcuts and stalling override', () async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      await db.createTodo(title: 'Physics Exam', dueDate: '2026-12-20');

      final client = MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('/models')) {
          return _modelsResponse();
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {'text': 'Loud and clear! Let me check anything else you need.'}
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

      final llmRouted = [
        'can you hear me',
        'can you hear me?',
        'so what u can do?',
        'what ?',
        '?',
        'how do u work',
        'can you explain quantum physics',
        'can you help me write a cover letter',
        'where can i see the best coffee shops',
        'did you say something',
        'hello iky',
        'what do you think about AI',
        'tell me a joke',
        'why is the sky blue',
        'summarize this paragraph for me',
        'can u hear me now',
        'who are you',
        'what is your name',
        'how are you doing today',
        'ok thanks',
      ];
      for (final p in llmRouted) {
        final local = await agent.tryInstantLocalIntentForTest(p);
        expect(local, isNull, reason: 'Phrase "$p" must go to Gemini, not local');
      }

      // Live turn for "can you hear me" must NOT be overwritten by saved task list
      // even when Gemini says "Let me check..."
      final res = await agent.processMessage(userMessage: 'can you hear me');
      expect(res.reply, contains('Loud and clear'));
      expect(res.reply.contains('Physics Exam'), isFalse);

      final localMatched = [
        'what are my tasks',
        'list my tasks',
        'show my to-dos',
        "what's the time",
        "today's schedule",
        "tomorrow's plan",
        'lock the screen',
        'did you add it',
        'where can i see that you have added',
        'what do you remember',
      ];
      for (final p in localMatched) {
        final local = await agent.tryInstantLocalIntentForTest(p);
        expect(local, isNotNull, reason: 'Phrase "$p" should still resolve locally');
      }
      await db.close();
    });
  });

  group('v2.0.9+213 Hotfix — ChatProvider queueing & incomplete persistence', () {
    test('Sending a second message while first is in flight queues cleanly without dropping either reply', () async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final firstGate = Completer<void>();
      int callNum = 0;

      final client = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          return _modelsResponse();
        }
        callNum++;
        final bodyStr = await bodyStream.bytesToString();
        final body = jsonDecode(bodyStr) as Map<String, dynamic>;
        final contents = body['contents'] as List<dynamic>;
        final lastUserText =
            ((contents.last as Map)['parts'] as List).first['text'] as String;
        if (callNum == 1) {
          await firstGate.future;
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {'text': 'Reply to: $lastUserText'}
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
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );

      final f1 = cp.sendMessage('can you hear me');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final f2 = cp.sendMessage('so what u can do?');
      firstGate.complete();
      await Future.wait([f1, f2]);

      final botTexts = cp.messages.where((m) => !m.isUser).map((m) => m.text).toList();
      expect(botTexts.any((t) => t.contains('Reply to: can you hear me')), isTrue);
      expect(botTexts.any((t) => t.contains('Reply to: so what u can do?')), isTrue);
      await db.close();
    });

    test('LocalDbService persists isIncomplete and incompleteReason across reload', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final convId = await db.ensureConversation(null);
      await db.addMessage(
        conversationId: convId,
        message: ChatMessage(
          id: 'inc_1',
          text: 'Halfway stopped reply',
          isUser: false,
          timestamp: DateTime.now(),
          isIncomplete: true,
          incompleteReason: 'Stopped',
        ),
      );

      final loaded = await db.getConversationMessages(convId);
      expect(loaded.length, 1);
      expect(loaded.first.isIncomplete, isTrue);
      expect(loaded.first.incompleteReason, 'Stopped');
      await db.close();
    });
  });

  group('v2.0.9+213 Hotfix — ChatBubble & IkyLive plain-text rendering', () {
    test('linkifyPlainEntities unwraps backticked emails so emails never stay inline code', () {
      const raw = '• Salesforce (`salesforce@mail.salesforce.com`) and user@example.com';
      final linked = ChatBubble.linkifyPlainEntities(raw);
      expect(linked.contains('`salesforce@mail.salesforce.com`'), isFalse);
      expect(linked, contains('[salesforce@mail.salesforce.com](mailto:salesforce@mail.salesforce.com)'));
      expect(linked, contains('[user@example.com](mailto:user@example.com)'));
    });

    test('cleanStreamingMarkdown trims trailing unclosed markers while streaming', () {
      expect(
        ChatBubble.cleanStreamingMarkdown('You have 5 emails: *'),
        'You have 5 emails:',
      );
      expect(
        ChatBubble.cleanStreamingMarkdown('Normal complete text.'),
        'Normal complete text.',
      );
    });

    test('IkyLiveScreen.plainTextForDisplay strips underscores, asterisks, and backticks', () {
      expect(
        IkyLiveScreen.plainTextForDisplay(
          '**Loud** and _clear_ — view under `Tasks > To-do` or [Docs](https://example.com)',
        ),
        'Loud and clear — view under Tasks > To-do or Docs',
      );
    });

    testWidgets('ChatBubble shows Incomplete pill and invokes onRetry callback', (tester) async {
      bool retried = false;
      final msg = ChatMessage(
        id: 'm_inc',
        text: 'Partial answer',
        isUser: false,
        timestamp: DateTime.now(),
        isIncomplete: true,
        incompleteReason: 'Stopped',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatBubble(
              message: msg,
              onRetry: () => retried = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Stopped'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(retried, isTrue);
    });
  });

  group('v2.0.9+214 Updater — New repo owner & redirect handling', () {
    test('AppUpdaterService queries bhargavakrishna2607/Iky-Bot by default', () async {
      expect(AppUpdaterService.githubRepo, 'bhargavakrishna2607/Iky-Bot');
      expect(
        AppUpdaterService.latestReleaseApiUrl,
        'https://api.github.com/repos/bhargavakrishna2607/Iky-Bot/releases/latest',
      );
      expect(
        AppUpdaterService.releasesPageUrl,
        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest',
      );

      final seenUrls = <String>[];
      final client = MockClient((req) async {
        seenUrls.add(req.url.toString());
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.0.9',
            'html_url':
                'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.0.9',
            'body': 'Hotfix notes (214)',
            'assets': [],
          }),
          200,
        );
      });

      final updater = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.9',
        buildNumberOverride: 214,
        httpClient: client,
      );
      final status = await updater.checkForUpdates(forceRefresh: true);
      expect(status, UpdateCheckStatus.upToDate);
      expect(
        seenUrls,
        [
          'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest',
          'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest/download/latest.json',
          'https://api.github.com/repos/bhargavakrishna2607/Iky-Bot/releases/latest',
        ],
      );
    });

    test('AppUpdaterService follows 301/308 redirects to new repo location', () async {
      final visited = <String>[];
      final client = MockClient((req) async {
        visited.add(req.url.toString());
        if (visited.length == 1) {
          return http.Response(
            '',
            301,
            headers: {
              'location':
                  'https://api.github.com/repos/bhargavakrishna2607/Iky-Bot/releases/latest',
            },
          );
        }
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.1.0',
            'html_url':
                'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.0',
            'body': 'New version after redirect',
            'assets': [
              {
                'name': 'IkyBot-2.1.0-arm64-v8a.apk',
                'browser_download_url':
                    'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.1.0/IkyBot-2.1.0-arm64-v8a.apk',
                'size': 28000000,
              },
            ],
          }),
          200,
        );
      });

      final updater = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.9',
        buildNumberOverride: 214,
        apiUrlOverride:
            'https://api.github.com/repos/bk5859200-blip/Iky-Bot/releases/latest',
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a'],
      );
      final status = await updater.checkForUpdates(forceRefresh: true);
      expect(status, UpdateCheckStatus.updateAvailable);
      expect(updater.latestRelease?.version, '2.1.0');
      expect(visited, [
        'https://api.github.com/repos/bk5859200-blip/Iky-Bot/releases/latest',
        'https://api.github.com/repos/bhargavakrishna2607/Iky-Bot/releases/latest',
      ]);
    });
  });
}
