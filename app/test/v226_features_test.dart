import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/chat_history_screen.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/screens/tasks_screen.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/local_notification_service.dart';
import 'package:iky_bot/services/memory_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

class _MemSecureStorage extends FlutterSecureStorage {
  final Map<String, String> backing = {
    SecretStoreService.kDbEncryptionKey: 'v226-test-db-key-0123456789abcdef',
  };

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      backing[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      backing.remove(key);
    } else {
      backing[key] = value;
    }
  }

  @override
  Future<Map<String, String>> readAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      Map<String, String>.from(backing);
}

class _V10Store {
  int version = 10;
  final Set<String> todoColumns = {
    'id',
    'title',
    'notes',
    'due_date',
    'due_time',
    'done',
    'created_at',
    'completed_at',
    'reminder_enabled',
    'reminder_time',
    'add_to_calendar',
    'calendar_id',
    'calendar_event_id',
  };
  final Map<String, List<Map<String, dynamic>>> tables = {};
  int autoInc = 1;

  _V10Store clone() {
    final copy = _V10Store();
    copy.version = version;
    copy.autoInc = autoInc;
    copy.todoColumns
      ..clear()
      ..addAll(todoColumns);
    tables.forEach((k, v) {
      copy.tables[k] = v.map((r) => Map<String, dynamic>.from(r)).toList();
    });
    return copy;
  }
}

class _V10FakeDb implements Database {
  final _V10Store store;
  final bool failAlterTodoPriority;
  bool _open = true;

  _V10FakeDb(this.store, {this.failAlterTodoPriority = false});

  @override
  bool get isOpen => _open;

