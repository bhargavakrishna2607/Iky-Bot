import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/help_feedback_screen.dart';
import 'package:iky_bot/screens/settings_screen.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/feedback_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:iky_bot/utils/latency_tracker.dart';
import 'package:iky_bot/utils/performance_tracker.dart';
import 'package:iky_bot/utils/startup_trace.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LatencyTracker.instance.resetForTest();
  });

  group('v2.1.1 Phase 1 — Feedback, Diagnostics Privacy & Crash Reports', () {
    test('Diagnostics payload stays <=16KB and scrubs keys, emails, phones, profile name, and sample chat/todo text', () async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      final fakeGemini = ['AIza', 'SyTestDummyNotReal1234567890'].join();
      final fakeEleven = ['sk_', '0123456789abcdef', '0123456789abcdef'].join();
      await secrets.saveGeminiApiKey(fakeGemini);
      await secrets.saveElevenLabsApiKey(fakeEleven);

      final t = LatencyTracker.instance.startTrace('t1');
      t.model = 'gemini-3.1-flash-lite';
      t.mark('first_token');
      LatencyTracker.instance.finishTrace(t, logSummary: false);
      LatencyTracker.instance.recordGeminiStatus(statusCode: 200, model: 'gemini-3.1-flash-lite');
      LatencyTracker.instance.recordGeminiStatus(statusCode: 429, model: 'gemini-3.1-flash-lite');
      LatencyTracker.instance.recordGeminiStatus(statusCode: 503, model: 'gemini-3.1-flash-lite');
      LatencyTracker.instance.recordGeminiStatus(statusCode: null, isTimeout: true);

      // Inject dirty strings containing secret, email, phone, user name, and sample todo/chat text
      StartupTrace.instance.mark(
        'probe_leak',
        detail: 'key=$fakeGemini mail=alice@example.org phone=+91 98765 43210 user=RohanSample todo=BuySecretInsulin',
      );
      PerformanceTracker.instance.ensureStarted(skipPlatformProbe: true);

      final svc = FeedbackService(
        skipPlatformInit: true,
        deviceEnvOverride: () async => {
          'brand': 'Pixel',
          'model': '8a',
          'androidRelease': '15',
          'abi': 'arm64-v8a',
          'batterySaver': false,
          'networkType': 'wifi',
          'freeStorageBytes': 24 * 1024 * 1024 * 1024,
          'installSource': 'GitHub / direct install',
          'timezoneOffsetMinutes': 330,
        },
        permissionStatesOverride: () async => {
          'notifications': 'granted',
          'exact_alarms': 'granted',
          'microphone': 'denied',
          'calendar': 'granted',
          'battery_optimization': 'exempt',
        },
      );

      final updater = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.1',
        buildNumberOverride: 2216,
      );

      final diag = await svc.buildDiagnosticsPayload(
        updater: updater,
        secrets: secrets,
        emailConnected: true,
        wakeWordOn: false,
        userNameToScrub: 'RohanSample',
        extraBannedTerms: const ['BuySecretInsulin', 'SecretChatPhrase99'],
      );
      final encoded = jsonEncode(diag);

      // Size cap <= 16 KB
      expect(utf8.encode(encoded).length, lessThanOrEqualTo(16 * 1024));

      // Strict secret/PII scans must return zero hits
      expect(encoded, isNot(contains('AIza')));
      expect(encoded, isNot(contains('sk_0123')));
      expect(encoded, isNot(contains('@')));
      expect(encoded, isNot(contains('RohanSample')));
      expect(encoded, isNot(contains('98765 43210')));
      expect(encoded, isNot(contains('BuySecretInsulin')));
      expect(encoded, isNot(contains('SecretChatPhrase99')));

      // Expected telemetry counts and flags are present
      expect((diag['app'] as Map)['version'], '2.1.1');
      expect((diag['device'] as Map)['free_storage_band'], '16-64GB');
      expect((diag['device'] as Map)['timezone_offset'], 'UTC+05:30');
      expect((diag['features'] as Map)['voice_key_present'], isTrue);
      expect((diag['features'] as Map)['email_connected'], isTrue);
      final counts = ((diag['latency'] as Map)['http_counts'] as Map);
      expect(counts['200'], 1);
      expect(counts['429'], 1);
      expect(counts['5xx'], 1);
      expect(counts['timeouts'], 1);
    });

    test('CrashReportStore writes redacted trimmed stack, persists, and clears', () async {
      final dir = Directory.systemTemp.createTempSync('iky_crash_');
      addTearDown(() => dir.deleteSync(recursive: true));
      CrashReportStore.instance.setDirOverrideForTest(dir);

      final fakeCrashKey = ['AIza', 'SyFakeCrashDummy999999999999'].join();
      await CrashReportStore.instance.recordCrash(
        StateError('Bad token $fakeCrashKey mail=bob@test.com'),
        StackTrace.fromString(
          List.generate(30, (i) => '#$i frame_${i}_+919988776655').join('\n'),
        ),
        source: 'flutter_ui',
      );
      CrashReportStore.instance.setDirOverrideForTest(dir);
      final loaded = await CrashReportStore.instance.loadPending();
      expect(loaded, isNotNull);
      final summary = loaded!['summary'].toString();
      expect(summary, isNot(contains('AIza')));
      expect(summary, isNot(contains('bob@test.com')));
      expect(summary, isNot(contains('9988776655')));

      await CrashReportStore.instance.clearPending();
      expect(await CrashReportStore.instance.loadPending(), isNull);
    });

    test('Direct POST sends JSON with reference ID, queues + falls back to share sheet on failure', () async {
      bool shouldFail = false;
      bool shareCalled = false;
      String? postedRef;
      final client = MockClient((req) async {
        if (shouldFail) return http.Response('err', 500);
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        postedRef = decoded['reference_id']?.toString();
        return http.Response(jsonEncode({'ok': true}), 200);
      });

      final svc = FeedbackService(
        httpClient: client,
        endpointOverride: 'https://feedback.example.invalid',
        skipPlatformInit: true,
        shareOverride: (_) async {
          shareCalled = true;
          return true;
        },
      );

      // Success direct send
      final okRes = await svc.submitFeedback(
        type: FeedbackType.slowOrLaggy,
        message: 'Scrolling felt choppy',
        includeDiagnostics: false,
      );
      expect(okRes.sentDirectly, isTrue);
      expect(okRes.referenceId, startsWith('IKY-'));
      expect(okRes.referenceId, postedRef);
      expect(shareCalled, isFalse);

      // Failure queues offline and falls back to share sheet
      shouldFail = true;
      final failRes = await svc.submitFeedback(
        type: FeedbackType.bug,
        message: 'Crash on settings',
        includeDiagnostics: false,
      );
      expect(failRes.queuedOffline, isTrue);
      expect(failRes.openedShareSheet, isTrue);
      expect(shareCalled, isTrue);
      expect(await svc.getPendingQueueCount(), 1);

      // Retry drains queue once endpoint recovers
      shouldFail = false;
      final flushed = await svc.retryPendingQueue();
      expect(flushed, 1);
      expect(await svc.getPendingQueueCount(), 0);
    });

    testWidgets('HelpFeedbackScreen keeps reported reply OFF until explicitly toggled, and Settings links to it', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tasks = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(secrets: secrets, db: db, email: email, calendar: cal);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      final chat = ChatProvider(
        db: db,
        agent: agent,
        voiceService: voice,
        taskProvider: tasks,
        skipPlatformInit: true,
        autoInit: false,
      );
      final fb = FeedbackService(skipPlatformInit: true);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tasks),
            ChangeNotifierProvider.value(value: chat),
            ChangeNotifierProvider.value(value: voice),
            Provider.value(value: fb),
            Provider.value(value: db),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const HelpFeedbackScreen(
              initialType: FeedbackType.wrongOrCutoffReply,
              reportedReplyText: 'Cut-off sample reply text',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Help & feedback'), findsOneWidget);
      expect(find.text('Wrong or cut-off reply'), findsOneWidget);
      expect(find.text('Include this message'), findsOneWidget);

      // Open preview: reported_reply must NOT appear while switch is OFF
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('See exactly what will be sent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('See exactly what will be sent'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cut-off sample reply text'), findsNothing);

      // Toggle ON inside preview -> text appears
      await tester.tap(find.byType(SwitchListTile).last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Cut-off sample reply text'), findsOneWidget);

      // Close preview sheet before rendering SettingsScreen
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      // Settings hub shows Help & feedback row
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tasks),
            ChangeNotifierProvider.value(value: chat),
            ChangeNotifierProvider.value(value: voice),
            Provider.value(value: fb),
            Provider.value(value: db),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.scrollUntilVisible(
        find.text('Help & feedback'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Help & feedback'), findsOneWidget);
      await db.close();
    });
  });
}
