import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/models/todo_item.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/diagnostic_log_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common/src/exception.dart' show SqfliteDatabaseException;
import 'package:sqflite_sqlcipher/sqflite.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  final Map<String, String> backing = {};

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

class _BackingTableStore {
  final Map<String, List<Map<String, dynamic>>> tables = {};
  int version = 10;
  int autoInc = 1;
  bool nativeOpen = true;
}

class _SimSharedDatabase implements Database {
  final int databaseId;
  final _BackingTableStore store;
  final bool reportDartIsOpenEvenIfNativeClosed;
  final bool isSharedPool;
  bool _dartOpen = true;

  _SimSharedDatabase({
    required this.databaseId,
    required this.store,
    this.reportDartIsOpenEvenIfNativeClosed = true,
    this.isSharedPool = true,
  });

  bool get _effectivelyOpen =>
      isSharedPool ? (_dartOpen && store.nativeOpen) : _dartOpen;

  void _ensureOpen() {
    if (!_effectivelyOpen) {
      throw SqfliteDatabaseException(
        'database_closed $databaseId',
        null,
      );
    }
  }

  void forceCloseDartSide() {
    _dartOpen = false;
  }

  @override
  bool get isOpen =>
      reportDartIsOpenEvenIfNativeClosed ? _dartOpen : _effectivelyOpen;

  @override
  Future<void> close() async {
    _dartOpen = false;
    if (isSharedPool) {
      store.nativeOpen = false;
    }
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    _ensureOpen();
    final match = RegExp(
      r'CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([a-zA-Z0-9_]+)',
      caseSensitive: false,
    ).firstMatch(sql.trim());
    if (match != null) {
      store.tables.putIfAbsent(match.group(1)!, () => []);
    }
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    _ensureOpen();
    final low = sql.trim().toLowerCase();
    if (low.startsWith('select count(*)')) {
      final tbl = RegExp(r'from\s+([a-zA-Z0-9_]+)', caseSensitive: false)
          .firstMatch(sql)
          ?.group(1);
      final count = tbl == null ? 0 : (store.tables[tbl]?.length ?? 0);
      return [
        {'c': count}
      ];
    }
    if (low.contains('sqlite_master')) {
      return store.tables.keys.map((k) => {'name': k}).toList();
    }
    if (low.startsWith('pragma table_info(')) {
      final tbl = RegExp(r'pragma table_info\(([^)]+)\)', caseSensitive: false)
          .firstMatch(sql)
          ?.group(1)
          ?.trim();
      if (tbl == 'processed_emails') {
        return [
          {'name': 'message_id'},
          {'name': 'processed_at'},
        ];
      }
      if (tbl == 'memories') {
        return [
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
      if (tbl == 'conversations') {
        return [
          {'name': 'id'},
          {'name': 'rolling_summary'},
          {'name': 'last_user_message'},
          {'name': 'last_assistant_message'},
        ];
      }
      if (tbl == 'messages') {
        return [
          {'name': 'id'},
          {'name': 'action_json'},
        ];
      }
      if (tbl == 'tasks') {
        return [
          {'name': 'id'},
          {'name': 'is_completed'},
          {'name': 'completed_at'},
        ];
      }
      if (tbl == 'reminders') {
        return [
          {'name': 'id'},
          {'name': 'title'},
          {'name': 'due_date'},
          {'name': 'is_completed'},
          {'name': 'created_at'},
          {'name': 'linked_item_id'},
          {'name': 'linked_item_type'},
        ];
      }
    }
    return const [];
  }

  String _pkFor(String table) {
    if (table == 'meta_flags' || table == 'memories') return 'key';
    if (table == 'processed_emails') return 'message_id';
    if (table == 'pending_actions') return 'action_id';
    if (table == 'iky_calendar_events') return 'event_id';
    return 'id';
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    _ensureOpen();
    final rows = store.tables.putIfAbsent(table, () => []);
    final row = Map<String, dynamic>.from(values);
    if (table == 'task_audit_log' && !row.containsKey('id')) {
      row['id'] = store.autoInc++;
    }
    final pk = _pkFor(table);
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
    _ensureOpen();
    var rows = List<Map<String, dynamic>>.from(store.tables[table] ?? const []);
    if (where != null && whereArgs != null && whereArgs.isNotEmpty) {
      final eq = RegExp(r'^([a-zA-Z0-9_]+)\s*=\s*\?$').firstMatch(where.trim());
      if (eq != null) {
        final col = eq.group(1)!;
        rows = rows.where((r) => r[col] == whereArgs.first).toList();
      } else if (where.contains('legacy') || where.contains('id IN')) {
        rows = const [];
      }
    }
    if (limit != null && rows.length > limit) {
      rows = rows.sublist(0, limit);
    }
    return rows.map((r) => Map<String, Object?>.from(r)).toList();
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    _ensureOpen();
    final rows = store.tables[table] ?? const [];
    final eq = where != null
        ? RegExp(r'^([a-zA-Z0-9_]+)\s*=\s*\?$').firstMatch(where.trim())
        : null;
    int updated = 0;
    for (final r in rows) {
      if (eq == null ||
          (whereArgs != null && r[eq.group(1)!] == whereArgs.first)) {
        r.addAll(values);
        updated++;
      }
    }
    return updated;
  }

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    _ensureOpen();
    final rows = store.tables[table] ?? const [];
    final eq = where != null
        ? RegExp(r'^([a-zA-Z0-9_]+)\s*=\s*\?$').firstMatch(where.trim())
        : null;
    if (eq == null) {
      final count = rows.length;
      rows.clear();
      return count;
    }
    final before = rows.length;
    rows.removeWhere((r) => r[eq.group(1)!] == whereArgs?.first);
    return before - rows.length;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DiagnosticLogService.instance.clear();
  });