  @override
  Future<void> close() async {
    _open = false;
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    final low = sql.trim().toLowerCase();
    if (low.contains('alter table todos add column is_high_priority')) {
      if (failAlterTodoPriority) {
        throw StateError('Simulated v11 migration failure');
      }
      if (store.todoColumns.contains('is_high_priority')) {
        throw StateError('duplicate column name: is_high_priority');
      }
      store.todoColumns.add('is_high_priority');
      for (final row in store.tables['todos'] ?? const <Map<String, dynamic>>[]) {
        row.putIfAbsent('is_high_priority', () => 0);
      }
      return;
    }
    final create = RegExp(
      r'create\s+table\s+(?:if\s+not\s+exists\s+)?([a-z0-9_]+)',
      caseSensitive: false,
    ).firstMatch(sql.trim());
    if (create != null) {
      store.tables.putIfAbsent(create.group(1)!, () => []);
    }
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    final low = sql.trim().toLowerCase();
    if (low.startsWith('pragma table_info(todos)')) {
      return store.todoColumns.map((c) => <String, Object?>{'name': c}).toList();
    }
    if (low.startsWith('pragma table_info(reminders)')) {
      return const [
        {'name': 'id'},
        {'name': 'linked_item_id'},
        {'name': 'linked_item_type'},
      ];
    }
    if (low.startsWith('pragma table_info(tasks)')) {
      return const [
        {'name': 'id'},
        {'name': 'is_completed'},
        {'name': 'completed_at'},
      ];
    }
    if (low.startsWith('pragma table_info(processed_emails)')) {
      return const [
        {'name': 'message_id'},
        {'name': 'processed_at'},
      ];
    }
    if (low.startsWith('pragma table_info(memories)')) {
      return const [
        {'name': 'key'},
        {'name': 'id'},
        {'name': 'value'},
        {'name': 'text'},
        {'name': 'category'},
        {'name': 'created_at'},
        {'name': 'last_used_at'},
        {'name': 'updated_at'},
        {'name': 'source'},
        {'name': 'pinned'},
      ];
    }
    if (low.startsWith('pragma table_info(conversations)')) {
      return const [
        {'name': 'id'},
        {'name': 'rolling_summary'},
        {'name': 'last_user_message'},
        {'name': 'last_assistant_message'},
      ];
    }
    if (low.startsWith('pragma table_info(messages)')) {
      return const [
        {'name': 'id'},
        {'name': 'action_json'},
      ];
    }
    if (low.startsWith('select count(*)')) {
      final tbl = RegExp(r'from\s+([a-z0-9_]+)', caseSensitive: false)
          .firstMatch(sql)
          ?.group(1);
      return [
        {'c': tbl == null ? 0 : (store.tables[tbl]?.length ?? 0)}
      ];
    }
    return const [];
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    var rows = List<Map<String, dynamic>>.from(store.tables[table] ?? const []);
    if (where != null && whereArgs != null && whereArgs.isNotEmpty) {
      final eq = RegExp(r'^([a-z0-9_]+)\s*=\s*\?$', caseSensitive: false)
          .firstMatch(where.trim());
      if (eq != null) {
        rows = rows.where((r) => r[eq.group(1)!] == whereArgs.first).toList();
      }
    }
    if (limit != null && rows.length > limit) {
      rows = rows.sublist(0, limit);
    }
    return rows.map((r) => Map<String, Object?>.from(r)).toList();
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final rows = store.tables.putIfAbsent(table, () => []);
    final row = Map<String, dynamic>.from(values);
    if (table == 'task_audit_log' && !row.containsKey('id')) {
      row['id'] = store.autoInc++;
    }
    final pk = (table == 'meta_flags' || table == 'memories')
        ? 'key'
        : (table == 'processed_emails' ? 'message_id' : 'id');
    final pkVal = row[pk];
    if (pkVal != null) {
      final idx = rows.indexWhere((r) => r[pk] == pkVal);
      if (idx != -1) {
        if (conflictAlgorithm == ConflictAlgorithm.ignore) return 0;
        rows[idx] = row;
        return 1;
      }
    }
    rows.add(row);
    return 1;
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final rows = store.tables[table] ?? const [];
    final eq = where != null
        ? RegExp(r'^([a-z0-9_]+)\s*=\s*\?$', caseSensitive: false)
            .firstMatch(where.trim())
        : null;
    int count = 0;
    for (final r in rows) {
      if (eq == null ||
          (whereArgs != null && r[eq.group(1)!] == whereArgs.first)) {
        r.addAll(values);
        count++;
      }
    }
    return count;
  }

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    final rows = store.tables[table] ?? const [];
    final eq = where != null
        ? RegExp(r'^([a-z0-9_]+)\s*=\s*\?$', caseSensitive: false)
            .firstMatch(where.trim())
        : null;
    if (eq == null) {
      final c = rows.length;
      rows.clear();
      return c;
    }
    final before = rows.length;
    rows.removeWhere((r) => r[eq.group(1)!] == whereArgs?.first);
    return before - rows.length;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapHome({
  required LocalDbService db,
  required TaskProvider tasks,
  required SettingsProvider settings,
  required ChatProvider chat,
  required VoiceService voice,
  required BriefingService briefing,
  double textScale = 1.0,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: tasks),
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: chat),
      ChangeNotifierProvider.value(value: voice),
      Provider.value(value: briefing),
      Provider.value(value: db),
    ],
    child: MaterialApp(
      theme: AppTheme.darkTheme,
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 740),
          textScaler: TextScaler.linear(textScale),
        ),
        child: const HomeScreen(),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Iky 2.2.6 — Item 1: Home briefing subtitle wraps to 2 lines', () {
    testWidgets('subtitle allows 2 lines without single-line truncation',
        (tester) async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final briefing = BriefingService(db, email, cal);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      await settings.completeOnboarding(name: 'Alex');
      final tasks = TaskProvider(
        db: db,
        briefingService: briefing,
        emailService: email,
        calendarService: cal,
        skipAutoLoad: true,
      );
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        briefing: briefing,
      );
      final chat = ChatProvider(
        db: db,
        agent: agent,
        voiceService: voice,
        taskProvider: tasks,
        memoryService: MemoryService(db: db, secrets: secrets),
        skipPlatformInit: true,
      );

      tester.view.physicalSize = const Size(1080, 2220);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapHome(
          db: db,
          tasks: tasks,
          settings: settings,
          chat: chat,
          voice: voice,
          briefing: briefing,
          textScale: 1.35,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final subtitle = tester.widget<Text>(
        find.text('Mail, schedule & priorities'),
      );
      expect(subtitle.maxLines, 2);
      expect(tester.takeException(), isNull);
    });
  });

  group('Iky 2.2.6 — Item 2: Evening wrap-up card after 8 PM', () {
    testWidgets(
      'hidden at 19:59, shown at 20:00 with timestamped completions only (no guessed reminders)',
      (tester) async {
        final secrets = SecretStoreService(skipPlatformInit: true);
        final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
        var fakeNow = DateTime(2027, 1, 1, 19, 59);
        db.nowOverride = () => fakeNow;

        final email = EmailService(secrets);
        final cal = CalendarService(secrets, skipPlatformInit: true);
        final voice = VoiceService(secrets, skipPlatformInit: true);
        final briefing = BriefingService(db, email, cal);
        final settings = SettingsProvider(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          skipPlatformInit: true,
        );
        await settings.completeOnboarding(name: 'Alex');

        final doneTodo = await db.createTodo(
          title: 'Send invoice',
          dueDate: '2027-01-01',
        );
        await db.updateTodo(doneTodo!.id, done: true);
        await db.createTodo(
          title: 'Review contract',
          dueDate: '2027-01-01',
        );
        await db.createTodo(
          title: 'Overdue errand',
          dueDate: '2026-12-30',
        );
        final completedRem = await db.createReminder(
          title: 'Legacy done reminder',
          dueDate: '2027-01-01 09:00',
        );
        final completedRemMap = completedRem['reminder'] as Map;
        await db.updateReminder(
          completedRemMap['id'].toString(),
          isCompleted: true,
        );
        await db.createReminder(
          title: 'Evening meds',
          dueDate: '2027-01-01 21:00',
        );

        final tasks = TaskProvider(
          db: db,
          briefingService: briefing,
          emailService: email,
          calendarService: cal,
          skipAutoLoad: true,
        );
        tasks.nowOverride = fakeNow;
        await tasks.loadTasks();

        final agent = GeminiAgentService(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          briefing: briefing,
        );
        final chat = ChatProvider(
          db: db,
          agent: agent,
          voiceService: voice,
          taskProvider: tasks,
          memoryService: MemoryService(db: db, secrets: secrets),
          skipPlatformInit: true,
        );

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 19:59 -> hidden
        await tester.pumpWidget(
          _wrapHome(
            db: db,
            tasks: tasks,
            settings: settings,
            chat: chat,
            voice: voice,
            briefing: briefing,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const ValueKey<String>('evening_wrap_up_card')),
          findsNothing,
        );

        // 20:00 -> visible with exact counts (done=1, NOT counting un-timestamped reminder)
        fakeNow = DateTime(2027, 1, 1, 20, 0);
        tasks.nowOverride = fakeNow;
        await tasks.loadTasks();
        await tester.pumpWidget(
          _wrapHome(
            db: db,
            tasks: tasks,
            settings: settings,
            chat: chat,
            voice: voice,
            briefing: briefing,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const ValueKey<String>('evening_wrap_up_card')),
          findsOneWidget,
        );
        expect(find.text('Done today: 1 (to-dos & tasks)'), findsOneWidget);
        expect(find.text('• Send invoice'), findsOneWidget);
        expect(find.text('• Legacy done reminder'), findsNothing);
        expect(find.text('Still pending: 3'), findsOneWidget);
        expect(find.text('• Review contract'), findsOneWidget);
        expect(find.text('• Overdue errand'), findsOneWidget);
        expect(find.text('• Evening meds'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Iky 2.2.6 — Item 3: Move all overdue to tomorrow with one Undo', () {
    testWidgets(
      'preserves times, keeps date-only date-only, skips recurring, syncs linked to-do, cancels before schedule, and undoes all in one tap',
      (tester) async {
        final secrets = SecretStoreService(skipPlatformInit: true);
        final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
        final fixedNow = DateTime(2027, 1, 1, 11, 30);
        db.nowOverride = () => fixedNow;

        final notifs = LocalNotificationService(skipPlatformInit: true);
        final email = EmailService(secrets);
        final cal = CalendarService(secrets, skipPlatformInit: true);
        final voice = VoiceService(secrets, skipPlatformInit: true);
        final briefing = BriefingService(db, email, cal);
        final settings = SettingsProvider(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          skipPlatformInit: true,
        );
        await settings.completeOnboarding(name: 'Alex');

        final timedTodo = await db.createTodo(
          title: 'Dentist call',
          dueDate: '2026-12-29',
          dueTime: '14:30',
          reminderEnabled: true,
          reminderTime: '14:30',
        );
        final dateOnlyTodo = await db.createTodo(
          title: 'Clean desk',
          dueDate: '2026-12-28',
        );
        final linkedRem = await db.createReminder(
          title: 'Dentist call',
          dueDate: '2026-12-29 14:30',
          linkedItemId: timedTodo!.id,
          linkedItemType: 'todo',
        );
        final timedRem = await db.createReminder(
          title: 'Pay rent',
          dueDate: '2026-12-30 18:15',
        );
        final dateOnlyRem = await db.createReminder(
          title: 'Renew library book',
          dueDate: '2026-12-27',
        );
        final recurringRem = await db.createReminder(
          title: 'Daily vitamins',
          dueDate: '2026-12-25 08:00 daily',
        );

        final tasks = TaskProvider(
          db: db,
          localNotifications: notifs,
          briefingService: briefing,
          emailService: email,
          calendarService: cal,
          skipAutoLoad: true,
        );
        tasks.nowOverride = fixedNow;
        await tasks.loadTasks();

        expect(tasks.overdueOneTimeCount, 4);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: tasks),
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: voice),
              Provider.value(value: db),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              home: const TasksScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        await tester.tap(
          find.byKey(const ValueKey<String>('move_all_overdue_todos_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Move overdue items to tomorrow?'), findsOneWidget);
        expect(find.textContaining('Moves 4 one-time overdue items'), findsOneWidget);

        await tester.tap(find.text('Move to tomorrow'));
        await tester.pumpAndSettle();

        // Check every moved item preserved its exact time / date-only format
        final movedTimed = await db.getTodo(timedTodo.id);
        final movedDateOnly = await db.getTodo(dateOnlyTodo!.id);
        expect(movedTimed!.dueDate, '2027-01-02');
        expect(movedTimed.dueTime, '14:30');
        expect(movedTimed.reminderTime, '14:30');
        expect(movedDateOnly!.dueDate, '2027-01-02');
        expect(movedDateOnly.dueTime, isNull);

        final remsAfterMove = await db.listReminders(includeCompleted: true);
        Map<String, dynamic> remById(String id) =>
            remsAfterMove.firstWhere((r) => r['id'] == id);
        expect(
          remById((linkedRem['reminder'] as Map)['id'].toString())['due_date'],
          '2027-01-02 14:30',
        );
        expect(
          remById((timedRem['reminder'] as Map)['id'].toString())['due_date'],
          '2027-01-02 18:15',
        );
        expect(
          remById((dateOnlyRem['reminder'] as Map)['id'].toString())['due_date'],
          '2027-01-02',
        );
        expect(
          remById((recurringRem['reminder'] as Map)['id'].toString())['due_date'],
          '2026-12-25 08:00 daily',
        );
        // 3 pre-update cancels + 3 internal cancel-before-schedule inside scheduleChatReminder
        expect(notifs.debugChatCancelCount, 6);
        expect(notifs.debugChatScheduleCount, 3);

        // One Undo restores every item verbatim and never rings past reminders
        final schedulesBeforeUndo = notifs.debugChatScheduleCount;
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();

        final restoredTimed = await db.getTodo(timedTodo.id);
        final restoredDateOnly = await db.getTodo(dateOnlyTodo.id);
        expect(restoredTimed!.dueDate, '2026-12-29');
        expect(restoredTimed.dueTime, '14:30');
        expect(restoredDateOnly!.dueDate, '2026-12-28');
        expect(restoredDateOnly.dueTime, isNull);

        final remsAfterUndo = await db.listReminders(includeCompleted: true);
        Map<String, dynamic> remAfterUndo(String id) =>
            remsAfterUndo.firstWhere((r) => r['id'] == id);
        expect(
          remAfterUndo((linkedRem['reminder'] as Map)['id'].toString())['due_date'],
          '2026-12-29 14:30',
        );
        expect(
          remAfterUndo((timedRem['reminder'] as Map)['id'].toString())['due_date'],
          '2026-12-30 18:15',
        );
        expect(
          remAfterUndo((dateOnlyRem['reminder'] as Map)['id'].toString())['due_date'],
          '2026-12-27',
        );
        expect(notifs.debugChatScheduleCount, schedulesBeforeUndo);
      },
    );
  });

  group('Iky 2.2.6 — Item 4: High-priority to-dos & safe concurrent v10->v11 migration', () {
    testWidgets('shows high-priority to-dos first with High badge and toggle',
        (tester) async {
      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
      final fixedNow = DateTime(2027, 1, 1, 11, 30);
      db.nowOverride = () => fixedNow;

      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final briefing = BriefingService(db, email, cal);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );
      await settings.completeOnboarding(name: 'Alex');

      final normal = await db.createTodo(
        title: 'Normal errand',
        dueDate: '2027-01-01',
      );
      await db.createTodo(
        title: 'Urgent launch check',
        dueDate: '2027-01-01',
        isHighPriority: true,
      );

      final tasks = TaskProvider(
        db: db,
        briefingService: briefing,
        emailService: email,
        calendarService: cal,
        skipAutoLoad: true,
      );
      tasks.nowOverride = fixedNow;
      await tasks.loadTasks();

      expect(tasks.todayTodos.first.title, 'Urgent launch check');
      expect(tasks.todayTodos.last.title, 'Normal errand');

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: tasks),
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: voice),
            Provider.value(value: db),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const TasksScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('High'), findsOneWidget);

      // Flagging "Normal errand" updates it immediately
      await tester.tap(
        find.byKey(ValueKey<String>('todo_priority_btn_${normal!.id}')),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect((await db.getTodo(normal.id))!.isHighPriority, isTrue);
      expect(find.text('High'), findsNWidgets(2));
    });

    test(
      'two separate LocalDbService instances opening a v10 DB concurrently serialize cleanly and preserve all rows',
      () async {
        final tmpBackup = await Directory.systemTemp.createTemp('iky_v11_conc_');
        addTearDown(() async {
          if (await tmpBackup.exists()) await tmpBackup.delete(recursive: true);
        });

        final files = <String, _V10Store>{};
        const dbDir = '/virtual_v10_concurrent';
        final dbPath = p.join(dbDir, 'iky_bot_encrypted.db');
        final seedStore = _V10Store();
        seedStore.tables['todos'] = [
          {
            'id': 'todo_existing_1',
            'title': 'Existing v10 to-do',
            'done': 0,
            'created_at': '2026-12-20T10:00:00.000',
          }
        ];
        seedStore.tables['reminders'] = [
          {
            'id': 'rem_existing_1',
            'title': 'Existing v10 reminder',
            'due_date': '2027-01-05 09:00',
            'is_completed': 0,
            'created_at': '2026-12-20T10:00:00.000',
          }
        ];
        seedStore.tables['meta_flags'] = [
          {'key': 'schema_verified_v', 'value': '10'},
          {'key': 'empty_convs_pruned_v209', 'value': '1'},
        ];
        files[dbPath] = seedStore;

        int activeOpens = 0;
        int maxConcurrentOpens = 0;
        int upgrades = 0;
        final deleted = <String>[];

        LocalDbService buildSvc() {
          final secrets = SecretStoreService(storageOverride: _MemSecureStorage());
          final svc = LocalDbService(secrets: secrets);
          svc.dbDirOverride = () async => dbDir;
          svc.backupDirOverride = () async => tmpBackup;
          svc.fileExistsOverride = (path) async => files.containsKey(path);
          svc.copyFileOverride = (from, to) async {
            final src = files[from];
            if (src != null) files[to] = src.clone();
          };
          svc.renameFileOverride = (from, to) async {
            final src = files.remove(from);
            if (src != null) files[to] = src;
          };
          svc.deleteDatabaseOverride = (path) async => deleted.add(path);
          svc.openDatabaseOverride = (
            path, {
            password,
            version,
            readOnly = false,
            onConfigure,
            onCreate,
            onUpgrade,
            onOpen,
          }) async {
            activeOpens++;
            if (activeOpens > maxConcurrentOpens) {
              maxConcurrentOpens = activeOpens;
            }
            try {
              await Future<void>.delayed(const Duration(milliseconds: 30));
              final store = files[path]!;
              final fakeDb = _V10FakeDb(store);
              if (onConfigure != null) await onConfigure(fakeDb);
              if (version != null && store.version < version && onUpgrade != null) {
                upgrades++;
                await onUpgrade(fakeDb, store.version, version);
                store.version = version;
              }
              if (onOpen != null) await onOpen(fakeDb);
              return fakeDb;
            } finally {
              activeOpens--;
            }
          };
          return svc;
        }

        final dbA = buildSvc();
        final dbB = buildSvc();
        await Future.wait([dbA.initialize(), dbB.initialize()]);

        expect(maxConcurrentOpens, 1);
        expect(upgrades, 1);
        expect(deleted, isEmpty);
        expect(files[dbPath]!.version, 11);
        expect(files[dbPath]!.todoColumns, contains('is_high_priority'));

        final todosA = await dbA.listTodos();
        final remsB = await dbB.listReminders(includeCompleted: true);
        expect(todosA.map((t) => t.title), contains('Existing v10 to-do'));
        expect(todosA.first.isHighPriority, isFalse);
        expect(remsB.map((r) => r['title']), contains('Existing v10 reminder'));
      },
    );

    test(
      'failed v11 migration restores v10 backup and never deletes or recreates data',
      () async {
        final tmpBackup = await Directory.systemTemp.createTemp('iky_v11_fail_');
        addTearDown(() async {
          if (await tmpBackup.exists()) await tmpBackup.delete(recursive: true);
        });

        final files = <String, _V10Store>{};
        const dbDir = '/virtual_v10_failed_mig';
        final dbPath = p.join(dbDir, 'iky_bot_encrypted.db');
        final seedStore = _V10Store();
        seedStore.tables['todos'] = [
          {
            'id': 'todo_keep_1',
            'title': 'Do not lose me',
            'done': 0,
            'created_at': '2026-12-20T10:00:00.000',
          }
        ];
        seedStore.tables['meta_flags'] = [
          {'key': 'schema_verified_v', 'value': '10'},
          {'key': 'empty_convs_pruned_v209', 'value': '1'},
        ];
        files[dbPath] = seedStore;
        final deleted = <String>[];
        final renamed = <String>[];

        final secrets = SecretStoreService(storageOverride: _MemSecureStorage());
        final db = LocalDbService(secrets: secrets);
        db.dbDirOverride = () async => dbDir;
        db.backupDirOverride = () async => tmpBackup;
        db.fileExistsOverride = (path) async => files.containsKey(path);
        db.copyFileOverride = (from, to) async {
          final src = files[from];
          if (src != null) files[to] = src.clone();
        };
        db.renameFileOverride = (from, to) async {
          renamed.add(to);
          final src = files.remove(from);
          if (src != null) files[to] = src;
        };
        db.deleteDatabaseOverride = (path) async => deleted.add(path);
        db.openDatabaseOverride = (
          path, {
          password,
          version,
          readOnly = false,
          onConfigure,
          onCreate,
          onUpgrade,
          onOpen,
        }) async {
          final store = files[path]!;
          final fakeDb = _V10FakeDb(
            store,
            failAlterTodoPriority: (version ?? 11) >= 11,
          );
          if (onConfigure != null) await onConfigure(fakeDb);
          if (version != null && store.version < version && onUpgrade != null) {
            await onUpgrade(fakeDb, store.version, version);
            store.version = version;
          }
          if (onOpen != null && (version ?? 11) >= 11) {
            await onOpen(fakeDb);
          }
          return fakeDb;
        };

        await db.initialize();
        expect(db.openedOnOldSchema, isTrue);
        expect(deleted, isEmpty);
        expect(renamed.any((p) => p.contains('.failed.')), isTrue);
        expect(renamed.any((p) => p.contains('.corrupt.')), isFalse);
        expect(files[dbPath]!.version, 10);
        expect(
          files[dbPath]!.tables['todos']!.map((r) => r['title']),
          contains('Do not lose me'),
        );
      },
    );
  });

  group('Iky 2.2.6 — Item 5: On-device Chat History search (literal % and _)', () {
    test('escapeLikePattern escapes backslash, %, and _ literally', () {
      expect(LocalDbService.escapeLikePattern('100%'), r'100\%');
      expect(LocalDbService.escapeLikePattern('foo_bar'), r'foo\_bar');
      expect(LocalDbService.escapeLikePattern(r'a\b%c_d'), r'a\\b\%c\_d');
    });

    testWidgets(
      'searches older messages, treats % and _ as literal text, and tapping opens the conversation',
      (tester) async {
        final secrets = SecretStoreService(skipPlatformInit: true);
        final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
        final email = EmailService(secrets);
        final cal = CalendarService(secrets, skipPlatformInit: true);
        final voice = VoiceService(secrets, skipPlatformInit: true);
        final briefing = BriefingService(db, email, cal);
        final tasks = TaskProvider(
          db: db,
          briefingService: briefing,
          emailService: email,
          calendarService: cal,
          skipAutoLoad: true,
        );
        final agent = GeminiAgentService(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          briefing: briefing,
        );
        final chat = ChatProvider(
          db: db,
          agent: agent,
          voiceService: voice,
          taskProvider: tasks,
          memoryService: MemoryService(db: db, secrets: secrets),
          skipPlatformInit: true,
        );

        final cPercent = await db.createConversation(title: 'Charge notes');
        await db.addMessage(
          conversationId: cPercent.id,
          message: ChatMessage(
            id: 'm0',
            text: 'Morning recap',
            isUser: true,
            timestamp: DateTime(2027, 1, 1, 8, 59),
          ),
        );
        await db.addMessage(
          conversationId: cPercent.id,
          message: ChatMessage(
            id: 'm1',
            text: 'Battery hit 100% today',
            isUser: true,
            timestamp: DateTime(2027, 1, 1, 9, 0),
          ),
        );
        await db.addMessage(
          conversationId: cPercent.id,
          message: ChatMessage(
            id: 'm2',
            text: 'Unrelated closing message',
            isUser: false,
            timestamp: DateTime(2027, 1, 1, 9, 1),
          ),
        );

        final cNoPercent = await db.createConversation(title: 'Other notes');
        await db.addMessage(
          conversationId: cNoPercent.id,
          message: ChatMessage(
            id: 'm3',
            text: 'Battery hit 1000 today',
            isUser: true,
            timestamp: DateTime(2027, 1, 1, 9, 2),
          ),
        );

        final cUnderscore = await db.createConversation(title: 'Config chat');
        await db.addMessage(
          conversationId: cUnderscore.id,
          message: ChatMessage(
            id: 'm3b',
            text: 'Config setup',
            isUser: true,
            timestamp: DateTime(2027, 1, 1, 9, 2, 30),
          ),
        );
        await db.addMessage(
          conversationId: cUnderscore.id,
          message: ChatMessage(
            id: 'm4',
            text: 'Check foo_bar flag',
            isUser: true,
            timestamp: DateTime(2027, 1, 1, 9, 3),
          ),
        );
        await db.addMessage(
          conversationId: cUnderscore.id,
          message: ChatMessage(
            id: 'm5',
            text: 'All set',
            isUser: false,
            timestamp: DateTime(2027, 1, 1, 9, 4),
          ),
        );

        final cNoUnderscore = await db.createConversation(title: 'Decoy chat');
        await db.addMessage(
          conversationId: cNoUnderscore.id,
          message: ChatMessage(
            id: 'm6',
            text: 'Check fooxbar flag',
            isUser: true,
            timestamp: DateTime(2027, 1, 1, 9, 5),
          ),
        );

        await chat.refreshConversations();

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: chat),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () {
                      Navigator.of(ctx).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const ChatHistoryScreen(),
                        ),
                      );
                    },
                    child: const Text('Open history'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open history'));
        await tester.pumpAndSettle();

        // Literal % match inside older middle message (neither title nor lastMessage)
        await tester.enterText(find.byType(TextField), '100%');
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(find.text('Morning recap'), findsOneWidget);
        expect(find.textContaining('Battery hit 100% today'), findsOneWidget);
        expect(find.text('Battery hit 1000 today'), findsNothing);

        // Literal _ match inside older middle message (neither title nor lastMessage)
        await tester.enterText(find.byType(TextField), 'foo_bar');
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(find.text('Config setup'), findsOneWidget);
        expect(find.textContaining('Check foo_bar flag'), findsOneWidget);
        expect(find.text('Check fooxbar flag'), findsNothing);

        // Tapping opens that conversation and pops ChatHistoryScreen
        await tester.tap(find.text('Config setup'));
        await tester.pumpAndSettle();
        expect(chat.conversationId, cUnderscore.id);
        expect(find.text('Open history'), findsOneWidget);
      },
    );
  });
}
