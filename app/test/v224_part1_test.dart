import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/theme/app_colors.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:iky_bot/utils/time_formatter.dart';
import 'package:iky_bot/widgets/iky_motion.dart';
import 'package:iky_bot/widgets/whats_new_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _lum(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrast(Color a, Color b) {
  final l1 = _lum(a);
  final l2 = _lum(b);
  return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
}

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

  group('v2.2.4 Part 1 — Items 4, 5, 6, 7 & 8', () {
    testWidgets('light-mode linkColor meets WCAG AA >= 4.5:1 on white, cream, and subtle cards', (tester) async {
      late IkyPalette light;
      late IkyPalette dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(builder: (ctx) {
            light = IkyPalette.of(ctx);
            return const SizedBox();
          }),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Builder(builder: (ctx) {
            dark = IkyPalette.of(ctx);
            return const SizedBox();
          }),
        ),
      );
      expect(_contrast(light.linkColor, light.card), greaterThanOrEqualTo(4.5));
      expect(_contrast(light.linkColor, light.bg), greaterThanOrEqualTo(4.5));
      expect(
        _contrast(light.linkColor, light.cardSubtle),
        greaterThanOrEqualTo(4.5),
      );
      expect(_contrast(dark.linkColor, dark.card), greaterThanOrEqualTo(4.5));
    });

    testWidgets('ikyLargeSliverAppBar allows 2 lines and clears back arrow when collapsed', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final ctrl = ScrollController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(ctx).push(
                    IkyRoute.push(
                      ctx,
                      Scaffold(
                        body: CustomScrollView(
                          controller: ctrl,
                          slivers: [
                            ikyLargeSliverAppBar(
                              pal: IkyPalette.of(ctx),
                              title: 'Notifications & Reminders',
                            ),
                            SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (_, i) => ListTile(title: Text('Row $i')),
                                childCount: 30,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      ctrl.jumpTo(120);
      await tester.pumpAndSettle();

      final titleRect = tester.getRect(find.text('Notifications & Reminders'));
      final backRect = tester.getRect(find.byType(BackButtonIcon));
      expect(titleRect.left, greaterThanOrEqualTo(backRect.right));
    });

    testWidgets('WhatsNewScreen displays concise header and wraps full subtitle without truncation', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const manifest = WhatsNewManifest(
        version: '2.2.4',
        title: 'Synced reminders, clearer light mode links, and smoother navigation',
        highlights: [
          WhatsNewHighlight(
            id: 'h1',
            iconKey: 'sparkles',
            title: 'Cleaner headers',
            description: 'Long titles wrap neatly onto two lines.',
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const WhatsNewScreen(manifest: manifest),
        ),
      );
      await tester.pump();
      expect(find.text("What's new in 2.2.4"), findsOneWidget);
      expect(find.text(manifest.title), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('updater initialize() parses cached latest.json (including UTF-8 BOM) and detects 2.2.4 on forceRefresh', () async {
      final cachedLatest = jsonEncode({
        'versionName': '2.2.4',
        'build': 222,
        'notes': '- Bug fixes and improvements.',
        'apks': {
          'arm64-v8a': {
            'name': 'IkyBot-2.2.4-arm64-v8a.apk',
            'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          },
        },
      });
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'iky_updater_cached_json': '\uFEFF$cachedLatest',
        'iky_updater_cached_status': 200,
        'iky_updater_cached_at_ms': nowMs,
        'iky_onboarding_done': true,
        'iky_last_seen_app_version': '2.2.3',
      });

      final updaterFromCache = AppUpdaterService(
        versionOverride: '2.2.3',
        buildNumberOverride: 2221,
      );
      await updaterFromCache.initialize();
      expect(updaterFromCache.status, UpdateCheckStatus.updateAvailable);
      expect(updaterFromCache.latestRelease?.version, '2.2.4');
      expect(updaterFromCache.latestRelease?.buildNumber, 222);

      // Also verify an installed v2.2.3 calling forceRefresh: true against live latest.json detects 2.2.4
      final mockClient = MockClient((req) async {
        if (req.method == 'HEAD') {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.2.4',
            },
          );
        }
        return http.Response(cachedLatest, 200);
      });
      final updaterForce = AppUpdaterService(
        versionOverride: '2.2.3',
        buildNumberOverride: 2221,
        httpClient: mockClient,
      );
      final res = await updaterForce.checkForUpdates(forceRefresh: true);
      expect(res, UpdateCheckStatus.updateAvailable);
      expect(updaterForce.latestRelease?.version, '2.2.4');
      expect(updaterForce.bestDownloadUrl, contains('IkyBot-2.2.4'));
    });
  });
}