  group('v2.2.5 — database_closed 1 reproduction & recovery', () {
    test(
      'reopens safely when a closed shared handle throws database_closed 1 on "What are my tasks?"',
      () async {
        final backing = <String, _BackingTableStore>{};
        final secureMem = _FakeSecureStorage();
        final renamed = <String>[];
        final deleted = <String>[];
        int openCalls = 0;
        int nextDbId = 1;
        _SimSharedDatabase? lastMainHandle;

        LocalDbService makeDb(SecretStoreService secrets) {
          final svc = LocalDbService(secrets: secrets);
          svc.dbDirOverride = () async => '/virtual_iky_v225';
          svc.fileExistsOverride = (path) async => backing.containsKey(path);
          svc.copyFileOverride = (from, to) async {
            if (backing.containsKey(from)) {
              backing[to] = backing[from]!;
            }
          };
          svc.renameFileOverride = (from, to) async {
            renamed.add('$from -> $to');
            final val = backing.remove(from);
            if (val != null) backing[to] = val;
          };
          svc.deleteDatabaseOverride = (path) async {
            deleted.add(path);
            backing.remove(path);
          };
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
            openCalls++;
            final isNew = !backing.containsKey(path);
            final store = backing.putIfAbsent(path, () => _BackingTableStore());
            store.nativeOpen = true;
            final handle = _SimSharedDatabase(
              databaseId: nextDbId++,
              store: store,
              reportDartIsOpenEvenIfNativeClosed: true,
              isSharedPool: true,
            );
            lastMainHandle = handle;
            if (onConfigure != null) await onConfigure(handle);
            if (isNew && onCreate != null) {
              await onCreate(handle, version ?? 10);
            } else if (!isNew &&
                version != null &&
                store.version < version &&
                onUpgrade != null) {
              await onUpgrade(handle, store.version, version);
            }
            if (onOpen != null) await onOpen(handle);
            return handle;
          };
          return svc;
        }

        final mainSecrets = SecretStoreService(storageOverride: secureMem);
        await mainSecrets.initialize();
        final mainDb = makeDb(mainSecrets);
        await mainDb.initialize();
        await mainDb.createTodo(title: 'Buy milk');
        await mainDb.createReminder(
          title: 'Call dentist',
          dueDate: '2026-12-30 15:00',
        );

        // Simulate background isolate closing the shared native connection (id 1)
        // while mainDb's Dart wrapper still reports isOpen == true.
        final sharedHandle = lastMainHandle!;
        sharedHandle.store.nativeOpen = false;

        final agent = GeminiAgentService(
          secrets: mainSecrets,
          db: mainDb,
          email: EmailService(mainSecrets),
          calendar: CalendarService(mainSecrets, skipPlatformInit: true),
        );

        final opensBeforeAsk = openCalls;
        final events =
            await agent.streamMessage(userMessage: 'What are my tasks?').toList();
        final reply = events.last.finalResponse?.reply ?? '';

        expect(reply, contains('Buy milk'));
        expect(reply, contains('Call dentist'));
        expect(reply, isNot(contains("couldn't read your local saved items")));
        expect(reply, isNot(contains('database_closed')));
        expect(openCalls, opensBeforeAsk + 1);
        expect(deleted, isEmpty);
        expect(renamed, isEmpty);
      },
    );

    test(
      'reopens with a single synchronized open when Dart isOpen is false and concurrent reads arrive',
      () async {
        final backing = <String, _BackingTableStore>{};
        final secureMem = _FakeSecureStorage();
        int openCalls = 0;
        _SimSharedDatabase? currentHandle;

        final secrets = SecretStoreService(storageOverride: secureMem);
        await secrets.initialize();
        final db = LocalDbService(secrets: secrets);
        db.dbDirOverride = () async => '/virtual_iky_v225_singleflight';
        db.fileExistsOverride = (path) async => backing.containsKey(path);
        db.copyFileOverride = (from, to) async {
          if (backing.containsKey(from)) backing[to] = backing[from]!;
        };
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
          openCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 25));
          final isNew = !backing.containsKey(path);
          final store = backing.putIfAbsent(path, () => _BackingTableStore());
          store.nativeOpen = true;
          final handle = _SimSharedDatabase(
            databaseId: openCalls,
            store: store,
            reportDartIsOpenEvenIfNativeClosed: false,
            isSharedPool: false,
          );
          currentHandle = handle;
          if (onConfigure != null) await onConfigure(handle);
          if (isNew && onCreate != null) {
            await onCreate(handle, version ?? 10);
          }
          if (onOpen != null) await onOpen(handle);
          return handle;
        };

