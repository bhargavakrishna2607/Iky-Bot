import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
import 'package:iky_bot/theme/app_colors.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _relativeLuminance(Color c) {
  double chan(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * chan(c.r) + 0.7152 * chan(c.g) + 0.0722 * chan(c.b);
}

double _contrastRatio(Color a, Color b) {
  final l1 = _relativeLuminance(a);
  final l2 = _relativeLuminance(b);
  return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
}

class _FakeEmailService extends EmailService {
  final List<Map<String, dynamic>> stub;
  _FakeEmailService(super.secrets, [List<Map<String, dynamic>>? custom])
      : stub = custom ??
            [
              {
                'subject': 'Weekly newsletter digest & sale offer',
                'sender': 'promo@example.com',
                'snippet': 'Unsubscribe anytime',
                'date': 'Today',
              },
              {
                'subject': 'Action required: Project invoice deadline',
                'sender': 'billing@example.com',
                'snippet': 'Payment due today',
                'date': 'Today',
              },
            ];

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
  _FakeCalendarService(super.secrets) : super(skipPlatformInit: true);

  @override
  bool get isConfigured => true;

  @override
  Future<List<Map<String, dynamic>>> getTodayAgenda() async => [
        // Deliberately out of chronological order to confirm BriefingService sorts by time.
        {
          'title': 'Client sync',
          'start_time': '05:00 PM',
        },
        {
          'title': 'Early standup',
          'start_time': '09:00 AM',
        },
        {
          'title': 'Design review',
          'start_time': '03:30 PM',
        },
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Dark tertiary text meets WCAG AA 4.5:1 contrast against darkCard', () {
    final ratio =
        _contrastRatio(AppColors.darkTextTertiary, AppColors.darkCard);
    expect(ratio, greaterThanOrEqualTo(4.5));
  });

  test('BriefingService prioritizes overdue to-dos, urgent mail, upcoming events, and null subjects', () async {
    final secrets = SecretStoreService(skipPlatformInit: true);
    final db = LocalDbService(secrets: secrets, inMemoryOnly: true);
    await db.initialize();
    await db.createTodo(title: 'Submit tax form', dueDate: '2026-12-24');
    await db.createTodo(title: 'Buy coffee', dueDate: '2026-12-26', dueTime: '16:00');

    final briefing = await BriefingService(
      db,
      _FakeEmailService(secrets),
      _FakeCalendarService(secrets),
    ).buildTodayBriefing(
      userName: 'Alex',
      nowOverride: DateTime(2026, 12, 26, 11, 30),
    );

    expect(briefing.unreadEmailsCount, 1); // promo newsletter excluded!
    expect(briefing.items.first.title, 'Submit tax form');
    expect(briefing.items.first.priority, 'urgent');
    expect(briefing.speechText, contains('overdue'));
    expect(briefing.speechText, contains('Design review'));
    expect(briefing.speechText, isNot(contains('Early standup')));
    expect(briefing.speechText, contains('Action required: Project invoice deadline'));
    expect(briefing.speechText, contains('1 promo filtered'));
    expect(briefing.speechText, isNot(contains('Over to you.')));

    // Empty / null email subjects never render "null".
    final nullSubjBriefing = await BriefingService(
      db,
      _FakeEmailService(secrets, [
        {'subject': null, 'sender': '', 'snippet': 'urgent deadline', 'date': 'Today'},
      ]),
      _FakeCalendarService(secrets),
    ).buildTodayBriefing(nowOverride: DateTime(2026, 12, 26, 11, 30));
    expect(nullSubjBriefing.speechText, isNot(contains('null')));
    expect(nullSubjBriefing.items.any((i) => i.title.contains('(No subject)')), isTrue);
    await db.close();
  });

  test('Memory retrieval uses stem + category boosting and preserves honest recency', () async {
    final secrets = SecretStoreService(skipPlatformInit: true);
    final db = LocalDbService(secrets: secrets, inMemoryOnly: true);
    await db.initialize();
    await db.upsertMemory(
      text: 'Has morning gym workouts on weekdays',
      category: 'routine',
      source: 'explicit',
    );
    await db.upsertMemory(
      text: 'Preparing for linear algebra exam next month',
      category: 'goal',
      source: 'explicit',
    );
    await db.upsertMemory(
      text: 'Keeps desk lamp on warm white',
      category: 'fact',
      source: 'explicit',
    );

    final allBefore = await db.listMemoryItems();
    final unrelatedBefore =
        allBefore.firstWhere((m) => m.text.contains('desk lamp')).lastUsedAt;

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final ranked = await db.retrieveRelevantMemories('exams morning routine');
    expect(ranked.first.category, anyOf('routine', 'goal'));
    expect(ranked[1].category, anyOf('routine', 'goal'));

    final allAfter = await db.listMemoryItems();
    final unrelatedAfter =
        allAfter.firstWhere((m) => m.text.contains('desk lamp')).lastUsedAt;
    expect(unrelatedAfter, unrelatedBefore);
    await db.close();
  });

  test('VoiceService cleans symbols, code blocks, and abbreviations naturally', () {
    final cleaned = VoiceService.prepareForSpeech(
      'Check Tasks > To-do & Notes.\n```dart\nprint(1);\n```\nMeet Dr. Rao at 07:00.',
    );
    expect(cleaned, contains('Tasks, then To-do and Notes'));
    expect(cleaned, contains('Code is on screen.'));
    expect(cleaned, contains('seven a.m.'));

    final parts = VoiceService.splitSentences(
      'Meet Dr. Rao at 7 p.m. Release 2.2 is live! Ready?',
    );
    expect(parts.length, 3);
    expect(parts[0], 'Meet Dr. Rao at 7 p.m.');
    expect(parts[1], 'Release 2.2 is live!');
    expect(parts[2], 'Ready?');
  });

  test('EmailService cleans HTML/CSS/quotes and separates promos from real human mail', () {
    final cleaned = EmailService.cleanHtmlSnippet(
      '<html><style>.btn{color:#fff;}</style><script>alert(1)</script>'
      '<p>Hi Alex,&nbsp;can we move the demo to 3 PM?</p>'
      'On Fri, Dec 25, 2026 Alex wrote: &gt; old quote</html>',
    );
    expect(cleaned, isNot(contains('.btn')));
    expect(cleaned, isNot(contains('alert')));
    expect(cleaned, isNot(contains('old quote')));
    expect(cleaned, contains('Hi Alex, can we move the demo to 3 PM?'));

    final ranked = EmailService.buildRankedInboxSnapshot([
      {
        'id': 'm1',
        'sender': 'Store <deals@shop.example.com>',
        'subject': '50% off weekend sale',
        'snippet': 'Unsubscribe anytime',
        'has_list_unsubscribe': true,
      },
      {
        'id': 'm2',
        'sender': 'Cloud <noreply@cloud.example.com>',
        'subject': 'New sign-in detected',
        'snippet': 'Verification code 123456',
        'auto_submitted': 'auto-generated',
      },
      {
        'id': 'm3',
        'sender': '"Priya Rao" <priya@acme.example.com>',
        'subject': 'Re: Sprint deadline moved to Monday',
        'snippet': 'Can you confirm the updated slides?',
        'label_ids': ['INBOX'],
      },
      {
        'id': 'm4',
        'sender': 'News <digest@blog.example.com>',
        'subject': 'Weekly roundup',
        'label_ids': ['CATEGORY_PROMOTIONS'],
      },
    ]);

    expect(ranked['total_unread_scanned'], 4);
    expect(ranked['important_count'], 1);
    expect(ranked['filtered_promo_count'], 2);
    expect(ranked['automated_count'], 1);
    final emails = ranked['emails'] as List<Map<String, dynamic>>;
    expect(emails.first['sender'], 'Priya Rao');
    expect(emails.first['category'], 'primary');
  });

  test('Updater offers v2.2.2+220 to v2.2.1+219 devices and reports upToDate on v2.2.2+220', () async {
    final latestJson = jsonEncode({
      'versionName': '2.2.2',
      'build': 220,
      'notes': '- Smaller sharp logo & 1.5s intro\n- Real email & briefing accuracy',
      'apks': {
        'arm64-v8a': {
          'name': 'IkyBot-2.2.2-arm64-v8a.apk',
          'sha256': '1111111111111111111111111111111111111111111111111111111111111111',
        },
        'armeabi-v7a': {
          'name': 'IkyBot-2.2.2-armeabi-v7a.apk',
          'sha256': '2222222222222222222222222222222222222222222222222222222222222222',
        },
      },
    });
    final client = MockClient((req) async {
      final u = req.url.toString();
      if (req.method == 'HEAD' && u.endsWith('/releases/latest')) {
        return http.Response(
          '',
          302,
          headers: {
            'location': 'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.2.2',
          },
        );
      }
      if (u.endsWith('/latest.json')) return http.Response(latestJson, 200);
      return http.Response('Not found', 404);
    });

    final prev = AppUpdaterService(
      versionOverride: '2.2.1',
      buildNumberOverride: 2219,
      httpClient: client,
      supportedAbisOverride: const ['arm64-v8a'],
    );
    await prev.initialize();
    await prev.checkForUpdates(forceRefresh: true);
    expect(prev.status, UpdateCheckStatus.updateAvailable);
    expect(prev.latestRelease?.version, '2.2.2');
    expect(prev.latestRelease?.buildNumber, 220);
    expect(
      AppUpdaterService.selectApkAsset(prev.latestRelease!.assets, const ['arm64-v8a'])?.name,
      'IkyBot-2.2.2-arm64-v8a.apk',
    );

    final cur = AppUpdaterService(
      versionOverride: '2.2.2',
      buildNumberOverride: 2220,
      httpClient: client,
      supportedAbisOverride: const ['arm64-v8a'],
    );
    await cur.initialize();
    await cur.checkForUpdates(forceRefresh: true);
    expect(cur.status, UpdateCheckStatus.upToDate);
  });

  testWidgets('HomeScreen opens written Daily Briefing sheet with prioritized badges', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final secrets = SecretStoreService(skipPlatformInit: true);
    final db = LocalDbService(inMemoryOnly: true);
    await db.initialize();
    await db.createTodo(title: 'Overdue reading', dueDate: '2020-01-01');
    final email = _FakeEmailService(secrets);
    final cal = _FakeCalendarService(secrets);
    final voice = VoiceService(secrets, skipPlatformInit: true);
    final notifs = LocalNotificationService(skipPlatformInit: true);
    final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
    final agent = GeminiAgentService(secrets: secrets, db: db, email: email, calendar: cal);
    final cp = ChatProvider(agent: agent, db: db, voiceService: voice, taskProvider: tp, skipPlatformInit: true);
    final settings = SettingsProvider(secrets: secrets, db: db, email: email, calendar: cal, voice: voice, notifications: notifs, skipPlatformInit: true);
    final briefing = BriefingService(db, email, cal);
    final updater = AppUpdaterService(skipPlatformInit: true);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: tp),
          ChangeNotifierProvider.value(value: cp),
          ChangeNotifierProvider.value(value: voice),
          ChangeNotifierProvider.value(value: updater),
          Provider.value(value: briefing),
          Provider.value(value: db),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const HomeScreen(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Daily Briefing'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Listen'), findsOneWidget);
    expect(find.text('Prioritize'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Overdue reading'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Urgent'), findsWidgets);
    expect(find.text('Overdue reading'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await db.close();
  });
}
