import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/screens/help_feedback_screen.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/feedback_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.2 Phase 3 — Developer Report Destinations & Fallback', () {
    test('Priority: endpoint first, then FEEDBACK_EMAIL with recipientEmail, then mailto fallback', () async {
      Map<String, dynamic>? capturedShareArgs;
      Uri? capturedMailto;
      bool endpointFail = false;

      final client = MockClient((req) async {
        if (endpointFail) return http.Response('err', 500);
        return http.Response(jsonEncode({'ok': true}), 200);
      });

      final both = FeedbackService(
        httpClient: client,
        endpointOverride: 'https://worker.example.invalid',
        feedbackEmailOverride: 'dev@example.com',
        skipPlatformInit: true,
        shareOverride: (args) async {
          capturedShareArgs = args;
          return true;
        },
      );
      expect(both.hasDeveloperDestination, isTrue);
      expect(both.destinationSummaryLabel, 'Direct upload to developer');

      final directOk = await both.submitFeedback(
        type: FeedbackType.bug,
        message: 'Direct works',
        includeDiagnostics: false,
      );
      expect(directOk.sentDirectly, isTrue);
      expect(capturedShareArgs, isNull);

      endpointFail = true;
      final fallbackToQueue = await both.submitFeedback(
        type: FeedbackType.bug,
        message: 'Endpoint down',
        includeDiagnostics: false,
      );
      expect(fallbackToQueue.queuedOffline, isTrue);
      expect(capturedShareArgs, isNull);

      // Email-only with share sheet failing -> mailto fallback
      final emailOnly = FeedbackService(
        feedbackEmailOverride: 'dev@example.com',
        skipPlatformInit: true,
        shareOverride: (_) async => false,
        launchMailtoOverride: (uri) async {
          capturedMailto = uri;
          return true;
        },
      );
      expect(emailOnly.hasDeveloperDestination, isTrue);
      expect(emailOnly.destinationSummaryLabel, contains('dev@example.com'));
      final mailRes = await emailOnly.submitFeedback(
        type: FeedbackType.idea,
        message: 'Add dark widget',
        includeDiagnostics: false,
      );
      expect(mailRes.openedShareSheet, isTrue);
      expect(capturedMailto, isNotNull);
      expect(capturedMailto!.scheme, 'mailto');
      expect(capturedMailto!.path, 'dev@example.com');
    });

    testWidgets('HelpFeedbackScreen enforces min 10 chars, shows Send, hides Share another way until failure, and lists My reports', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        voice: VoiceService(secrets, skipPlatformInit: true),
        skipPlatformInit: true,
      );

      final client = MockClient((req) async {
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({'ok': true, 'id': decoded['reference_id']}),
          201,
        );
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: secrets),
            Provider.value(
              value: FeedbackService(
                httpClient: client,
                skipPlatformInit: true,
                endpointOverride: 'https://feedback.example.invalid',
              ),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const HelpFeedbackScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Send'), findsOneWidget);
      expect(find.text('Share another way'), findsNothing);
      expect(find.text('See exactly what will be sent'), findsNothing);

      // Too short -> validation error
      await tester.enterText(find.byType(TextField), 'short');
      await tester.scrollUntilVisible(
        find.text('Send'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(find.text('Please write at least 10 characters.'), findsOneWidget);

      // Valid message -> success state + My reports
      await tester.enterText(
        find.byType(TextField),
        'This is a valid test bug report',
      );
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Thanks! Report IKY-'), findsOneWidget);
      expect(find.text('My reports'), findsOneWidget);
      expect(find.text('Sent'), findsOneWidget);
      await db.close();
    });
  });

  group('v2.1.2 Phase 4 — Tag-Only Update Check Fallback & Last Checked', () {
    AppUpdaterService makeUpdater(MockClient client, {String ver = '2.1.1', int build = 216}) {
      return AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: ver,
        buildNumberOverride: build,
        httpClient: client,
      );
    }

    test('HEAD redirect tag older/equal/newer works when latest.json missing and API returns 500/429', () async {
      // Case 1: older tag (v2.1.0) on installed 2.1.1 with API 500 -> aheadOfLatest
      final olderClient = MockClient((req) async {
        if (req.method == 'HEAD') {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.0',
            },
          );
        }
        if (req.url.path.endsWith('latest.json')) {
          return http.Response('Not found', 404);
        }
        return http.Response('Server error', 500);
      });
      final olderUpd = makeUpdater(olderClient);
      expect(await olderUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.aheadOfLatest);
      expect(olderUpd.lastCheckSource, 'head_redirect_only');
      expect(olderUpd.lastCheckedAt, isNotNull);

      // Case 2: equal tag (v2.1.1) with API 429 -> upToDate
      final equalClient = MockClient((req) async {
        if (req.method == 'HEAD') {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.1',
            },
          );
        }
        if (req.url.path.endsWith('latest.json')) {
          return http.Response('Not found', 404);
        }
        return http.Response('Rate limited', 429);
      });
      final equalUpd = makeUpdater(equalClient);
      expect(await equalUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.upToDate);

      // Case 3: newer tag (v2.1.2) with API throwing error -> updateAvailable with arm64 URL
      final newerClient = MockClient((req) async {
        if (req.method == 'HEAD') {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.2',
            },
          );
        }
        if (req.url.path.endsWith('latest.json')) {
          return http.Response('Not found', 404);
        }
        throw const SocketException('Temporary API drop');
      });
      final newerUpd = makeUpdater(newerClient);
      expect(await newerUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.updateAvailable);
      expect(newerUpd.lastCheckSource, 'head_redirect_only');
      expect(
        newerUpd.bestDownloadUrl,
        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.1.2/IkyBot-2.1.2-arm64-v8a.apk',
      );
    });

    test('API 429 without HEAD tag reports rateLimited; offline without tag reports offline', () async {
      final rlClient = MockClient((req) async {
        if (req.method == 'HEAD') return http.Response('err', 503);
        if (req.url.path.endsWith('latest.json')) return http.Response('err', 404);
        return http.Response('rate limited', 429);
      });
      final rlUpd = makeUpdater(rlClient);
      expect(await rlUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.rateLimited);

      final offClient = MockClient((_) async {
        throw const SocketException('No network');
      });
      final offUpd = makeUpdater(offClient);
      expect(await offUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.offline);
    });
  });
}