        await db.initialize();
        await db.createTodo(title: 'Submit tax form');
        final opensBeforeClose = openCalls;

        // Close Dart handle directly so isOpen == false.
        currentHandle!.forceCloseDartSide();

        final results = await Future.wait([
          db.listTodos(),
          db.listTasks(),
          db.listReminders(includeCompleted: false),
          db.listTrackedCalendarEvents(),
        ]);

        expect((results[0] as List).length, 1);
        expect(openCalls, opensBeforeClose + 1);
      },
    );

    test(
      'shows a friendly message without raw exception details when local read genuinely fails',
      () async {
        final secrets = SecretStoreService(skipPlatformInit: true);
        final db = _AlwaysFailingDbService(secrets: secrets);
        final agent = GeminiAgentService(
          secrets: secrets,
          db: db,
          email: EmailService(secrets),
          calendar: CalendarService(secrets, skipPlatformInit: true),
        );

        final events =
            await agent.streamMessage(userMessage: 'What are my tasks?').toList();
        final reply = events.last.finalResponse?.reply ?? '';

        expect(reply, isNot(contains('Details:')));
        expect(reply, isNot(contains('DatabaseException')));
        expect(reply, isNot(contains('database_closed')));
        expect(reply.toLowerCase(), contains('saved items'));
        expect(
          DiagnosticLogService.instance.entries.any(
            (e) => e.message.contains('database_closed'),
          ),
          isTrue,
        );
      },
    );

    test(
      'uses singleInstance: false so background isolates never share or close the UI connection',
      () async {
        expect(LocalDbService.useSingleInstance, isFalse);

        final capturedCalls = <MethodCall>[];
        const channel = MethodChannel('com.davidmartos96.sqflite_sqlcipher');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          capturedCalls.add(call);
          if (call.method == 'getDatabasesPath') return '/mock_dbs';
          if (call.method == 'openDatabase') {
            return {'id': 99};
          }
          if (call.method == 'query') {
            final sql = (call.arguments as Map?)?['sql']?.toString() ?? '';
            if (sql.toUpperCase().contains('USER_VERSION')) {
              return {
                'columns': ['user_version'],
                'rows': [
                  [10]
                ],
              };
            }
            if (sql.toUpperCase().startsWith('SELECT COUNT(*)')) {
              return {
                'columns': ['c'],
                'rows': [
                  [0]
                ],
              };
            }
            return {'columns': <String>[], 'rows': <List<Object?>>[]};
          }
          if (call.method == 'insert' ||
              call.method == 'update' ||
              call.method == 'delete') {
            return 1;
          }
          if (call.method == 'closeDatabase') return null;
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final fakeStorage = _FakeSecureStorage();
        fakeStorage.backing[SecretStoreService.kDbEncryptionKey] =
            'test-db-key-hex-1234567890abcdef';
        final secrets = SecretStoreService(storageOverride: fakeStorage);
        await secrets.initialize();
        final db = LocalDbService(secrets: secrets);
        db.fileExistsOverride = (_) async => true;
        db.copyFileOverride = (_, __) async {};
        await db.initialize();
        await db.close();

        final openCall = capturedCalls.firstWhere((c) => c.method == 'openDatabase');
        final args = Map<String, dynamic>.from(openCall.arguments as Map);
        expect(args['singleInstance'], isFalse);
      },
    );

    test(
      'non-destructive reopen retries transient failures without renaming or deleting the DB file',
      () async {
        final backing = <String, _BackingTableStore>{};
        final renamed = <String>[];
        final deleted = <String>[];
        int openAttempt = 0;
        bool failNextTwoOpens = false;
        _SimSharedDatabase? handle;

        final secrets = SecretStoreService(storageOverride: _FakeSecureStorage());
        await secrets.initialize();
        final db = LocalDbService(secrets: secrets);
        db.dbDirOverride = () async => '/virtual_iky_v225_nondestructive';
        db.fileExistsOverride = (path) async => backing.containsKey(path);
        db.copyFileOverride = (from, to) async {
          if (backing.containsKey(from)) backing[to] = backing[from]!;
        };
        db.renameFileOverride = (from, to) async {
          renamed.add('$from -> $to');
        };
        db.deleteDatabaseOverride = (path) async {
          deleted.add(path);
        };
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
          openAttempt++;
          if (failNextTwoOpens && openAttempt <= 3) {
            throw StateError('Transient SQLITE_BUSY during reopen');
          }
          final isNew = !backing.containsKey(path);
          final store = backing.putIfAbsent(path, () => _BackingTableStore());
          store.nativeOpen = true;
          handle = _SimSharedDatabase(
            databaseId: openAttempt,
            store: store,
            reportDartIsOpenEvenIfNativeClosed: true,
            isSharedPool: true,
          );
          if (onConfigure != null) await onConfigure(handle!);
          if (isNew && onCreate != null) {
            await onCreate(handle!, version ?? 10);
          }
          if (onOpen != null) await onOpen(handle!);
          return handle!;
        };

        await db.initialize();
        await db.createTodo(title: 'Keep my data');
        // Force native close and fail the first 2 reopen attempts transiently.
        handle!.store.nativeOpen = false;
        failNextTwoOpens = true;

        final todos = await db.listTodos();
        expect(todos.map((t) => t.title), contains('Keep my data'));
        expect(openAttempt, 4); // 1 initial + 2 transient failures + 1 success
        expect(renamed, isEmpty);
        expect(deleted, isEmpty);
      },
    );
  });
}

class _AlwaysFailingDbService extends LocalDbService {
  _AlwaysFailingDbService({super.secrets}) : super(inMemoryOnly: false);

  @override
  Future<List<TodoItem>> listTodos({
    String? bucket,
    bool? done,
    String? query,
  }) async {
    throw SqfliteDatabaseException('database_closed 1', null);
  }
}
