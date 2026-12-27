import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/screens/iky_live_screen.dart';
import 'package:iky_bot/screens/tasks_screen.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:iky_bot/utils/time_formatter.dart';
import 'package:iky_bot/widgets/iky_intro_overlay.dart';
import 'package:iky_bot/widgets/voice_orb_widget.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBriefingEmailService extends EmailService {
  final List<Map<String, dynamic>> stub;
  _FakeBriefingEmailService(super.secrets, this.stub);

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
  Future<List<Map<String, dynamic>>> getTodayAgenda() async => const [];
}

Future<void> _configureImap(SecretStoreService secrets) async {
  await secrets.saveLinkedAccounts(
    gmailAddress: 'tester@example.com',
    gmailAppPassword: 'abcd efgh ijkl mnop',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TimeFormatter.defaultUse24Hour = false;
  });

  group('v2.2.3 — Tasks & ID-Linked Reminders Sync + Safe One-Time Repair', () {
    test('completing or deleting a to-do updates or deletes ONLY its ID-linked reminder', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);

      final todoA = (await db.createTodo(title: 'VALORANT'))!;
      final todoB = (await db.createTodo(title: 'VALORANT'))!;
      final remA = (await db.createReminder(
        title: 'VALORANT',
        dueDate: '2026-12-27 18:00',
        linkedItemId: todoA.id,
        linkedItemType: 'todo',
      ))['reminder'] as Map<String, dynamic>;
      final remB = (await db.createReminder(
        title: 'VALORANT',
        dueDate: '2026-12-29 19:00',
        linkedItemId: todoB.id,
        linkedItemType: 'todo',
      ))['reminder'] as Map<String, dynamic>;
      final remStandalone = (await db.createReminder(
        title: 'VALORANT',
        dueDate: '2026-12-30 20:00',
      ))['reminder'] as Map<String, dynamic>;

      // Completing todoA completes ONLY remA; remB and standalone stay active.
      await tp.toggleTodoDone(todoA.id);
      final activeAfterComplete = await db.listReminders(includeCompleted: false);
      expect(
        activeAfterComplete.map((r) => r['id']).toSet(),
        {remB['id'], remStandalone['id']},
      );
      final remARow = (await db.listReminders(includeCompleted: true))
          .firstWhere((r) => r['id'] == remA['id']);
      expect(remARow['is_completed'], anyOf(true, 1));

      // Reopen todoA, add a second ID-linked reminder, then delete todoA -> only todoA's reminders go.
      await tp.toggleTodoDone(todoA.id);
      final remA2 = (await db.createReminder(
        title: 'VALORANT',
        dueDate: '2026-12-28 19:00',
        linkedItemId: todoA.id,
        linkedItemType: 'todo',
      ))['reminder'] as Map<String, dynamic>;
      await tp.deleteTodoItem(todoA.id);

      final remainingIds = (await db.listReminders(includeCompleted: true))
          .map((r) => r['id'])
          .toSet();
      expect(remainingIds.contains(remA['id']), isFalse);
      expect(remainingIds.contains(remA2['id']), isFalse);
      expect(remainingIds, containsAll([remB['id'], remStandalone['id']]));

      // Completing a routine with the same title only affects its own ID-linked reminder.
      final routine = await db.createTask(title: 'VALORANT', timeOfDay: '21:00');
      final remRoutine = (await db.createReminder(
        title: 'VALORANT',
        dueDate: '2026-12-27 21:00',
        linkedItemId: routine.id,
        linkedItemType: 'task',
      ))['reminder'] as Map<String, dynamic>;
      await db.markTaskCompleted(routine.id, caller: 'test');
      final stillActive = (await db.listReminders(includeCompleted: false))
          .map((r) => r['id'])
          .toSet();
      expect(stillActive.contains(remRoutine['id']), isFalse);
      expect(stillActive, containsAll([remB['id'], remStandalone['id']]));

      await db.close();
    });

    test('one-time legacy repair protects future, undated, ambiguous duplicate, and post-close reminders', () async {
      final db = LocalDbService(inMemoryOnly: true);
      // Fixed clock straddling midnight (23:55 -> 00:05 next day) so the test
      // is deterministic regardless of wall-clock time or midnight rollover.
      final seedTime = DateTime(2026, 12, 27, 23, 55);
      final repairNow = DateTime(2026, 12, 28, 0, 5);
      db.nowOverride = () => seedTime;
      final now = repairNow;

      // 1) Old completed task "VALORANT" + stuck past orphan vs new future duplicate.
      final oldVal = (await db.createTodo(title: 'VALORANT'))!;
      await db.updateTodo(oldVal.id, done: true, caller: 'legacy_test');
      final closedAt = (await db.getTodo(oldVal.id))!.completedAt!;
      final oldCreatedIso = closedAt.subtract(const Duration(hours: 6)).toIso8601String();
      final oldDueIso = closedAt.subtract(const Duration(hours: 2)).toIso8601String();
      final futureCreatedIso = closedAt.add(const Duration(hours: 2)).toIso8601String();
      final futureDueIso = now.add(const Duration(days: 2)).toIso8601String();

      final stuckRem = (await db.createReminder(
        title: 'VALORANT',
        dueDate: oldDueIso,
      ))['reminder'] as Map<String, dynamic>;
      stuckRem['created_at'] = oldCreatedIso;

      final futureRem = (await db.createReminder(
        title: 'VALORANT',
        dueDate: futureDueIso,
      ))['reminder'] as Map<String, dynamic>;
      futureRem['created_at'] = futureCreatedIso;

      final undatedRem = (await db.createReminder(
        title: 'VALORANT',
        dueDate: 'Upcoming',
      ))['reminder'] as Map<String, dynamic>;
      undatedRem['created_at'] = oldCreatedIso;

      // 2) Two ambiguous past unlinked reminders sharing "Gym" -> skip both.
      final oldGym = await db.createTask(title: 'Gym', timeOfDay: '07:00');
      await db.markTaskCompleted(oldGym.id, caller: 'legacy_test');
      final gymClosed = (await db.getTask(oldGym.id))!.completedAt!;
      final gymRem1 = (await db.createReminder(
        title: 'Gym',
        dueDate: gymClosed.subtract(const Duration(hours: 3)).toIso8601String(),
      ))['reminder'] as Map<String, dynamic>;
      gymRem1['created_at'] = gymClosed.subtract(const Duration(hours: 5)).toIso8601String();
      final gymRem2 = (await db.createReminder(
        title: 'Gym',
        dueDate: gymClosed.subtract(const Duration(hours: 1)).toIso8601String(),
      ))['reminder'] as Map<String, dynamic>;
      gymRem2['created_at'] = gymClosed.subtract(const Duration(hours: 4)).toIso8601String();

      // 3) Active incomplete task "Read" + old completed "Read" -> leave unlinked reminder active.
      final oldRead = (await db.createTodo(title: 'Read'))!;
      await db.updateTodo(oldRead.id, done: true, caller: 'legacy_test');
      await db.createTodo(title: 'Read', dueDate: '2026-12-30');
      final readRem = (await db.createReminder(
        title: 'Read',
        dueDate: oldDueIso,
      ))['reminder'] as Map<String, dynamic>;
      readRem['created_at'] = oldCreatedIso;

      final repaired = await db.runOneTimeLegacyReminderRepair(now: now);
      expect(repaired.map((m) => m['id']).toList(), [stuckRem['id']]);

      final activeAfter = (await db.listReminders(includeCompleted: false))
          .map((r) => r['id'])
          .toSet();
      expect(
        activeAfter,
        containsAll([
          futureRem['id'],
          undatedRem['id'],
          gymRem1['id'],
          gymRem2['id'],
          readRem['id'],
        ]),
      );

      // Must be strictly one-time: subsequent runs never touch reminders again.
      final oldSolo = (await db.createTodo(title: 'Solo'))!;
      await db.updateTodo(oldSolo.id, done: true, caller: 'legacy_test');
      final soloClosed = (await db.getTodo(oldSolo.id))!.completedAt!;
      final soloRem = (await db.createReminder(
        title: 'Solo',
        dueDate: soloClosed.subtract(const Duration(hours: 2)).toIso8601String(),
      ))['reminder'] as Map<String, dynamic>;
      soloRem['created_at'] = soloClosed.subtract(const Duration(hours: 4)).toIso8601String();

      final secondRun = await db.runOneTimeLegacyReminderRepair(now: now);
      expect(secondRun, isEmpty);
      expect(
        (await db.listReminders(includeCompleted: false)).map((r) => r['id']),
        contains(soloRem['id']),
      );

      await db.close();
    });

    test('day change moves unfinished yesterday item from Today to Overdue', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);

      final day1 = DateTime(2026, 12, 26, 23, 58);
      final day2 = DateTime(2026, 12, 27, 0, 2);
      tp.nowOverride = day1;
      await tp.refreshOnResumeOrDayChange(day1);

      final item = (await db.createTodo(title: 'Submit lab report', dueDate: '2026-12-26'))!;
      expect(item.isOverdue(day1), isFalse);
      expect(item.isOverdue(day2), isTrue);

      await tp.loadTasks();
      expect(tp.overdueTodos, isEmpty);
      expect(tp.todayTodos.map((t) => t.title), ['Submit lab report']);

      final changed = await tp.refreshOnResumeOrDayChange(day2);
      expect(changed, isTrue);
      expect(tp.overdueTodos.map((t) => t.title), ['Submit lab report']);

      await db.close();
    });

    testWidgets('TasksScreen displays Overdue section separately from Today', (tester) async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final email = EmailService(secrets);
      final cal = _FakeCalendarService(secrets);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final today = DateTime(2026, 12, 27, 10, 0);
      tp.nowOverride = today;
      await db.createTodo(title: 'Old overdue item', dueDate: '2026-12-25');
      await db.createTodo(title: 'Current today item', dueDate: '2026-12-27');
      await tp.loadTasks();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const TasksScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Overdue'), findsOneWidget);
      expect(find.text('Old overdue item'), findsOneWidget);
      expect(find.text('Today'), findsWidgets);
      expect(find.text('Current today item'), findsOneWidget);
      expect(find.textContaining('Overdue (Dec 25)'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await db.close();
    });
  });

  group('v2.2.3 — Whole-Mailbox Email Search & Complete Briefing', () {
    test('searchEmails searches read/promo/spam aliases, deduplicates, sorts newest first, and formats friendly_date', () async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      await _configureImap(secrets);

      final fakeNow = DateTime.now();
      final olderIso = fakeNow.subtract(const Duration(days: 3)).toIso8601String();
      final newestIso = fakeNow.subtract(const Duration(hours: 2)).toIso8601String();
      final midIso = fakeNow.subtract(const Duration(days: 1)).toIso8601String();

      final service = EmailService(
        secrets,
        imapSearchOverride: (criteria, maxResults, includeBody) async => [
          {
            'id': 'epic-old',
            'sender': 'no-reply@epicgames.com',
            'subject': 'Epic Games Store Weekly Freebie',
            'snippet': 'Claim now',
            'date': olderIso,
            'folder': 'Promotions',
          },
          {
            'id': 'epic-new',
            'sender': 'security@epicgames.com',
            'subject': 'Your sign-in verification code',
            'snippet': 'Code 123456',
            'date': newestIso,
            'folder': 'Spam',
          },
          // Duplicate message ID (e.g. present in both All Mail & Inbox)
          {
            'id': 'epic-new',
            'sender': 'security@epicgames.com',
            'subject': 'Your sign-in verification code',
            'snippet': 'Code 123456',
            'date': newestIso,
            'folder': 'INBOX',
          },
          {
            'id': 'nv-mid',
            'sender': 'NVIDIA <news@nvidia.com>',
            'subject': 'GeForce driver update ready',
            'snippet': 'Release notes',
            'date': midIso,
            'folder': 'All Mail',
          },
        ],
      );

      final epicMatches = await service.searchEmails('Epic Games', maxResults: 20);
      expect(epicMatches.map((m) => m['id']).toList(), ['epic-new', 'epic-old']);
      expect(epicMatches.first['friendly_date'], isNotEmpty);

      final nvidiaMatches = await service.searchEmails('NVIDIA', maxResults: 20);
      expect(nvidiaMatches.map((m) => m['id']).toList(), ['nv-mid']);

      final none = await service.searchEmails('CompletelyNonexistentSenderXYZ');
      expect(none, isEmpty);
    });

    test('BriefingService lists ALL important unread emails (not capped at 2)', () async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final nowIso = DateTime.now().toIso8601String();
      final email = _FakeBriefingEmailService(secrets, [
        for (var i = 1; i <= 4; i++)
          {
            'id': 'imp-$i',
            'sender': 'Boss $i <boss$i@company.com>',
            'subject': 'Action required: Review item $i',
            'snippet': 'Please respond today',
            'date': nowIso,
          },
      ]);
      final cal = _FakeCalendarService(secrets);
      final briefing = await BriefingService(
        db,
        email,
        cal,
      ).buildTodayBriefing(userName: 'Alex');

      expect(briefing.unreadEmailsCount, 4);
      final emailItems = briefing.items.where((it) => it.category == 'email').toList();
      expect(emailItems.length, 4);

      await db.close();
    });
  });

  group('v2.2.3 — Friendly Dates, Singular Grammar, Fluid Orb & Intro', () {
    test('TimeFormatter.formatFriendlyDateTime formats Today/Yesterday/date cleanly', () {
      final ref = DateTime(2026, 12, 27, 14, 0);
      expect(
        TimeFormatter.formatFriendlyDateTime(
          DateTime(2026, 12, 27, 4, 26).toIso8601String(),
          now: ref,
          use24Hour: false,
        ),
        'Today, 4:26 AM',
      );
      expect(
        TimeFormatter.formatFriendlyDateTime(
          DateTime(2026, 12, 26, 20, 15).toIso8601String(),
          now: ref,
          use24Hour: false,
        ),
        'Yesterday, 8:15 PM',
      );
      expect(
        TimeFormatter.formatFriendlyDateTime(
          DateTime(2026, 12, 24, 9, 0).toIso8601String(),
          now: ref,
          use24Hour: false,
        ),
        'Dec 24, 9:00 AM',
      );
    });

    testWidgets('Home Briefing sheet says "1 open item" (singular)', (tester) async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final todayYmd = DateFormat('yyyy-MM-dd').format(DateTime.now());
      await db.createTodo(title: 'Pick up parcel', dueDate: todayYmd);

      final email = _FakeBriefingEmailService(secrets, const []);
      final cal = _FakeCalendarService(secrets);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final briefingSvc = BriefingService(db, email, cal);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );
      final updater = AppUpdaterService(
        versionOverride: '2.2.3',
        buildNumberOverride: 2221,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: voice),
            ChangeNotifierProvider.value(value: updater),
            Provider<BriefingService>.value(value: briefingSvc),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const HomeScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.text('Daily Briefing'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('1 open item'), findsOneWidget);
      expect(find.text('1 open items'), findsNothing);

      await db.close();
    });

    testWidgets('No Hero("iky_live_orb_hero") remains on VoiceOrbWidget or IkyLiveScreen', (tester) async {
      final db = LocalDbService(inMemoryOnly: true);
      final secrets = SecretStoreService(skipPlatformInit: true);
      final email = _FakeBriefingEmailService(secrets, const []);
      final cal = _FakeCalendarService(secrets);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(
              body: Column(
                children: [
                  VoiceOrbWidget(
                    heroTag: 'iky_live_orb_hero',
                    isListening: false,
                    isSpeaking: false,
                    showIdleOrb: true,
                    showLabel: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Hero), findsNothing);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const IkyLiveScreen(autoStartListening: false),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Hero), findsNothing);
      expect(find.byKey(const Key('iky_live_orb')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await db.close();
    });

    test('IkyIntroOverlay keeps the 72dp -> 58dp, 10dp gap, 56sp wordmark animation', () {
      expect(IkyIntroOverlay.startIconHeight, 72.0);
      expect(IkyIntroOverlay.finalIconHeight, 58.0);
      expect(IkyIntroOverlay.iconToTextGap, 10.0);
      expect(IkyIntroOverlay.wordmarkFontSize, 56.0);
    });
  });
}
