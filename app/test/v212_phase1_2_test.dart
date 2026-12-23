import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/feedback_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/speed_check_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FlakyDbService extends LocalDbService {
  bool failEnsureConversation = false;
  bool failAddMessage = false;

  _FlakyDbService() : super(inMemoryOnly: true);

  @override
  Future<String> ensureConversation(
    String? conversationId, {
    String title = 'New Chat',
  }) async {
    if (failEnsureConversation) {
      throw StateError('Simulated transient DB lock on ensureConversation');
    }
    return super.ensureConversation(conversationId, title: title);
  }

  @override
  Future<void> addMessage({
    required String conversationId,
    required message,
  }) async {
    if (failAddMessage) {
      throw StateError('Simulated transient DB lock on addMessage');
    }
    return super.addMessage(conversationId: conversationId, message: message);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.2 Phase 1 — Crash Dialog (ApplicationExitInfo & Breadcrumbs)', () {
    test('Fatal OS exits prompt with exit_reason and <= 30 sanitized breadcrumbs; clearPending prevents repeat', () async {
      final dir = Directory.systemTemp.createTempSync('iky_v212_crash_fatal_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = CrashReportStore.instance;
      store.setDirOverrideForTest(dir);
      store.setExitInfoOverrideForTest(() async => {
            'supported': true,
            'reasonName': 'REASON_ANR',
            'description': 'Input dispatching timed out mail=user@example.com',
            'timestampMs': 1700000123456,
            'isFatal': true,
          });

      for (int i = 0; i < 40; i++) {
        store.recordBreadcrumb('Screen$i', 'tap_btn_$i');
      }
      expect(store.breadcrumbs.length, 30);

      final pending = await store.loadPending();
      expect(pending, isNotNull);
      expect(pending!['exit_reason'], 'REASON_ANR');
      expect(pending['exit_description'].toString(), isNot(contains('@')));
      expect((pending['breadcrumbs'] as List).length, 30);

      await store.clearPending();
      store.setExitInfoOverrideForTest(() async => {
            'supported': true,
            'reasonName': 'REASON_ANR',
            'timestampMs': 1700000123456,
            'isFatal': true,
          });
      // Same timestamp must NEVER prompt twice
      expect(await store.loadPending(), isNull);
    });

    test('Non-fatal OS exits suppress dialog and clear stale Dart error files', () async {
      final nonFatalReasons = [
        'REASON_USER_REQUESTED',
        'REASON_USER_STOPPED',
        'REASON_LOW_MEMORY',
        'REASON_PACKAGE_UPDATED',
        'REASON_EXIT_SELF',
      ];
      for (final reason in nonFatalReasons) {
        final dir = Directory.systemTemp.createTempSync('iky_v212_nonfatal_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final store = CrashReportStore.instance;
        store.setDirOverrideForTest(dir);
        await store.recordCrash(
          StateError('Stale non-fatal async error'),
          StackTrace.current,
          source: 'platform_async',
        );
        store.setExitInfoOverrideForTest(() async => {
              'supported': true,
              'reasonName': reason,
              'timestampMs': 1700000999999,
              'isFatal': false,
            });
        final pending = await store.loadPending();
        expect(pending, isNull, reason: 'Expected no crash dialog for $reason');
      }
    });

    test('isFatalDartError ignores layout overflows, disposed setState, and transient network errors', () {
      expect(
        CrashReportStore.isFatalDartError(
          FlutterError('A RenderFlex overflowed by 12 pixels on the right.'),
        ),
        isFalse,
      );
      expect(
        CrashReportStore.isFatalDartError(
          StateError('setState() called after dispose(): Foo#1234'),
        ),
        isFalse,
      );
      expect(
        CrashReportStore.isFatalDartError(
          const SocketException('Failed host lookup'),
        ),
        isFalse,
      );
      expect(
        CrashReportStore.isFatalDartError(
          StateError('Null check operator used on a null value'),
        ),
        isTrue,
      );
    });
  });

  group('v2.1.2 Phase 2 — AI Errors, Local Shortcuts, Key Health & Headers', () {
    test('parseGeminiErrorDetails detects Android app restriction, invalid key, permission denied, and 429', () {
      final androidBlocked = GeminiAgentService.parseGeminiErrorDetails(
        403,
        '{"error":{"status":"PERMISSION_DENIED","details":[{"reason":"API_KEY_ANDROID_APP_BLOCKED"}]}}',
      );
      expect(androidBlocked.isAndroidBlocked, isTrue);
      expect(androidBlocked.isKeyError, isTrue);
      expect(androidBlocked.userMessage, contains('Android app restrictions'));
      expect(androidBlocked.userMessage, contains('API_KEY_ANDROID_APP_BLOCKED'));

      final invalidKey = GeminiAgentService.parseGeminiErrorDetails(
        400,
        '{"error":{"message":"API key not valid","details":[{"reason":"API_KEY_INVALID"}]}}',
      );
      expect(invalidKey.isKeyError, isTrue);
      expect(invalidKey.userMessage, contains('API_KEY_INVALID'));
      expect(invalidKey.userMessage, contains('Fix AI Key'));

      final permDenied = GeminiAgentService.parseGeminiErrorDetails(
        403,
        '{"error":{"status":"PERMISSION_DENIED"}}',
      );
      expect(permDenied.isKeyError, isTrue);
      expect(permDenied.userMessage, contains('PERMISSION_DENIED'));

      final quota = GeminiAgentService.parseGeminiErrorDetails(429, '{}');
      expect(quota.isKeyError, isFalse);
      expect(quota.userMessage, contains('resets daily'));
      expect(quota.userMessage, contains('HTTP 429'));
    });

    test('Local shortcut "What are my tasks?" works with rejected key and transient DB errors', () async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      final fakeKey = ['AIza', 'SyFakeInvalidTestKey123456'].join();
      await secrets.saveGeminiApiKey(fakeKey);
      await secrets.recordGeminiKeyHealth(
        ok: false,
        result: 'HTTP 403 (API_KEY_INVALID)',
      );
      expect(secrets.isGeminiKeyKnownRejected, isTrue);

      int llmCalls = 0;
      final client = MockClient((_) async {
        llmCalls++;
        return http.Response('unexpected', 500);
      });

      final db = _FlakyDbService();
      await db.initializeAndSeed();
      await db.createTodo(title: 'Finish algebra homework');
      db.failEnsureConversation = true;
      db.failAddMessage = true;

      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tasks = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        httpClient: client,
      );
      final chat = ChatProvider(
        db: db,
        agent: agent,
        voiceService: voice,
        taskProvider: tasks,
        skipPlatformInit: true,
        autoInit: false,
      );

      await chat.sendMessage('What are my tasks?');
      expect(llmCalls, 0);
      final reply = chat.messages.last.text;
      expect(reply, isNot(contains('Something went wrong')));
      expect(reply, contains('Finish algebra homework'));

      // Non-local prompt with known-rejected key skips firing HTTP requests
      await chat.sendMessage('Explain quantum tunneling');
      expect(llmCalls, 0);
      final rejectedReply = chat.messages.last.text;
      expect(rejectedReply, contains("Your Gemini key isn't accepted"));
      expect(chat.messages.last.actionLabel, 'Fix AI Key');

      await db.close();
    });

    test('All Gemini HTTP calls include X-Android-Package and X-Android-Cert headers', () async {
      final capturedHeaders = <String, Map<String, String>>{};
      final client = MockClient((req) async {
        final key = '${req.method} ${req.url.path}';
        capturedHeaders[key] = Map<String, String>.from(req.headers);
        if (req.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }),
            200,
          );
        }
        return http.Response(
          'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': 'ok'}]}, 'finishReason': 'STOP'}]})}\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });

      final secrets = SecretStoreService(skipPlatformInit: true);
      final fakeKey = ['AIza', 'SyFakeHeaderCheckKey123456'].join();
      final db = LocalDbService(inMemoryOnly: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: client,
      );

      final verify = await agent.verifyAndSaveApiKey(fakeKey);
      expect(verify.ok, isTrue);
      await agent.discoverFastestModel(forceRefresh: true);
      await agent.processMessage(userMessage: 'Hello there');
      await SpeedCheckService(secrets, httpClient: client).run();

      final geminiEntries = capturedHeaders.entries
          .where((e) => e.key.contains('models'))
          .toList();
      expect(geminiEntries.length, greaterThanOrEqualTo(2));
      for (final entry in geminiEntries) {
        final h = entry.value.map((k, v) => MapEntry(k.toLowerCase(), v));
        expect(
          h['x-android-package'],
          GeminiAgentService.androidPackageName,
          reason: 'Missing X-Android-Package on ${entry.key}',
        );
        expect(
          h['x-android-cert'],
          GeminiAgentService.releaseCertSha1,
          reason: 'Missing X-Android-Cert on ${entry.key}',
        );
      }

      await db.close();
    });
  });
}
