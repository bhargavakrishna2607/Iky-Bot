import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/speed_check_service.dart';
import 'package:iky_bot/utils/latency_tracker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LatencyTracker.instance.resetForTest();
  });

  group('v2.1.1 Phase 2 — Speed Check & Fast-Fail 429 Handling', () {
    test('SpeedCheckService records internet, Gemini 200, and skipped ElevenLabs into LatencyTracker', () async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      await secrets.saveGeminiApiKey(['AIza', 'SySpeedTestDummy1234567890'].join());

      final client = MockClient.streaming((req, _) async {
        if (req.url.host.contains('clients3.google.com')) {
          return http.StreamedResponse(const Stream.empty(), 204);
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('data: {"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}\n\n')),
          200,
        );
      });

      final report = await SpeedCheckService(secrets, httpClient: client).run();
      expect(report.internet.status, 'good');
      expect(report.gemini.status, 'good');
      expect(report.gemini.summary, contains('Gemini replied in'));
      expect(report.elevenLabs.status, 'skipped');
      expect(LatencyTracker.instance.lastSpeedCheck, isNotNull);
      expect(LatencyTracker.instance.http200Count, 1);
    });

    test('SpeedCheckService maps Gemini 429 to daily limit plain-language message', () async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      await secrets.saveGeminiApiKey(['AIza', 'SyQuotaTestDummy1234567890'].join());

      final client = MockClient.streaming((req, _) async {
        if (req.url.host.contains('clients3.google.com')) {
          return http.StreamedResponse(const Stream.empty(), 204);
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{"error":"quota"}')), 429);
      });

      final report = await SpeedCheckService(secrets, httpClient: client).run();
      expect(report.gemini.status, 'error');
      expect(report.gemini.summary, contains('daily limit is used up'));
      expect(LatencyTracker.instance.http429Count, 1);
    });

    test('GeminiAgentService fails fast on 429 (1 call, no retries/model walking) with Check usage action', () async {
      int geminiCalls = 0;
      final secrets = SecretStoreService(skipPlatformInit: true);
      await secrets.saveGeminiApiKey(['AIza', 'SyFast429Dummy1234567890'].join());
      final db = LocalDbService(inMemoryOnly: true);
      final client = MockClient.streaming((req, _) async {
        if (req.url.path.contains('streamGenerateContent')) {
          geminiCalls++;
          return http.StreamedResponse(Stream.value(utf8.encode('{"error":"rate"}')), 429);
        }
        return http.StreamedResponse(const Stream.empty(), 200);
      });

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        httpClient: client,
      );

      final res = await agent.processMessage(userMessage: 'Tell me a joke');
      expect(geminiCalls, 1);
      expect(res.reply, contains('free limit is used up'));
      expect(res.isIncomplete, isTrue);
      expect(res.actionType, 'open_gemini_usage');
      expect(res.actionLabel, 'Check usage');
      expect(LatencyTracker.instance.http429Count, 1);
      await db.close();
    });
  });
}
