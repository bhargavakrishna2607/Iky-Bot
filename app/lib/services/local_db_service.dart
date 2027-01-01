import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_message.dart';
import '../models/conversation_summary.dart';
import '../models/memory_item.dart';
import '../models/scheduled_task.dart';
import '../models/todo_item.dart';

import '../utils/startup_trace.dart';
import '../utils/time_formatter.dart';
import 'diagnostic_log_service.dart';
import 'secret_store_service.dart';

class DataCountsSnapshot {
  final int todos;
  final int routines;
  final int reminders;
  final int memories;
  final int conversations;
  final int messages;

  const DataCountsSnapshot({
    this.todos = 0,
    this.routines = 0,
    this.reminders = 0,
    this.memories = 0,
    this.conversations = 0,
    this.messages = 0,
  });

  int get totalItems =>
      todos + routines + reminders + memories + conversations + messages;

  String toSummaryLine() =>
      'To-dos: $todos · Routines: $routines · Reminders: $reminders · Memories: $memories · Chats: $conversations ($messages msgs)';

  Map<String, int> toMap() => {
        'todos': todos,
        'routines': routines,
        'reminders': reminders,
        'memories': memories,
        'conversations': conversations,
        'messages': messages,
      };
}

class UpgradeCheckResult {
  final bool preserved;
  final bool restoredOldSchema;
  final String summaryLine;
  final String details;
  final DataCountsSnapshot? before;
  final DataCountsSnapshot after;

  const UpgradeCheckResult({
    required this.preserved,
    this.restoredOldSchema = false,
    required this.summaryLine,
    required this.details,
    this.before,
    required this.after,
  });
}

class LocalDbService {
  static const String _legacyDbName = 'iky_bot_standalone.db';
  static const String _dbName = 'iky_bot_encrypted.db';
  static const int _dbVersion = 11;
  /// Serializes open/migration operations across multiple LocalDbService
  /// instances targeting the same file path in the same Dart isolate/process.
  static final Map<String, Future<void>> _inProcessPathLocks = {};
  /// Use per-instance native SQLite connections so background isolates
  /// (WorkManager, alarms, notification actions) never share or close the UI
  /// isolate's database handle via sqflite_sqlcipher's static path cache.
  static const bool useSingleInstance = false;
  static const String _flagLegacyPurged = 'legacy_defaults_purged_v2';
  static const String _flagLegacyReminderRepairV10 =
      'legacy_reminder_repair_v10';
  static const String _flagSchemaVerified = 'schema_verified_v';
  static const String _flagProfileSnapshot = 'profile_snapshot_v1';

  static const List<String> legacyDefaultTaskIds = [
    'task_briefing_daily',
    'task_vip_email',
    'task_hydration',
  ];
  static const List<String> legacyDefaultTaskTitles = [
    'Daily Morning Briefing',
    'VIP Email Monitor',
    'Drink Water & Desk Stretch',
  ];
  static const List<String> legacyDefaultReminderIds = [
    'rem_default_1',
    'rem_default_2',
  ];
  static const List<String> legacyDefaultReminderTitles = [
    'Submit weekly engineering progress update',
    'Review upcoming calendar deadlines',
  ];

  final bool inMemoryOnly;
  final SecretStoreService? _secrets;
  final _uuid = const Uuid();
  Database? _db;
  Future<Database>? _openingDb;
  bool _hasOpenedSuccessfully = false;
  int _closeEpoch = 0;

  @visibleForTesting
  Future<String> Function()? dbDirOverride;
  @visibleForTesting
  Future<Database> Function(
    String path, {
    String? password,
    int? version,
    bool readOnly,
    OnDatabaseConfigureFn? onConfigure,
    OnDatabaseCreateFn? onCreate,
    OnDatabaseVersionChangeFn? onUpgrade,
    OnDatabaseOpenFn? onOpen,
  })? openDatabaseOverride;
  @visibleForTesting
  Future<void> Function(String path)? deleteDatabaseOverride;
  @visibleForTesting
  Future<bool> Function(String path)? fileExistsOverride;
  @visibleForTesting
  Future<void> Function(String fromPath, String toPath)? copyFileOverride;
  @visibleForTesting
  Future<void> Function(String fromPath, String toPath)? renameFileOverride;
  @visibleForTesting
  Future<Directory> Function()? backupDirOverride;
  @visibleForTesting
  Future<File?> Function()? profileBackupFileOverride;
  @visibleForTesting
  int? dbVersionOverride;
  @visibleForTesting
  DateTime Function()? nowOverride;
  DateTime _now() => nowOverride?.call() ?? DateTime.now();
  @visibleForTesting
  Map<String, dynamic>? memProfileSnapshotOverride;

  DataCountsSnapshot? _lastDataCounts;
  UpgradeCheckResult? _lastUpgradeCheck;
  bool _openedOnOldSchema = false;

  DataCountsSnapshot? get lastDataCounts => _lastDataCounts;
  UpgradeCheckResult? get lastUpgradeCheck => _lastUpgradeCheck;
  bool get openedOnOldSchema => _openedOnOldSchema;

  // In-memory store fallback used for unit/widget tests without platform sqflite
  final List<ScheduledTask> _memTasks = [];
  final List<TodoItem> _memTodos = [];
  final List<Map<String, dynamic>> _memReminders = [];
  final List<Map<String, dynamic>> _memConversations = [];
  final List<Map<String, dynamic>> _memMessages = [];
  final Map<String, Map<String, dynamic>> _memMemories = {};
  final Set<String> _memProcessedEmails = {};
  final Map<String, ActionConfirmation> _memPendingActions = {};
  final List<Map<String, dynamic>> _memAuditLogs = [];
  final Map<String, Map<String, dynamic>> _memTrackedCalendarEvents = {};
  final Set<String> _memTombstones = {};
  final Set<String> _memFiredOccurrences = {};
  bool _memLegacyPurged = false;
  bool _memLegacyReminderRepairDone = false;
  final List<Map<String, String>> _pendingLegacyAlarmPurge = [];

  LocalDbService({this.inMemoryOnly = false, SecretStoreService? secrets})
      : _secrets = secrets;

  /// Returns and clears any legacy seeded task `{id, title}` removed by the v2
  /// migration so alarms, notifications, and cached voice files can be cleaned up.
  List<Map<String, String>> consumePendingLegacyAlarmPurge() {
    if (_pendingLegacyAlarmPurge.isEmpty) return const [];
    final copy = List<Map<String, String>>.from(_pendingLegacyAlarmPurge);
    _pendingLegacyAlarmPurge.clear();
    return copy;
  }

  Future<String> _resolveDbKey({required bool dbFileExists}) async {
    final store = _secrets ?? SecretStoreService();
    return store.getOrCreateDatabaseKey(dbFileExists: dbFileExists);
  }

  Future<bool> _pathExists(String path) {
    if (fileExistsOverride != null) return fileExistsOverride!(path);
    return File(path).exists();
  }

  Future<Database> _openDbImpl(
    String path, {
    String? password,
    int? version,
    bool readOnly = false,
    OnDatabaseConfigureFn? onConfigure,
    OnDatabaseCreateFn? onCreate,
    OnDatabaseVersionChangeFn? onUpgrade,
    OnDatabaseOpenFn? onOpen,
  }) {
    if (openDatabaseOverride != null) {
      return openDatabaseOverride!(
        path,
        password: password,
        version: version,
        readOnly: readOnly,
        onConfigure: onConfigure,
        onCreate: onCreate,
        onUpgrade: onUpgrade,
        onOpen: onOpen,
      );
    }
    return openDatabase(
      path,
      password: password,
      version: version,
      readOnly: readOnly,
      singleInstance: useSingleInstance,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      onOpen: onOpen,
    );
  }

  /// Returns true when [error] indicates a closed SQLite/SQLCipher handle
  /// (either Dart-side `isOpen == false` or native `database_closed <id>`).
  static bool isDatabaseClosedException(Object error) {
    if (error is DatabaseException && error.isDatabaseClosedError()) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('database_closed') ||
        msg.contains('database is closed') ||
        msg.contains('closed database');
  }

  void _invalidateClosedDb(Database staleDb) {
    if (identical(_db, staleDb)) {
      _db = null;
    }
  }

  Future<void> close() async {
    _closeEpoch++;
    final inFlight = _openingDb;
    final existing = _db;
    _db = null;
    _openingDb = null;
    if (inFlight != null) {
      try {
        final db = await inFlight;
        await db.close();
      } catch (_) {}
    }
    if (existing != null) {
      try {
        await existing.close();
      } catch (_) {}
    }
  }

  Future<Database> _database() async {
    final existing = _db;
    if (existing != null) {
      if (existing.isOpen) return existing;
      _db = null;
    }
    final inFlight = _openingDb;
    if (inFlight != null) return inFlight;

    final epoch = _closeEpoch;
    final isReopen = _hasOpenedSuccessfully;
    final future = _openDatabaseSynchronized(isReopen: isReopen);
    _openingDb = future;
    try {
      final db = await future;
      if (_closeEpoch == epoch && db.isOpen) {
        _db = db;
        _hasOpenedSuccessfully = true;
      }
      return db;
    } finally {
      if (identical(_openingDb, future)) {
        _openingDb = null;
      }
    }
  }

  /// Runs [action] against the live database handle. If a native-side close
  /// raises `database_closed` (even when Dart's `isOpen` is still `true`),
  /// invalidates only that stale handle, reopens safely once (single-flight,
  /// never deleting or recreating the DB), and retries [action] once.
  Future<T> _runWithDb<T>(Future<T> Function(Database db) action) async {
    final db = await _database();
    try {
      return await action(db);
    } catch (e) {
      if (!isDatabaseClosedException(e)) rethrow;
      DiagnosticLogService.instance.log(
        'TASK_DB',
        'Closed database handle detected; reopening safely and retrying once.',
      );
      _invalidateClosedDb(db);
      final reopened = await _database();
      return await action(reopened);
    }
  }

  Future<void> _copyFile(String fromPath, String toPath) async {
    if (copyFileOverride != null) {
      await copyFileOverride!(fromPath, toPath);
      return;
    }
    final src = File(fromPath);
    if (!await src.exists()) return;
    final tmp = '$toPath.tmp';
    await src.copy(tmp);
    await File(tmp).rename(toPath);
  }

  Future<void> _renameFile(String fromPath, String toPath) async {
    if (renameFileOverride != null) {
      await renameFileOverride!(fromPath, toPath);
      return;
    }
    final src = File(fromPath);
    if (await src.exists()) {
      await src.rename(toPath);
    }
  }

  Future<T> _withInProcessPathLock<T>(
    String dbPath,
    Future<T> Function() action,
  ) async {
    final prev = _inProcessPathLocks[dbPath];
    final completer = Completer<void>();
    _inProcessPathLocks[dbPath] = completer.future;
    if (prev != null) {
      try {
        await prev;
      } catch (_) {}
    }
    try {
      return await action();
    } finally {
      completer.complete();
      if (identical(_inProcessPathLocks[dbPath], completer.future)) {
        _inProcessPathLocks.remove(dbPath);
      }
    }
  }

  Future<File?> _acquireCrossIsolateLock(String dbDir) async {
    if (openDatabaseOverride != null) return null;
    final lockFile = File(p.join(dbDir, 'iky_db_open.lock'));
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (true) {
      try {
        if (!await lockFile.parent.exists()) {
          await lockFile.parent.create(recursive: true);
        }
        await lockFile.create(exclusive: true);
        await lockFile.writeAsString('${DateTime.now().millisecondsSinceEpoch}');
        return lockFile;
      } catch (_) {
        // Recover stale lock left behind by an OS process kill
        try {
          if (await lockFile.exists()) {
            final stat = await lockFile.stat();
            if (DateTime.now().difference(stat.modified) >
                const Duration(seconds: 20)) {
              await lockFile.delete();
              continue;
            }
          }
        } catch (_) {}
        if (DateTime.now().isAfter(deadline)) {
          DiagnosticLogService.instance.log(
            'TASK_DB',
            'Cross-isolate DB lock wait timed out; proceeding with SQLite busy_timeout.',
          );
          return null;
        }
        await Future.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  Future<void> _releaseCrossIsolateLock(File? lockFile) async {
    if (lockFile == null) return;
    try {
      if (await lockFile.exists()) {
        await lockFile.delete();
      }
    } catch (_) {}
  }

  Future<Database> _openConfiguredDb(
    String dbPath,
    String dbKey, {
    int? targetVersion,
    void Function(int oldVer, DataCountsSnapshot counts)? onPreUpgradeCounts,
  }) {
    final effVersion = targetVersion ?? dbVersionOverride ?? _dbVersion;
    return _openDbImpl(
      dbPath,
      password: dbKey,
      version: effVersion,
      onConfigure: (db) async {
        // Use WAL mode + busy timeout so concurrent reads from background alarm
        // isolates and main isolate never corrupt or lock out saved tasks.
        try {
          await db.rawQuery('PRAGMA journal_mode=WAL;');
          await db.rawQuery('PRAGMA busy_timeout=5000;');
        } catch (_) {}
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE tasks (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            description TEXT NOT NULL,
            trigger_type TEXT NOT NULL,
            schedule_type TEXT NOT NULL,
            cron_expression TEXT,
            time_of_day TEXT,
            day_of_week TEXT,
            event_type TEXT,
            is_active INTEGER NOT NULL DEFAULT 1,
            is_completed INTEGER NOT NULL DEFAULT 0,
            completed_at TEXT,
            task_type TEXT NOT NULL DEFAULT 'automation',
            last_run TEXT,
            next_run TEXT,
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE task_audit_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            task_id TEXT NOT NULL,
            title TEXT,
            action TEXT NOT NULL,
            caller TEXT NOT NULL,
            reason TEXT,
            timestamp TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE reminders (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            due_date TEXT,
            is_completed INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            linked_item_id TEXT,
            linked_item_type TEXT
          )
        ''');

        await db.execute('''
          CREATE INDEX idx_reminders_linked_item ON reminders (linked_item_id)
        ''');

        await db.execute('''
          CREATE TABLE conversations (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            last_message TEXT,
            message_count INTEGER NOT NULL DEFAULT 0,
            rolling_summary TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE messages (
            id TEXT PRIMARY KEY,
            conversation_id TEXT NOT NULL,
            is_user INTEGER NOT NULL,
            content TEXT NOT NULL,
            tool_calls_json TEXT,
            confirmation_json TEXT,
            action_json TEXT,
            is_voice INTEGER NOT NULL DEFAULT 0,
            timestamp TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE INDEX idx_messages_conv ON messages (conversation_id, timestamp)
        ''');

        await db.execute('''
          CREATE TABLE memories (
            key TEXT PRIMARY KEY,
            id TEXT,
            value TEXT NOT NULL,
            text TEXT,
            category TEXT NOT NULL DEFAULT 'fact',
            created_at TEXT,
            last_used_at TEXT,
            updated_at TEXT NOT NULL,
            source TEXT NOT NULL DEFAULT 'explicit',
            pinned INTEGER NOT NULL DEFAULT 0
          )
        ''');

        await db.execute('''
          CREATE TABLE processed_emails (
            message_id TEXT PRIMARY KEY,
            processed_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE pending_actions (
            action_id TEXT PRIMARY KEY,
            action_type TEXT NOT NULL,
            title TEXT NOT NULL,
            summary TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            is_confirmed INTEGER NOT NULL DEFAULT 0,
            is_cancelled INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE meta_flags (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await _runV5CalendarEventsMigration(db);
        await _runV6MemoryUpgradeMigration(db);
        await _runV7TodosMigration(db);
        await _runV8ExchangeAndIndexMigration(db);
        await _runV9ReminderTombstoneMigration(db);
        await _runV10ReminderLinkMigration(db);
        await _runV11TodoPriorityMigration(db);
        await db.insert('meta_flags', {
          'key': _flagLegacyPurged,
          'value': '1',
        });
        await db.insert('meta_flags', {
          'key': _flagSchemaVerified,
          'value': '$_dbVersion',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        final migSw = Stopwatch()..start();
        final preCounts = await _countRowsInDb(db);
        onPreUpgradeCounts?.call(oldVersion, preCounts);
        if (oldVersion < 2) {
          await _runLegacyCleanupMigration(db);
        }
        if (oldVersion < 3) {
          await _runV3TaskAuditMigration(db);
        }
        if (oldVersion < 4) {
          await _runV4EmailPrivacyMigration(db);
        }
        if (oldVersion < 5) {
          await _runV5CalendarEventsMigration(db);
        }
        if (oldVersion < 6) {
          await _runV6MemoryUpgradeMigration(db);
        }
        if (oldVersion < 7) {
          await _runV7TodosMigration(db);
        }
        if (oldVersion < 8) {
          await _runV8ExchangeAndIndexMigration(db);
        }
        if (oldVersion < 9) {
          await _runV9ReminderTombstoneMigration(db);
        }
        if (oldVersion < 10) {
          await _runV10ReminderLinkMigration(db);
        }
        if (oldVersion < 11) {
          await _runV11TodoPriorityMigration(db);
        }
        await db.insert(
          'meta_flags',
          {'key': _flagSchemaVerified, 'value': '$_dbVersion'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        StartupTrace.instance.mark(
          'db_migrations',
          detail: 'v$oldVersion->v$newVersion (${migSw.elapsedMilliseconds}ms)',
        );
      },
      onOpen: (db) async {
        // Fast path: skip full schema & backfill sweep once v8 has been verified.
        bool alreadyVerified = false;
        try {
          final rows = await db.query(
            'meta_flags',
            where: 'key = ?',
            whereArgs: [_flagSchemaVerified],
            limit: 1,
          );
          if (rows.isNotEmpty &&
              rows.first['value']?.toString() == '$_dbVersion') {
            alreadyVerified = true;
          }
        } catch (_) {}
        if (alreadyVerified) return;

        final migSw = Stopwatch()..start();
        await _runLegacyCleanupMigration(db);
        await _runV3TaskAuditMigration(db);
        await _runV4EmailPrivacyMigration(db);
        await _runV5CalendarEventsMigration(db);
        await _runV6MemoryUpgradeMigration(db);
        await _runV7TodosMigration(db);
        await _runV8ExchangeAndIndexMigration(db);
        await _runV9ReminderTombstoneMigration(db);
        await _runV10ReminderLinkMigration(db);
        await _runV11TodoPriorityMigration(db);
        await db.insert(
          'meta_flags',
          {'key': _flagSchemaVerified, 'value': '$_dbVersion'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        StartupTrace.instance.mark(
          'db_migrations',
          detail: 'verified_on_open (${migSw.elapsedMilliseconds}ms)',
        );
      },
    );
  }

  Future<Database> _openDatabaseSynchronized({bool isReopen = false}) async {
    final dbDir = dbDirOverride != null
        ? await dbDirOverride!()
        : await getDatabasesPath();
    final dbPath = p.join(dbDir, _dbName);
    final bakPath = '$dbPath.bak';
    final legacyPath = p.join(dbDir, _legacyDbName);

    return _withInProcessPathLock(dbPath, () async {
      final lockFile = await _acquireCrossIsolateLock(dbDir);
      try {
      final encryptedExisted = await _pathExists(dbPath);
      final dbKey = await _resolveDbKey(dbFileExists: encryptedExisted);

      // Reopening a previously initialized database must never rename, restore,
      // delete, or recreate the database file on disk.
      if (isReopen) {
        Object? reopenErr;
        for (int attempt = 0; attempt < 3; attempt++) {
          try {
            final reopened = await _openConfiguredDb(dbPath, dbKey);
            StartupTrace.instance.mark('sqlcipher_reopen');
            return reopened;
          } catch (e) {
            reopenErr = e;
            if (attempt < 2) {
              await Future.delayed(
                Duration(milliseconds: attempt == 0 ? 80 : 200),
              );
            }
          }
        }
        DiagnosticLogService.instance.log(
          'TASK_DB',
          'DB reopen failed without touching existing file (${reopenErr?.runtimeType}).',
        );
        throw reopenErr!;
      }

      final legacyExists = await _pathExists(legacyPath);

      // Copy existing encrypted DB to .bak and app-private backups/ folder (keep 2 latest).
      DataCountsSnapshot? preUpgradeCounts;
      int? preUpgradeSchemaVer;
      Directory? snapshotFolder;
      if (encryptedExisted) {
        try {
          await _copyFile(dbPath, bakPath);
          snapshotFolder = await _savePreMigrationBackupPair(dbPath);
        } catch (e) {
          DiagnosticLogService.instance.log(
            'TASK_DB',
            'Pre-open backup copy skipped (${e.runtimeType})',
          );
        }
      }

      Database? opened;
      Object? lastErr;
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          opened = await _openConfiguredDb(
            dbPath,
            dbKey,
            onPreUpgradeCounts: (oldVer, counts) {
              preUpgradeSchemaVer = oldVer;
              preUpgradeCounts = counts;
            },
          );
          break;
        } catch (e) {
          lastErr = e;
          if (attempt == 0) {
            await Future.delayed(const Duration(milliseconds: 120));
          }
        }
      }

      // If migration failed on an existing DB, restore pre-migration backup and continue on old schema.
      if (opened == null &&
          encryptedExisted &&
          preUpgradeSchemaVer != null &&
          snapshotFolder != null) {
        final ts = DateTime.now().millisecondsSinceEpoch;
        try {
          final snapDb = File(p.join(snapshotFolder.path, 'iky_bot_encrypted.db'));
          if (await _pathExists(snapDb.path) || await _pathExists(bakPath)) {
            await _renameFile(dbPath, '$dbPath.failed.$ts');
            await _copyFile(
              (await _pathExists(snapDb.path)) ? snapDb.path : bakPath,
              dbPath,
            );
            await _restoreProfileBackupFrom(snapshotFolder);
            opened = await _openConfiguredDb(
              dbPath,
              dbKey,
              targetVersion: preUpgradeSchemaVer,
            );
            _openedOnOldSchema = true;
            DiagnosticLogService.instance.log(
              'UpgradeCheck',
              'Migration to v${dbVersionOverride ?? _dbVersion} failed (${lastErr.runtimeType}); restored pre-migration backup on v$preUpgradeSchemaVer (old kept as .failed.$ts).',
            );
          }
        } catch (migRestoreErr) {
          opened = null;
          DiagnosticLogService.instance.log(
            'TASK_DB',
            'Pre-migration fallback restore failed (${migRestoreErr.runtimeType}).',
          );
        }
        // Never fall through to destructive fresh-DB recovery after a failed
        // migration on an existing database — keep files untouched and throw.
        if (opened == null) {
          throw lastErr ?? StateError('Migration failed and backup could not be opened.');
        }
      }

      if (opened == null) {
        final bakExists = await _pathExists(bakPath);
        if (bakExists) {
          final ts = DateTime.now().millisecondsSinceEpoch;
          try {
            if (encryptedExisted) {
              await _renameFile(dbPath, '$dbPath.corrupt.$ts');
            }
            await _copyFile(bakPath, dbPath);
            opened = await _openConfiguredDb(dbPath, dbKey);
            try {
              await opened.rawQuery('PRAGMA integrity_check;');
            } catch (_) {}
            DiagnosticLogService.instance.log(
              'TASK_DB',
              'DB open failed (${lastErr.runtimeType}); restored from .bak cleanly (old kept as .corrupt.$ts).',
            );
          } catch (restoreErr) {
            opened = null;
            DiagnosticLogService.instance.log(
              'TASK_DB',
              'DB restore from .bak failed (${restoreErr.runtimeType}).',
            );
          }
        }
      }

      if (opened == null) {
        final ts = DateTime.now().millisecondsSinceEpoch;
        if (await _pathExists(dbPath)) {
          await _renameFile(dbPath, '$dbPath.corrupt.$ts');
        }
        DiagnosticLogService.instance.log(
          'TASK_DB',
          'DB open recovery created fresh DB after preserving unreadable file (.corrupt.$ts; err=${lastErr?.runtimeType}).',
        );
        opened = await _openConfiguredDb(dbPath, dbKey);
      }

      if (!encryptedExisted) {
        try {
          await _copyFile(dbPath, bakPath);
        } catch (_) {}
      }

      if (legacyExists) {
        await _migrateUnencryptedLegacyDb(opened, legacyPath);
      }

      final afterCounts = await _countRowsInDb(opened);
      _lastDataCounts = afterCounts;
      await _recordUpgradeSelfCheck(
        preUpgradeCounts,
        afterCounts,
        restoredOldSchema: _openedOnOldSchema,
      );

      StartupTrace.instance.mark('sqlcipher_open');
      return opened;
      } finally {
        await _releaseCrossIsolateLock(lockFile);
      }
    });
  }

  Future<void> _migrateUnencryptedLegacyDb(
    Database targetDb,
    String legacyPath,
  ) async {
    Database? legacyDb;
    bool migratedOk = false;
    try {
      legacyDb = await _openDbImpl(legacyPath, readOnly: true);
      final tableRows = await legacyDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      final legacyTables =
          tableRows.map((r) => (r['name'] ?? '').toString()).toSet();

      const copyTables = [
        'tasks',
        'todos',
        'task_audit_log',
        'reminders',
        'conversations',
        'messages',
        'memories',
        'pending_actions',
        'iky_calendar_events',
        'meta_flags',
      ];
      for (final tbl in copyTables) {
        if (!legacyTables.contains(tbl)) continue;
        final rows = await legacyDb.query(tbl);
        for (final r in rows) {
          await targetDb.insert(
            tbl,
            r,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      }
      if (legacyTables.contains('processed_emails')) {
        final emailRows = await legacyDb.query(
          'processed_emails',
          columns: ['message_id', 'processed_at'],
        );
        for (final r in emailRows) {
          await targetDb.insert(
            'processed_emails',
            r,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      }
      migratedOk = true;
    } catch (e) {
      DiagnosticLogService.instance.log(
        'TASK_DB',
        'Legacy DB migration deferred (${e.runtimeType})',
      );
    } finally {
      try {
        await legacyDb?.close();
      } catch (_) {}
      if (migratedOk) {
        try {
          if (deleteDatabaseOverride != null) {
            await deleteDatabaseOverride!(legacyPath);
          } else {
            await deleteDatabase(legacyPath);
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _runV4EmailPrivacyMigration(Database db) async {
    try {
      final cols = await db.rawQuery('PRAGMA table_info(processed_emails)');
      final names = cols.map((c) => (c['name'] ?? '').toString()).toSet();
      if (names.contains('sender') || names.contains('subject')) {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS processed_emails_min (
            message_id TEXT PRIMARY KEY,
            processed_at TEXT NOT NULL
          )
        ''');
        await db.execute('''
          INSERT OR IGNORE INTO processed_emails_min (message_id, processed_at)
          SELECT message_id, processed_at FROM processed_emails
        ''');
        await db.execute('DROP TABLE processed_emails');
        await db.execute('ALTER TABLE processed_emails_min RENAME TO processed_emails');
      }
    } catch (_) {}
  }

  Future<void> _runV5CalendarEventsMigration(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS iky_calendar_events (
        event_id TEXT PRIMARY KEY,
        calendar_id TEXT NOT NULL,
        calendar_name TEXT,
        title TEXT NOT NULL,
        description TEXT,
        location TEXT,
        start_iso TEXT NOT NULL,
        end_iso TEXT NOT NULL,
        all_day INTEGER NOT NULL DEFAULT 0,
        recurrence TEXT,
        reminder_minutes INTEGER NOT NULL DEFAULT 10,
        created_at TEXT NOT NULL
      )
    ''');
    try {
      final msgCols = await db.rawQuery('PRAGMA table_info(messages)');
      final msgNames = msgCols.map((c) => (c['name'] ?? '').toString()).toSet();
      if (!msgNames.contains('action_json')) {
        await db.execute('ALTER TABLE messages ADD COLUMN action_json TEXT');
      }
    } catch (_) {}
  }

  Future<void> _runV6MemoryUpgradeMigration(Database db) async {
    try {
      final cols = await db.rawQuery('PRAGMA table_info(memories)');
      final names = cols.map((c) => (c['name'] ?? '').toString()).toSet();
      if (names.isNotEmpty) {
        if (!names.contains('id')) {
          await db.execute('ALTER TABLE memories ADD COLUMN id TEXT');
        }
        if (!names.contains('text')) {
          await db.execute('ALTER TABLE memories ADD COLUMN text TEXT');
        }
        if (!names.contains('created_at')) {
          await db.execute('ALTER TABLE memories ADD COLUMN created_at TEXT');
        }
        if (!names.contains('last_used_at')) {
          await db.execute('ALTER TABLE memories ADD COLUMN last_used_at TEXT');
        }
        if (!names.contains('source')) {
          await db.execute(
            "ALTER TABLE memories ADD COLUMN source TEXT NOT NULL DEFAULT 'explicit'",
          );
        }
        if (!names.contains('pinned')) {
          await db.execute(
            'ALTER TABLE memories ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0',
          );
        }
      }
    } catch (_) {}
    try {
      final cCols = await db.rawQuery('PRAGMA table_info(conversations)');
      final cNames = cCols.map((c) => (c['name'] ?? '').toString()).toSet();
      if (cNames.isNotEmpty && !cNames.contains('rolling_summary')) {
        await db.execute(
          'ALTER TABLE conversations ADD COLUMN rolling_summary TEXT',
        );
      }
    } catch (_) {}
  }

  Future<void> _runV7TodosMigration(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS todos (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        notes TEXT,
        due_date TEXT,
        due_time TEXT,
        done INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        completed_at TEXT,
        reminder_enabled INTEGER NOT NULL DEFAULT 0,
        reminder_time TEXT,
        add_to_calendar INTEGER NOT NULL DEFAULT 0,
        calendar_id TEXT,
        calendar_event_id TEXT,
        is_high_priority INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  /// Idempotent v11 migration adding `todos.is_high_priority` (default 0).
  Future<void> _runV11TodoPriorityMigration(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(todos)');
    final names = cols.map((c) => (c['name'] ?? '').toString()).toSet();
    if (names.isEmpty || names.contains('is_high_priority')) return;
    try {
      await db.execute(
        'ALTER TABLE todos ADD COLUMN is_high_priority INTEGER NOT NULL DEFAULT 0',
      );
    } catch (e) {
      if (!e.toString().toLowerCase().contains('duplicate column')) {
        rethrow;
      }
    }
  }

  Future<void> _runV8ExchangeAndIndexMigration(Database db) async {
    try {
      final cCols = await db.rawQuery('PRAGMA table_info(conversations)');
      final cNames = cCols.map((c) => (c['name'] ?? '').toString()).toSet();
      if (cNames.isNotEmpty) {
        if (!cNames.contains('last_user_message')) {
          await db.execute(
            'ALTER TABLE conversations ADD COLUMN last_user_message TEXT',
          );
        }
        if (!cNames.contains('last_assistant_message')) {
          await db.execute(
            'ALTER TABLE conversations ADD COLUMN last_assistant_message TEXT',
          );
        }
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_messages_conv_ts ON messages(conversation_id, timestamp)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_todos_done_due ON todos(done, due_date)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_memories_pin_used ON memories(pinned, last_used_at)',
      );
      // Backfill paired last_user_message / last_assistant_message on pre-v8 rows
      final convRows = await db.query('conversations');
      for (final c in convRows) {
        final cid = (c['id'] ?? '').toString();
        if (cid.isEmpty) continue;
        final existingU = (c['last_user_message'] ?? '').toString().trim();
        final existingA = (c['last_assistant_message'] ?? '').toString().trim();
        if (existingU.isNotEmpty && existingA.isNotEmpty) continue;

        final msgs = await db.query(
          'messages',
          where: 'conversation_id = ?',
          whereArgs: [cid],
          orderBy: 'timestamp ASC',
        );
        if (msgs.isEmpty) continue;
        int lastUserIdx = -1;
        for (int i = msgs.length - 1; i >= 0; i--) {
          if (((msgs[i]['is_user'] as num?) ?? 0) == 1) {
            lastUserIdx = i;
            break;
          }
        }
        String? backU;
        String? backA;
        if (lastUserIdx >= 0) {
          backU = (msgs[lastUserIdx]['text'] ?? '').toString();
          for (int j = msgs.length - 1; j > lastUserIdx; j--) {
            if (((msgs[j]['is_user'] as num?) ?? 0) == 0) {
              backA = (msgs[j]['text'] ?? '').toString();
              break;
            }
          }
        }
        backA ??= (c['last_message'] as String?);
        if ((backU != null && backU.isNotEmpty) ||
            (backA != null && backA.isNotEmpty)) {
          await db.update(
            'conversations',
            {
              if (backU != null && backU.isNotEmpty)
                'last_user_message': backU,
              if (backA != null && backA.isNotEmpty)
                'last_assistant_message': backA,
            },
            where: 'id = ?',
            whereArgs: [cid],
          );
        }
      }
    } catch (_) {}
  }

  Future<void> wipeAllData() async {
    _memTasks.clear();
    _memTodos.clear();
    _memReminders.clear();
    _memConversations.clear();
    _memMessages.clear();
    _memMemories.clear();
    _memProcessedEmails.clear();
    _memPendingActions.clear();
    _memAuditLogs.clear();
    _memTrackedCalendarEvents.clear();
    _memTombstones.clear();
    _memFiredOccurrences.clear();
    _pendingLegacyAlarmPurge.clear();
    _memLegacyPurged = true;

    if (inMemoryOnly) return;
    _hasOpenedSuccessfully = false;
    await close();
    try {
      final dbDir = dbDirOverride != null
          ? await dbDirOverride!()
          : await getDatabasesPath();
      for (final name in [_dbName, _legacyDbName]) {
        final full = p.join(dbDir, name);
        await deleteDatabase(full);
        for (final suffix in ['-wal', '-shm', '.bak']) {
          final f = File('$full$suffix');
          if (await f.exists()) {
            await f.delete();
          }
        }
      }
    } catch (_) {}
    memProfileSnapshotOverride = null;
  }

  Future<void> _runV3TaskAuditMigration(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(tasks)');
    final names = cols.map((c) => (c['name'] ?? '').toString()).toSet();
    if (!names.contains('is_completed')) {
      await db.execute(
        'ALTER TABLE tasks ADD COLUMN is_completed INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!names.contains('completed_at')) {
      await db.execute('ALTER TABLE tasks ADD COLUMN completed_at TEXT');
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS task_audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL,
        title TEXT,
        action TEXT NOT NULL,
        caller TEXT NOT NULL,
        reason TEXT,
        timestamp TEXT NOT NULL
      )
    ''');
  }

  /// One-time migration from v1 -> v2: removes ONLY old auto-seeded sample rows
  /// flagged by ID/exact legacy title, and records them for alarm/audio cancellation.
  Future<void> _runLegacyCleanupMigration(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS meta_flags (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    final flagRows = await db.query(
      'meta_flags',
      where: 'key = ?',
      whereArgs: [_flagLegacyPurged],
      limit: 1,
    );
    if (flagRows.isNotEmpty && flagRows.first['value'] == '1') {
      return;
    }

    final idPlaceholders = List.filled(legacyDefaultTaskIds.length, '?').join(',');
    final titlePlaceholders = List.filled(legacyDefaultTaskTitles.length, '?').join(',');
    final matchingTasks = await db.query(
      'tasks',
      columns: ['id', 'title'],
      where: "id IN ($idPlaceholders) OR (id NOT LIKE 'task_%' AND title IN ($titlePlaceholders))",
      whereArgs: [...legacyDefaultTaskIds, ...legacyDefaultTaskTitles],
    );
    for (final r in matchingTasks) {
      _pendingLegacyAlarmPurge.add({
        'id': (r['id'] ?? '').toString(),
        'title': (r['title'] ?? '').toString(),
      });
    }

    await db.delete(
      'tasks',
      where: "id IN ($idPlaceholders) OR (id NOT LIKE 'task_%' AND title IN ($titlePlaceholders))",
      whereArgs: [...legacyDefaultTaskIds, ...legacyDefaultTaskTitles],
    );

    final remIdPlaceholders =
        List.filled(legacyDefaultReminderIds.length, '?').join(',');
    final remTitlePlaceholders =
        List.filled(legacyDefaultReminderTitles.length, '?').join(',');
    await db.delete(
      'reminders',
      where: 'id IN ($remIdPlaceholders) OR title IN ($remTitlePlaceholders)',
      whereArgs: [...legacyDefaultReminderIds, ...legacyDefaultReminderTitles],
    );

    await db.insert(
      'meta_flags',
      {'key': _flagLegacyPurged, 'value': '1'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Test helper: removes legacy default rows from memory when simulating a v1 -> v2 upgrade
  /// while preserving user-created tasks.
  void runLegacyPurgeInMemoryForTest({bool force = false}) {
    if (!inMemoryOnly || (_memLegacyPurged && !force)) return;
    _memTasks.removeWhere((t) {
      final isLegacy = legacyDefaultTaskIds.contains(t.id) ||
          legacyDefaultTaskTitles.contains(t.title);
      if (isLegacy) {
        _pendingLegacyAlarmPurge.add({'id': t.id, 'title': t.title});
      }
      return isLegacy;
    });
    _memReminders.removeWhere((r) {
      final id = (r['id'] ?? '').toString();
      final title = (r['title'] ?? '').toString();
      return legacyDefaultReminderIds.contains(id) ||
          legacyDefaultReminderTitles.contains(title);
    });
    _memLegacyPurged = true;
  }

  bool _emptyConvsPrunedOnce = false;

  /// Initializes storage cleanly with ZERO auto-seeded tasks, routines, or reminders.
  Future<void> initialize() async {
    if (inMemoryOnly) {
      runLegacyPurgeInMemoryForTest();
      if (!_emptyConvsPrunedOnce) {
        _emptyConvsPrunedOnce = true;
        await pruneEmptyConversations();
      }
      return;
    }
    final db = await _database();
    if (!_emptyConvsPrunedOnce) {
      _emptyConvsPrunedOnce = true;
      try {
        final done = await db.query(
          'meta_flags',
          where: 'key = ?',
          whereArgs: ['empty_convs_pruned_v209'],
          limit: 1,
        );
        if (done.isEmpty) {
          await pruneEmptyConversations();
          await db.insert(
            'meta_flags',
            {'key': 'empty_convs_pruned_v209', 'value': '1'},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      } catch (_) {}
    }
  }

  /// Kept as an alias so existing callers compile cleanly; never seeds defaults.
  Future<void> initializeAndSeed() => initialize();

  // ------------------------------------------------------------------
  // TASKS CRUD
  // ------------------------------------------------------------------
  ScheduledTask _taskFromRow(Map<String, dynamic> row) {
    return ScheduledTask(
      id: row['id'] as String,
      title: row['title'] as String,
      description: (row['description'] as String?) ?? '',
      triggerType: (row['trigger_type'] as String?) ?? 'time',
      scheduleType: (row['schedule_type'] as String?) ?? 'daily',
      cronExpression: row['cron_expression'] as String?,
      timeOfDay: row['time_of_day'] as String?,
      dayOfWeek: row['day_of_week'] as String?,
      eventType: row['event_type'] as String?,
      isActive: (row['is_active'] as int? ?? 1) == 1,
      isCompleted: (row['is_completed'] as int? ?? 0) == 1,
      completedAt: row['completed_at'] != null
          ? DateTime.tryParse(row['completed_at'] as String)
          : null,
      taskType: (row['task_type'] as String?) ?? 'automation',
      lastRun: row['last_run'] != null ? DateTime.tryParse(row['last_run'] as String) : null,
      nextRun: row['next_run'] != null ? DateTime.tryParse(row['next_run'] as String) : null,
    );
  }

  Future<void> _recordTaskAudit({
    required String taskId,
    required String title,
    required String action,
    required String caller,
    String? reason,
  }) async {
    final nowIso = _now().toIso8601String();
    DiagnosticLogService.instance.log(
      'TASK_DB',
      '$action "$title" ($taskId) by $caller${reason != null && reason.isNotEmpty ? ' [$reason]' : ''}',
    );
    if (inMemoryOnly) {
      _memAuditLogs.insert(0, {
        'id': _memAuditLogs.length + 1,
        'task_id': taskId,
        'title': title,
        'action': action,
        'caller': caller,
        'reason': reason ?? '',
        'timestamp': nowIso,
      });
      if (_memAuditLogs.length > 200) _memAuditLogs.removeLast();
      return;
    }
    try {
      final db = await _database();
      await db.insert('task_audit_log', {
        'task_id': taskId,
        'title': title,
        'action': action,
        'caller': caller,
        'reason': reason ?? '',
        'timestamp': nowIso,
      });
    } catch (_) {}
  }

  Future<void> recordTaskAuditEvent({
    required String taskId,
    required String title,
    required String action,
    required String caller,
    String? reason,
  }) =>
      _recordTaskAudit(
        taskId: taskId,
        title: title,
        action: action,
        caller: caller,
        reason: reason,
      );

  Future<List<Map<String, dynamic>>> listTaskAuditLogs({int limit = 100}) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      return List<Map<String, dynamic>>.from(_memAuditLogs.take(limit));
    }
    final db = await _database();
    return db.query(
      'task_audit_log',
      orderBy: 'id DESC',
      limit: limit,
    );
  }

  Future<List<ScheduledTask>> listTasks({String? status}) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      if (status == 'active') {
        return _memTasks.where((t) => t.isActive && !t.isCompleted).toList();
      }
      if (status == 'paused') {
        return _memTasks.where((t) => !t.isActive && !t.isCompleted).toList();
      }
      if (status == 'completed') {
        return _memTasks.where((t) => t.isCompleted).toList();
      }
      return List.unmodifiable(_memTasks);
    }

    String? where;
    if (status == 'active') where = 'is_active = 1 AND is_completed = 0';
    if (status == 'paused') where = 'is_active = 0 AND is_completed = 0';
    if (status == 'completed') where = 'is_completed = 1';

    final rows = await _runWithDb(
      (db) => db.query(
        'tasks',
        where: where,
        orderBy: 'is_completed ASC, created_at DESC',
      ),
    );
    return rows.map(_taskFromRow).toList();
  }

  Future<ScheduledTask?> getTask(String taskId) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      for (final t in _memTasks) {
        if (t.id == taskId) return t;
      }
      return null;
    }
    final rows = await _runWithDb(
      (db) => db.query('tasks', where: 'id = ?', whereArgs: [taskId], limit: 1),
    );
    return rows.isEmpty ? null : _taskFromRow(rows.first);
  }

  Future<ScheduledTask> createTask({
    required String title,
    String description = '',
    String triggerType = 'time',
    String scheduleType = 'daily',
    String? timeOfDay = '08:30',
    String? dayOfWeek,
    String? cronExpression,
    String? eventType,
    String taskType = 'automation',
    bool isActive = true,
    String caller = 'user',
    String? reason,
  }) async {
    await initializeAndSeed();
    final id = 'task_${_uuid.v4().substring(0, 8)}';
    final nowIso = DateTime.now().toIso8601String();
    final effectiveTime =
        triggerType == 'time' ? (timeOfDay ?? '08:30') : null;

    if (inMemoryOnly) {
      final created = ScheduledTask(
        id: id,
        title: title,
        description: description,
        triggerType: triggerType,
        scheduleType: scheduleType,
        timeOfDay: effectiveTime,
        dayOfWeek: dayOfWeek,
        cronExpression: cronExpression,
        eventType: eventType,
        taskType: taskType,
        isActive: isActive,
        nextRun: DateTime.now(),
      );
      _memTasks.insert(0, created);
      await _recordTaskAudit(
        taskId: id,
        title: title,
        action: 'create',
        caller: caller,
        reason: reason ?? scheduleType,
      );
      return created;
    }

    final db = await _database();
    final row = {
      'id': id,
      'title': title,
      'description': description,
      'trigger_type': triggerType,
      'schedule_type': scheduleType,
      'cron_expression': cronExpression,
      'time_of_day': effectiveTime,
      'day_of_week': dayOfWeek,
      'event_type': eventType,
      'is_active': isActive ? 1 : 0,
      'is_completed': 0,
      'completed_at': null,
      'task_type': taskType,
      'last_run': null,
      'next_run': nowIso,
      'created_at': nowIso,
    };
    await db.insert('tasks', row);
    await _recordTaskAudit(
      taskId: id,
      title: title,
      action: 'create',
      caller: caller,
      reason: reason ?? scheduleType,
    );
    return _taskFromRow(row);
  }

  Future<ScheduledTask?> updateTask({
    required String taskId,
    String? title,
    String? description,
    String? timeOfDay,
    String? scheduleType,
    String? dayOfWeek,
    String? cronExpression,
    bool? isActive,
    bool? isCompleted,
    DateTime? completedAt,
    String caller = 'user',
    String? reason,
  }) async {
    final existing = await getTask(taskId);
    if (existing == null) return null;

    final updated = existing.copyWith(
      title: title,
      description: description,
      timeOfDay: timeOfDay,
      scheduleType: scheduleType,
      dayOfWeek: dayOfWeek,
      cronExpression: cronExpression,
      isActive: isActive,
      isCompleted: isCompleted,
      completedAt: completedAt,
    );

    if (inMemoryOnly) {
      final idx = _memTasks.indexWhere((t) => t.id == taskId);
      if (idx != -1) _memTasks[idx] = updated;
      await _recordTaskAudit(
        taskId: taskId,
        title: updated.title,
        action: 'update',
        caller: caller,
        reason: reason,
      );
      return updated;
    }

    final db = await _database();
    await db.update(
      'tasks',
      {
        'title': updated.title,
        'description': updated.description,
        'time_of_day': updated.timeOfDay,
        'schedule_type': updated.scheduleType,
        'day_of_week': updated.dayOfWeek,
        'cron_expression': updated.cronExpression,
        'is_active': updated.isActive ? 1 : 0,
        'is_completed': updated.isCompleted ? 1 : 0,
        'completed_at': updated.completedAt?.toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [taskId],
    );
    await _recordTaskAudit(
      taskId: taskId,
      title: updated.title,
      action: 'update',
      caller: caller,
      reason: reason,
    );
    return updated;
  }

  Future<bool?> toggleTask(String taskId, {String caller = 'user'}) async {
    final existing = await getTask(taskId);
    if (existing == null) return null;
    final next = !existing.isActive;
    await updateTask(
      taskId: taskId,
      isActive: next,
      isCompleted: next ? false : existing.isCompleted,
      caller: caller,
      reason: next ? 'resumed' : 'paused',
    );
    return next;
  }

  Future<void> markTaskRan(String taskId, {String caller = 'scheduler'}) async {
    final existing = await getTask(taskId);
    final now = DateTime.now();
    if (inMemoryOnly) {
      final idx = _memTasks.indexWhere((t) => t.id == taskId);
      if (idx != -1) _memTasks[idx] = _memTasks[idx].copyWith(lastRun: now);
      await _recordTaskAudit(
        taskId: taskId,
        title: existing?.title ?? taskId,
        action: 'run',
        caller: caller,
      );
      return;
    }
    final db = await _database();
    await db.update(
      'tasks',
      {'last_run': now.toIso8601String()},
      where: 'id = ?',
      whereArgs: [taskId],
    );
    await _recordTaskAudit(
      taskId: taskId,
      title: existing?.title ?? taskId,
      action: 'run',
      caller: caller,
    );
  }

  Future<void> markTaskCompleted(
    String taskId, {
    String caller = 'scheduler',
    String? reason,
  }) async {
    final existing = await getTask(taskId);
    if (existing == null) return;
    final now = _now();
    if (inMemoryOnly) {
      final idx = _memTasks.indexWhere((t) => t.id == taskId);
      if (idx != -1) {
        _memTasks[idx] = _memTasks[idx].copyWith(
          isActive: false,
          isCompleted: true,
          completedAt: now,
          lastRun: now,
        );
      }
      await _recordTaskAudit(
        taskId: taskId,
        title: existing.title,
        action: 'complete',
        caller: caller,
        reason: reason ?? 'Moved to Completed',
      );
      await syncLinkedRemindersForItem(
        taskId,
        linkedItemType: 'task',
        deleteRows: false,
        caller: caller,
      );
      return;
    }
    final db = await _database();
    await db.update(
      'tasks',
      {
        'is_active': 0,
        'is_completed': 1,
        'completed_at': now.toIso8601String(),
        'last_run': now.toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [taskId],
    );
    await _recordTaskAudit(
      taskId: taskId,
      title: existing.title,
      action: 'complete',
      caller: caller,
      reason: reason ?? 'Moved to Completed',
    );
    await syncLinkedRemindersForItem(
      taskId,
      linkedItemType: 'task',
      deleteRows: false,
      caller: caller,
    );
  }

  Future<bool> deleteTask(
    String taskId, {
    String caller = 'user',
    String? reason,
  }) async {
    final existing = await getTask(taskId);
    if (inMemoryOnly) {
      final before = _memTasks.length;
      _memTasks.removeWhere((t) => t.id == taskId);
      final removed = _memTasks.length < before;
      await recordTombstone(taskId, kind: 'task');
      if (removed) {
        await _recordTaskAudit(
          taskId: taskId,
          title: existing?.title ?? taskId,
          action: 'delete',
          caller: caller,
          reason: reason,
        );
        await syncLinkedRemindersForItem(
          taskId,
          linkedItemType: 'task',
          deleteRows: true,
          caller: caller,
        );
      }
      return removed;
    }
    final db = await _database();
    final count = await db.delete('tasks', where: 'id = ?', whereArgs: [taskId]);
    if (count > 0) {
      await _recordTaskAudit(
        taskId: taskId,
        title: existing?.title ?? taskId,
        action: 'delete',
        caller: caller,
        reason: reason,
      );
      await syncLinkedRemindersForItem(
        taskId,
        linkedItemType: 'task',
        deleteRows: true,
        caller: caller,
      );
    }
    await recordTombstone(taskId, kind: 'task');
    return count > 0;
  }

  Future<bool> updateReminder(
    String reminderId, {
    String? title,
    String? dueDate,
    bool? isCompleted,
    String caller = 'user',
  }) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      final idx = _memReminders.indexWhere((r) => r['id'] == reminderId);
      if (idx == -1) return false;
      final copy = Map<String, dynamic>.from(_memReminders[idx]);
      if (title != null && title.trim().isNotEmpty) copy['title'] = title.trim();
      if (dueDate != null) copy['due_date'] = dueDate.trim();
      if (isCompleted != null) copy['is_completed'] = isCompleted;
      _memReminders[idx] = copy;
      await _recordTaskAudit(
        taskId: reminderId,
        title: (copy['title'] ?? reminderId).toString(),
        action: isCompleted == true ? 'complete_reminder' : 'update_reminder',
        caller: caller,
      );
      return true;
    }
    final db = await _database();
    final rows = await db.query('reminders', where: 'id = ?', whereArgs: [reminderId], limit: 1);
    if (rows.isEmpty) return false;
    final updates = <String, Object?>{};
    if (title != null && title.trim().isNotEmpty) updates['title'] = title.trim();
    if (dueDate != null) updates['due_date'] = dueDate.trim();
    if (isCompleted != null) updates['is_completed'] = isCompleted ? 1 : 0;
    if (updates.isEmpty) return true;
    final count = await db.update('reminders', updates, where: 'id = ?', whereArgs: [reminderId]);
    if (count > 0) {
      await _recordTaskAudit(
        taskId: reminderId,
        title: (updates['title'] ?? rows.first['title'] ?? reminderId).toString(),
        action: isCompleted == true ? 'complete_reminder' : 'update_reminder',
        caller: caller,
      );
    }
    return count > 0;
  }

  // ------------------------------------------------------------------
  // REMINDERS CRUD
  // ------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> listReminders({bool includeCompleted = false}) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      return _memReminders
          .where((r) => includeCompleted || r['is_completed'] != true)
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
    }
    final rows = await _runWithDb(
      (db) => db.query(
        'reminders',
        where: includeCompleted ? null : 'is_completed = 0',
        orderBy: 'created_at DESC',
      ),
    );
    return rows
        .map((r) => {
              'id': r['id'],
              'title': r['title'],
              'due_date': r['due_date'] ?? 'Upcoming',
              'is_completed': (r['is_completed'] as int? ?? 0) == 1,
              'created_at': r['created_at'],
              'linked_item_id': r['linked_item_id'],
              'linked_item_type': r['linked_item_type'],
            })
        .toList();
  }

  Future<Map<String, dynamic>> createReminder({
    required String title,
    String? dueDate,
    String? linkedItemId,
    String? linkedItemType,
  }) async {
    await initializeAndSeed();
    final id = 'rem_${_uuid.v4().substring(0, 8)}';
    final nowIso = _now().toIso8601String();
    final due = dueDate?.trim().isNotEmpty == true ? dueDate!.trim() : 'Today';
    final cleanLinkId =
        linkedItemId?.trim().isNotEmpty == true ? linkedItemId!.trim() : null;
    final cleanLinkType =
        (cleanLinkId != null && linkedItemType?.trim().isNotEmpty == true)
            ? linkedItemType!.trim()
            : null;

    if (inMemoryOnly) {
      final item = {
        'id': id,
        'title': title,
        'due_date': due,
        'is_completed': false,
        'created_at': nowIso,
        'linked_item_id': cleanLinkId,
        'linked_item_type': cleanLinkType,
      };
      _memReminders.insert(0, item);
      return {'status': 'created', 'reminder': item};
    }

    final db = await _database();
    await db.insert('reminders', {
      'id': id,
      'title': title,
      'due_date': due,
      'is_completed': 0,
      'created_at': nowIso,
      'linked_item_id': cleanLinkId,
      'linked_item_type': cleanLinkType,
    });
    return {
      'status': 'created',
      'reminder': {
        'id': id,
        'title': title,
        'due_date': due,
        'is_completed': false,
        'created_at': nowIso,
        'linked_item_id': cleanLinkId,
        'linked_item_type': cleanLinkType,
      },
    };
  }

  /// Normalizes a task/to-do/reminder title strictly for the one-time legacy
  /// repair guard — ongoing linking uses exact `linked_item_id` only.
  static String normalizeItemTitle(String raw) =>
      raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  /// Returns only reminders explicitly linked to [linkedItemId] (never matches by title).
  Future<List<Map<String, dynamic>>> listLinkedReminders(
    String linkedItemId, {
    String? linkedItemType,
    bool includeCompleted = false,
  }) async {
    final cleanId = linkedItemId.trim();
    if (cleanId.isEmpty) return const [];
    final all = await listReminders(includeCompleted: includeCompleted);
    return all.where((r) {
      if ((r['linked_item_id'] ?? '').toString() != cleanId) return false;
      if (linkedItemType != null && linkedItemType.isNotEmpty) {
        final rt = (r['linked_item_type'] ?? '').toString();
        if (rt.isNotEmpty && rt != linkedItemType) return false;
      }
      return true;
    }).toList();
  }

  /// Syncs standalone `reminders` rows explicitly linked to [linkedItemId]
  /// (never matches by title, so separate items sharing a name stay untouched).
  /// When [deleteRows] is false, marks only active linked reminders completed.
  /// When [deleteRows] is true, removes both active and completed linked reminders.
  Future<List<Map<String, String>>> syncLinkedRemindersForItem(
    String linkedItemId, {
    String? linkedItemType,
    required bool deleteRows,
    String caller = 'sync',
  }) async {
    final candidates = await listLinkedReminders(
      linkedItemId,
      linkedItemType: linkedItemType,
      includeCompleted: deleteRows,
    );
    final affected = <Map<String, String>>[];
    for (final r in candidates) {
      final rId = (r['id'] ?? '').toString();
      final rTitle = (r['title'] ?? '').toString();
      if (rId.isEmpty) continue;
      if (deleteRows) {
        await deleteReminder(rId, caller: caller);
      } else {
        await updateReminder(
          rId,
          isCompleted: true,
          caller: caller,
        );
      }
      affected.add({'id': rId, 'title': rTitle});
    }
    return affected;
  }

  static DateTime? _parseRepairDueDate(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return null;
    final low = s.toLowerCase();
    if (low == 'today' || low == 'upcoming' || low == 'tomorrow') return null;
    // Date-only YYYY-MM-DD is valid through the end of that local day.
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
      final d = DateTime.tryParse(s);
      if (d == null) return null;
      return DateTime(d.year, d.month, d.day, 23, 59, 59);
    }
    return TimeFormatter.parseFlexibleDate(s);
  }

  /// Runs ONCE (persisted via `meta_flags['legacy_reminder_repair_v10']`) to mark
  /// clearly stuck, pre-v10 unlinked past reminders completed without ever touching:
  /// - reminders that already have a `linked_item_id`,
  /// - future or undated reminders (e.g. `'Today'`, `'Upcoming'`, or dates > now),
  /// - reminders created or due AFTER the matching item was completed/deleted,
  /// - titles that have any currently active (incomplete) to-do or routine, or
  /// - ambiguous duplicate past unlinked reminders sharing the same title.
  /// Never deletes rows.
  Future<List<Map<String, String>>> runOneTimeLegacyReminderRepair({
    DateTime? now,
  }) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      if (_memLegacyReminderRepairDone) return const [];
    } else {
      final db = await _database();
      try {
        final rows = await db.query(
          'meta_flags',
          where: 'key = ?',
          whereArgs: [_flagLegacyReminderRepairV10],
          limit: 1,
        );
        if (rows.isNotEmpty && rows.first['value'] == '1') {
          return const [];
        }
      } catch (_) {}
    }

    final refNow = (now ?? _now()).toLocal();
    final activeUnlinked = (await listReminders(includeCompleted: false))
        .where((r) => (r['linked_item_id'] ?? '').toString().trim().isEmpty)
        .toList();

    final repaired = <Map<String, String>>[];
    if (activeUnlinked.isNotEmpty) {
      final activeTodoNorms = <String>{};
      final activeTaskNorms = <String>{};
      final latestClosedAtByNorm = <String, DateTime>{};

      void recordClosed(String rawTitle, DateTime? closedAt) {
        final n = normalizeItemTitle(rawTitle);
        if (n.length < 2 || closedAt == null) return;
        final prev = latestClosedAtByNorm[n];
        if (prev == null || closedAt.isAfter(prev)) {
          latestClosedAtByNorm[n] = closedAt.toLocal();
        }
      }

      for (final t in await listTodos()) {
        final n = normalizeItemTitle(t.title);
        if (n.length < 2) continue;
        if (t.done) {
          recordClosed(t.title, t.completedAt);
        } else {
          activeTodoNorms.add(n);
        }
      }
      for (final t in await listTasks()) {
        final n = normalizeItemTitle(t.title);
        if (n.length < 2) continue;
        if (t.isCompleted) {
          recordClosed(t.title, t.completedAt);
        } else {
          activeTaskNorms.add(n);
        }
      }

      try {
        final logs = await listTaskAuditLogs(limit: 400);
        for (final log in logs) {
          final act = (log['action'] ?? '').toString();
          if (act == 'delete_todo' ||
              act == 'delete' ||
              act == 'complete_todo' ||
              act == 'complete') {
            final ts = TimeFormatter.parseFlexibleDate(
              (log['timestamp'] ?? '').toString(),
            );
            recordClosed((log['title'] ?? '').toString(), ts);
          }
        }
      } catch (_) {}

      final eligibleByNorm = <String, List<Map<String, dynamic>>>{};
      for (final r in activeUnlinked) {
        final rId = (r['id'] ?? '').toString();
        final rTitle = (r['title'] ?? '').toString();
        final rNorm = normalizeItemTitle(rTitle);
        if (rId.isEmpty || rNorm.length < 2) continue;
        if (activeTodoNorms.contains(rNorm) || activeTaskNorms.contains(rNorm)) {
          continue;
        }
        final closedAt = latestClosedAtByNorm[rNorm];
        if (closedAt == null) continue;

        final rDue = _parseRepairDueDate(r['due_date']?.toString());
        if (rDue == null || rDue.isAfter(refNow) || rDue.isAfter(closedAt)) {
          continue;
        }
        final rCreated = TimeFormatter.parseFlexibleDate(
          (r['created_at'] ?? '').toString(),
        );
        if (rCreated != null && rCreated.isAfter(closedAt)) {
          continue;
        }
        eligibleByNorm.putIfAbsent(rNorm, () => []).add(r);
      }

      // Only repair unambiguous single orphans per normalized title.
      for (final entry in eligibleByNorm.entries) {
        if (entry.value.length != 1) continue;
        final r = entry.value.first;
        final rId = (r['id'] ?? '').toString();
        final rTitle = (r['title'] ?? '').toString();
        await updateReminder(
          rId,
          isCompleted: true,
          caller: 'runOneTimeLegacyReminderRepair',
        );
        repaired.add({'id': rId, 'title': rTitle});
      }
    }

    if (inMemoryOnly) {
      _memLegacyReminderRepairDone = true;
    } else {
      final db = await _database();
      await db.insert(
        'meta_flags',
        {'key': _flagLegacyReminderRepairV10, 'value': '1'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    return repaired;
  }

  /// Restores a previously deleted reminder snapshot verbatim (including ID,
  /// `linked_item_id`, and `linked_item_type`) and removes its tombstone.
  Future<bool> restoreReminder(
    Map<String, dynamic> snapshot, {
    String caller = 'undo',
  }) async {
    await initializeAndSeed();
    final id = (snapshot['id'] ?? '').toString().trim();
    final title = (snapshot['title'] ?? '').toString().trim();
    if (id.isEmpty || title.isEmpty) return false;
    final due = (snapshot['due_date'] ?? 'Upcoming').toString();
    final isCompleted =
        snapshot['is_completed'] == true || snapshot['is_completed'] == 1;
    final createdAt = (snapshot['created_at'] ?? _now().toIso8601String())
        .toString();
    final linkedItemId =
        (snapshot['linked_item_id']?.toString().trim().isNotEmpty ?? false)
            ? snapshot['linked_item_id'].toString().trim()
            : null;
    final linkedItemType = (linkedItemId != null &&
            (snapshot['linked_item_type']?.toString().trim().isNotEmpty ?? false))
        ? snapshot['linked_item_type'].toString().trim()
        : null;

    await removeTombstone(id);

    if (inMemoryOnly) {
      _memReminders.removeWhere((r) => r['id'] == id);
      _memReminders.insert(0, {
        'id': id,
        'title': title,
        'due_date': due,
        'is_completed': isCompleted,
        'created_at': createdAt,
        'linked_item_id': linkedItemId,
        'linked_item_type': linkedItemType,
      });
    } else {
      final db = await _database();
      await db.insert(
        'reminders',
        {
          'id': id,
          'title': title,
          'due_date': due,
          'is_completed': isCompleted ? 1 : 0,
          'created_at': createdAt,
          'linked_item_id': linkedItemId,
          'linked_item_type': linkedItemType,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await _recordTaskAudit(
      taskId: id,
      title: title,
      action: 'restore_reminder',
      caller: caller,
    );
    return true;
  }

  Future<void> removeTombstone(String id) async {
    final clean = id.trim();
    if (clean.isEmpty) return;
    _memTombstones.remove(clean);
    if (inMemoryOnly) return;
    try {
      final db = await _database();
      await db.delete(
        'reminder_tombstones',
        where: 'id = ?',
        whereArgs: [clean],
      );
    } catch (_) {}
  }

  Future<bool> deleteReminder(String reminderId, {String caller = 'user'}) async {
    String title = reminderId;
    if (inMemoryOnly) {
      for (final r in _memReminders) {
        if (r['id'] == reminderId) {
          title = (r['title'] ?? reminderId).toString();
          break;
        }
      }
      final before = _memReminders.length;
      _memReminders.removeWhere((r) => r['id'] == reminderId);
      await recordTombstone(reminderId, kind: 'reminder');
      if (_memReminders.length < before) {
        await _recordTaskAudit(
          taskId: reminderId,
          title: title,
          action: 'delete_reminder',
          caller: caller,
          reason: 'deleted',
        );
      }
      return _memReminders.length < before;
    }
    final db = await _database();
    try {
      final rows = await db.query('reminders', where: 'id = ?', whereArgs: [reminderId], limit: 1);
      if (rows.isNotEmpty) title = (rows.first['title'] ?? reminderId).toString();
    } catch (_) {}
    final count = await db.delete('reminders', where: 'id = ?', whereArgs: [reminderId]);
    await recordTombstone(reminderId, kind: 'reminder');
    if (count > 0) {
      await _recordTaskAudit(
        taskId: reminderId,
        title: title,
        action: 'delete_reminder',
        caller: caller,
        reason: 'deleted',
      );
    }
    return count > 0;
  }

  // ------------------------------------------------------------------
  // CONVERSATIONS & MESSAGES
  // ------------------------------------------------------------------
  static String plainTextPreview(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    text = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' [code] ');
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]+\)'),
      (m) => m.group(1) ?? '',
    );
    text = text
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .replaceAll(RegExp(r'^[\-\*\•]\s+', multiLine: true), '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll('`', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return text;
  }

  static String plainTextTitle(String raw, {int maxChars = 42}) {
    final clean = plainTextPreview(raw);
    if (clean.isEmpty) return 'New Chat';
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars).trimRight()}...';
  }

  /// Removes ONLY empty conversations (0 message rows). Never deletes real history.
  Future<int> pruneEmptyConversations() async {
    if (inMemoryOnly) {
      final nonEmptyIds = _memMessages
          .map((m) => (m['conversation_id'] ?? '').toString())
          .toSet();
      final before = _memConversations.length;
      _memConversations.removeWhere((c) {
        final id = (c['id'] ?? '').toString();
        final cnt = (c['message_count'] as int? ?? 0);
        return cnt == 0 && !nonEmptyIds.contains(id);
      });
      return before - _memConversations.length;
    }
    final db = await _database();
    return db.delete(
      'conversations',
      where:
          'id NOT IN (SELECT DISTINCT conversation_id FROM messages)',
    );
  }

  Future<List<ConversationSummary>> listConversations() async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      return _memConversations
          .map((c) => ConversationSummary(
                id: c['id'] as String,
                title: plainTextTitle((c['title'] ?? '').toString()),
                lastMessage: c['last_message'] != null
                    ? plainTextPreview((c['last_message'] ?? '').toString())
                    : null,
                lastUserMessage: c['last_user_message'] != null
                    ? plainTextPreview((c['last_user_message'] ?? '').toString())
                    : null,
                lastAssistantMessage: c['last_assistant_message'] != null
                    ? plainTextPreview(
                        (c['last_assistant_message'] ?? '').toString())
                    : null,
                messageCount: c['message_count'] as int? ?? 0,
                createdAt: DateTime.parse(c['created_at'] as String),
                updatedAt: DateTime.parse(c['updated_at'] as String),
              ))
          .toList();
    }
    final db = await _database();
    final rows = await db.query('conversations', orderBy: 'updated_at DESC');
    return rows
        .map((r) => ConversationSummary(
              id: r['id'] as String,
              title: plainTextTitle((r['title'] as String?) ?? 'New Chat'),
              lastMessage: r['last_message'] != null
                  ? plainTextPreview((r['last_message'] ?? '').toString())
                  : null,
              lastUserMessage: r['last_user_message'] != null
                  ? plainTextPreview((r['last_user_message'] ?? '').toString())
                  : null,
              lastAssistantMessage: r['last_assistant_message'] != null
                  ? plainTextPreview(
                      (r['last_assistant_message'] ?? '').toString())
                  : null,
              messageCount: (r['message_count'] as int?) ?? 0,
              createdAt: DateTime.tryParse((r['created_at'] as String?) ?? '') ??
                  DateTime.now(),
              updatedAt: DateTime.tryParse((r['updated_at'] as String?) ?? '') ??
                  DateTime.now(),
            ))
        .toList();
  }

  /// Escapes SQLite LIKE wildcards (`\`, `%`, `_`) so user search input is
  /// treated strictly as literal text when paired with `ESCAPE '\'`.
  static String escapeLikePattern(String raw) => raw
      .replaceAll('\\', '\\\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  static String _buildSearchSnippet(String rawContent, String queryLower) {
    final clean = plainTextPreview(rawContent);
    if (clean.isEmpty) return '';
    final idx = clean.toLowerCase().indexOf(queryLower);
    if (idx < 0 || clean.length <= 100) return clean;
    final start = (idx - 28).clamp(0, clean.length);
    final end = (idx + queryLower.length + 52).clamp(start, clean.length);
    final prefix = start > 0 ? '...' : '';
    final suffix = end < clean.length ? '...' : '';
    return '$prefix${clean.substring(start, end).trim()}$suffix';
  }

  /// Searches local message contents across all conversations on-device using
  /// parameterized SQLite `LIKE ... ESCAPE '\'` so `%` and `_` match literally.
  /// Returns `{conversationId: snippet}` for the newest matching message per chat.
  Future<Map<String, String>> searchConversationMessages(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const {};
    await initializeAndSeed();
    final qLow = trimmed.toLowerCase();
    final results = <String, String>{};

    if (inMemoryOnly) {
      final sorted = List<Map<String, dynamic>>.from(_memMessages)
        ..sort((a, b) => (b['timestamp'] ?? '')
            .toString()
            .compareTo((a['timestamp'] ?? '').toString()));
      for (final m in sorted) {
        final convId = (m['conversation_id'] ?? '').toString();
        if (convId.isEmpty || results.containsKey(convId)) continue;
        final content = (m['content'] ?? '').toString();
        if (content.toLowerCase().contains(qLow)) {
          results[convId] = _buildSearchSnippet(content, qLow);
        }
      }
      return results;
    }

    final pattern = '%${escapeLikePattern(qLow)}%';
    final rows = await _runWithDb(
      (db) => db.rawQuery(
        "SELECT conversation_id, content FROM messages "
        "WHERE LOWER(content) LIKE ? ESCAPE '\\' "
        "ORDER BY timestamp DESC",
        [pattern],
      ),
    );
    for (final row in rows) {
      final convId = (row['conversation_id'] ?? '').toString();
      if (convId.isEmpty || results.containsKey(convId)) continue;
      final content = (row['content'] ?? '').toString();
      results[convId] = _buildSearchSnippet(content, qLow);
    }
    return results;
  }

  Future<ConversationSummary> createConversation({String title = 'New Chat'}) async {
    await initializeAndSeed();
    final id = 'conv_${_uuid.v4().substring(0, 10)}';
    final now = DateTime.now();
    final nowIso = now.toIso8601String();

    if (inMemoryOnly) {
      _memConversations.insert(0, {
        'id': id,
        'title': title,
        'last_message': null,
        'message_count': 0,
        'created_at': nowIso,
        'updated_at': nowIso,
      });
      return ConversationSummary(
        id: id,
        title: title,
        messageCount: 0,
        createdAt: now,
        updatedAt: now,
      );
    }

    final db = await _database();
    await db.insert('conversations', {
      'id': id,
      'title': title,
      'last_message': null,
      'message_count': 0,
      'created_at': nowIso,
      'updated_at': nowIso,
    });
    return ConversationSummary(
      id: id,
      title: title,
      messageCount: 0,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<String> ensureConversation(String? conversationId, {String title = 'New Chat'}) async {
    await initializeAndSeed();
    if (conversationId != null && conversationId.isNotEmpty) {
      if (inMemoryOnly) {
        if (_memConversations.any((c) => c['id'] == conversationId)) {
          return conversationId;
        }
      } else {
        final db = await _database();
        final rows = await db.query(
          'conversations',
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [conversationId],
          limit: 1,
        );
        if (rows.isNotEmpty) return conversationId;
      }
    }
    final created = await createConversation(title: title);
    return created.id;
  }

  Future<List<ChatMessage>> getConversationMessages(String conversationId) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      return _memMessages
          .where((m) => m['conversation_id'] == conversationId)
          .map(_messageFromRow)
          .toList();
    }
    final db = await _database();
    final rows = await db.query(
      'messages',
      where: 'conversation_id = ?',
      whereArgs: [conversationId],
      orderBy: 'timestamp ASC',
    );
    return rows.map(_messageFromRow).toList();
  }

  ChatMessage _messageFromRow(Map<String, dynamic> r) {
    final toolJson = r['tool_calls_json'] as String?;
    final confJson = r['confirmation_json'] as String?;
    final actionRaw = r['action_json'] as String?;
    Map<String, dynamic>? actionMap;
    if (actionRaw != null && actionRaw.isNotEmpty) {
      try {
        actionMap = Map<String, dynamic>.from(jsonDecode(actionRaw) as Map);
      } catch (_) {}
    }
    return ChatMessage(
      id: r['id'] as String,
      text: r['content'] as String,
      isUser: (r['is_user'] as int? ?? 0) == 1,
      isVoice: (r['is_voice'] as int? ?? 0) == 1,
      timestamp:
          DateTime.tryParse((r['timestamp'] as String?) ?? '') ?? DateTime.now(),
      toolCalls: toolJson != null && toolJson.isNotEmpty
          ? List<String>.from(jsonDecode(toolJson) as List)
          : null,
      confirmation: confJson != null && confJson.isNotEmpty
          ? ActionConfirmation.fromJson(
              Map<String, dynamic>.from(jsonDecode(confJson) as Map),
            )
          : null,
      isIncomplete: actionMap?['is_incomplete'] == true,
      incompleteReason: actionMap?['incomplete_reason']?.toString(),
      actionType: actionMap?['action_type']?.toString(),
      actionLabel: actionMap?['action_label']?.toString(),
      secondaryActionType: actionMap?['secondary_action_type']?.toString(),
      secondaryActionLabel: actionMap?['secondary_action_label']?.toString(),
      actionPayload: actionMap?['action_payload'] is Map
          ? Map<String, dynamic>.from(actionMap!['action_payload'] as Map)
          : null,
    );
  }

  Future<void> addMessage({
    required String conversationId,
    required ChatMessage message,
  }) async {
    await initializeAndSeed();
    final nowIso = message.timestamp.toIso8601String();
    final toolJson =
        message.toolCalls != null ? jsonEncode(message.toolCalls) : null;
    final confJson =
        message.confirmation != null ? jsonEncode(message.confirmation!.toJson()) : null;
    final hasAction = message.actionType != null ||
        message.secondaryActionType != null ||
        message.actionPayload != null ||
        message.isIncomplete ||
        message.incompleteReason != null;
    final actionJson = hasAction
        ? jsonEncode({
            if (message.isIncomplete) 'is_incomplete': true,
            if (message.incompleteReason != null)
              'incomplete_reason': message.incompleteReason,
            if (message.actionType != null) 'action_type': message.actionType,
            if (message.actionLabel != null) 'action_label': message.actionLabel,
            if (message.secondaryActionType != null)
              'secondary_action_type': message.secondaryActionType,
            if (message.secondaryActionLabel != null)
              'secondary_action_label': message.secondaryActionLabel,
            if (message.actionPayload != null)
              'action_payload': message.actionPayload,
          })
        : null;

    if (inMemoryOnly) {
      _memMessages.add({
        'id': message.id,
        'conversation_id': conversationId,
        'is_user': message.isUser ? 1 : 0,
        'content': message.text,
        'tool_calls_json': toolJson,
        'confirmation_json': confJson,
        'action_json': actionJson,
        'is_voice': message.isVoice ? 1 : 0,
        'timestamp': nowIso,
      });
      final idx = _memConversations.indexWhere((c) => c['id'] == conversationId);
      if (idx != -1) {
        final c = _memConversations[idx];
        final prevCount = (c['message_count'] as int? ?? 0);
        c['last_message'] = plainTextPreview(message.text);
        if (message.isUser) {
          c['last_user_message'] = plainTextPreview(message.text);
          c['last_assistant_message'] = '';
        } else if (message.id != 'welcome_1') {
          c['last_assistant_message'] = plainTextPreview(message.text);
        }
        c['message_count'] = prevCount + 1;
        c['updated_at'] = nowIso;
        if (message.isUser && (prevCount == 0 || c['title'] == 'New Chat')) {
          c['title'] = plainTextTitle(message.text);
        }
      }
      return;
    }

    final db = await _database();
      await db.insert(
        'messages',
        {
          'id': message.id,
          'conversation_id': conversationId,
          'is_user': message.isUser ? 1 : 0,
          'content': message.text,
          'tool_calls_json': toolJson,
          'confirmation_json': confJson,
          'action_json': actionJson,
          'is_voice': message.isVoice ? 1 : 0,
          'timestamp': nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

    final convRows = await db.query(
      'conversations',
      where: 'id = ?',
      whereArgs: [conversationId],
      limit: 1,
    );
    if (convRows.isNotEmpty) {
      final conv = convRows.first;
      final prevCount = (conv['message_count'] as int?) ?? 0;
      String nextTitle = (conv['title'] as String?) ?? 'New Chat';
      if (message.isUser && (prevCount == 0 || nextTitle == 'New Chat')) {
        nextTitle = plainTextTitle(message.text);
      }
      final updateFields = <String, Object?>{
        'title': nextTitle,
        'last_message': plainTextPreview(message.text),
        'message_count': prevCount + 1,
        'updated_at': nowIso,
      };
      if (message.isUser) {
        updateFields['last_user_message'] = plainTextPreview(message.text);
        updateFields['last_assistant_message'] = '';
      } else if (message.id != 'welcome_1') {
        updateFields['last_assistant_message'] = plainTextPreview(message.text);
      }
      await db.update(
        'conversations',
        updateFields,
        where: 'id = ?',
        whereArgs: [conversationId],
      );
    }
  }

  Future<void> _syncConversationMetadata(String conversationId) async {
    final remaining = await getConversationMessages(conversationId);
    if (remaining.isEmpty) {
      await deleteConversation(conversationId);
      return;
    }
    String lastUser = '';
    String lastAssistant = '';
    String firstUser = '';
    for (final m in remaining) {
      if (m.isUser) {
        if (firstUser.isEmpty) firstUser = m.text;
        lastUser = plainTextPreview(m.text);
        lastAssistant = '';
      } else if (m.id != 'welcome_1') {
        lastAssistant = plainTextPreview(m.text);
      }
    }
    final lastMsg = plainTextPreview(remaining.last.text);
    final updatedIso = remaining.last.timestamp.toIso8601String();
    final title = firstUser.isNotEmpty ? plainTextTitle(firstUser) : 'New Chat';

    if (inMemoryOnly) {
      final idx = _memConversations.indexWhere((c) => c['id'] == conversationId);
      if (idx != -1) {
        _memConversations[idx]['title'] = title;
        _memConversations[idx]['last_message'] = lastMsg;
        _memConversations[idx]['last_user_message'] = lastUser;
        _memConversations[idx]['last_assistant_message'] = lastAssistant;
        _memConversations[idx]['message_count'] = remaining.length;
        _memConversations[idx]['updated_at'] = updatedIso;
      }
      return;
    }
    final db = await _database();
    await db.update(
      'conversations',
      {
        'title': title,
        'last_message': lastMsg,
        'last_user_message': lastUser,
        'last_assistant_message': lastAssistant,
        'message_count': remaining.length,
        'updated_at': updatedIso,
      },
      where: 'id = ?',
      whereArgs: [conversationId],
    );
  }

  Future<void> deleteMessage({
    required String conversationId,
    required String messageId,
  }) =>
      deleteMessagesByIds(conversationId: conversationId, messageIds: [messageId]);

  Future<void> deleteMessagesByIds({
    required String conversationId,
    required List<String> messageIds,
  }) async {
    if (messageIds.isEmpty) return;
    await initializeAndSeed();
    if (inMemoryOnly) {
      final idSet = messageIds.toSet();
      _memMessages.removeWhere((m) =>
          m['conversation_id'] == conversationId &&
          idSet.contains((m['id'] ?? '').toString()));
    } else {
      final db = await _database();
      final placeholders = List.filled(messageIds.length, '?').join(',');
      await db.delete(
        'messages',
        where: 'conversation_id = ? AND id IN ($placeholders)',
        whereArgs: [conversationId, ...messageIds],
      );
    }
    await _syncConversationMetadata(conversationId);
  }

  /// Appends a system/assistant message (such as a fired reminder record) into
  /// the active conversation so it appears directly in Chat when opened.
  Future<String> appendSystemChatMessage({
    required String text,
    String? preferredConversationId,
  }) async {
    await initializeAndSeed();
    String? convId = preferredConversationId;
    if ((convId == null || convId.isEmpty) && !inMemoryOnly) {
      try {
        final prefs = await SharedPreferences.getInstance();
        convId = prefs.getString('iky_active_conversation_id');
      } catch (_) {}
    }
    if ((convId == null || convId.isEmpty)) {
      final existing = await listConversations();
      if (existing.isNotEmpty) {
        convId = existing.first.id;
      }
    }
    final ensuredId = await ensureConversation(convId);
    if (!inMemoryOnly) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('iky_active_conversation_id', ensuredId);
      } catch (_) {}
    }
    final msg = ChatMessage(
      id: 'rem_msg_${_uuid.v4().substring(0, 10)}',
      text: text,
      isUser: false,
      timestamp: DateTime.now(),
    );
    await addMessage(conversationId: ensuredId, message: msg);
    return ensuredId;
  }

  Future<void> updateMessageConfirmation(
      String messageId, ActionConfirmation confirmation) async {
    final confJson = jsonEncode(confirmation.toJson());
    if (inMemoryOnly) {
      final idx = _memMessages.indexWhere((m) => m['id'] == messageId);
      if (idx != -1) _memMessages[idx]['confirmation_json'] = confJson;
      return;
    }
    final db = await _database();
    await db.update(
      'messages',
      {'confirmation_json': confJson},
      where: 'id = ?',
      whereArgs: [messageId],
    );
  }

  Future<bool> deleteConversation(String conversationId) async {
    if (inMemoryOnly) {
      _memMessages.removeWhere((m) => m['conversation_id'] == conversationId);
      final before = _memConversations.length;
      _memConversations.removeWhere((c) => c['id'] == conversationId);
      return _memConversations.length < before;
    }
    final db = await _database();
    await db.delete('messages', where: 'conversation_id = ?', whereArgs: [conversationId]);
    final deleted =
        await db.delete('conversations', where: 'id = ?', whereArgs: [conversationId]);
    return deleted > 0;
  }

  // ------------------------------------------------------------------
  // ROLLING SUMMARY & LONG-TERM USER MEMORIES
  // ------------------------------------------------------------------
  Future<String> getConversationSummary(String conversationId) async {
    if (conversationId.trim().isEmpty) return '';
    await initializeAndSeed();
    if (inMemoryOnly) {
      for (final c in _memConversations) {
        if (c['id'] == conversationId) {
          return (c['rolling_summary'] ?? '').toString();
        }
      }
      return '';
    }
    final db = await _database();
    final rows = await db.query(
      'conversations',
      columns: ['rolling_summary'],
      where: 'id = ?',
      whereArgs: [conversationId],
      limit: 1,
    );
    if (rows.isEmpty) return '';
    return (rows.first['rolling_summary'] ?? '').toString();
  }

  Future<void> saveConversationSummary(
    String conversationId,
    String summary,
  ) async {
    if (conversationId.trim().isEmpty) return;
    final clean = summary.trim();
    await initializeAndSeed();
    if (inMemoryOnly) {
      final idx = _memConversations.indexWhere((c) => c['id'] == conversationId);
      if (idx != -1) _memConversations[idx]['rolling_summary'] = clean;
      return;
    }
    final db = await _database();
    await db.update(
      'conversations',
      {'rolling_summary': clean},
      where: 'id = ?',
      whereArgs: [conversationId],
    );
  }

  static Set<String> _tokensFor(String raw) {
    const stop = {
      'the',
      'and',
      'for',
      'are',
      'that',
      'this',
      'with',
      'have',
      'from',
      'you',
      'your',
      'what',
      'when',
      'where',
      'about',
      'remember',
      'prefer',
      'like',
      'user',
    };
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 3 && !stop.contains(w))
        .toSet();
  }

  static double _tokenSimilarity(String a, String b) {
    final ta = _tokensFor(a);
    final tb = _tokensFor(b);
    if (ta.isEmpty || tb.isEmpty) {
      return a.trim().toLowerCase() == b.trim().toLowerCase() ? 1.0 : 0.0;
    }
    final inter = ta.intersection(tb).length;
    final union = ta.union(tb).length;
    return union == 0 ? 0.0 : inter / union;
  }

  Future<MemoryItem?> upsertMemory({
    required String text,
    String category = MemoryCategory.fact,
    String source = 'explicit',
    bool pinned = false,
    String? updateId,
    String? explicitKey,
  }) async {
    await initializeAndSeed();
    final cleanText = text.trim();
    if (cleanText.isEmpty) return null;
    final normCat = MemoryCategory.normalize(category);
    final now = DateTime.now();

    final existing = await listMemoryItems();
    MemoryItem? match;
    if (updateId != null && updateId.trim().isNotEmpty) {
      for (final m in existing) {
        if (m.id == updateId.trim()) {
          match = m;
          break;
        }
      }
    }
    if (match == null && explicitKey != null && explicitKey.trim().isNotEmpty) {
      final normKey = explicitKey.trim().toLowerCase().replaceAll(' ', '_');
      for (final m in existing) {
        if (m.id == normKey) {
          match = m;
          break;
        }
      }
    }
    if (match == null) {
      for (final m in existing) {
        if (m.text.toLowerCase() == cleanText.toLowerCase() ||
            (_tokenSimilarity(m.text, cleanText) >= 0.65 &&
                (m.category == normCat || source == 'auto'))) {
          match = m;
          break;
        }
      }
    }

    final item = match != null
        ? match.copyWith(
            text: cleanText,
            category: normCat,
            lastUsedAt: now,
            source: source == 'explicit' ? 'explicit' : match.source,
            pinned: pinned || match.pinned,
          )
        : MemoryItem(
            id: (explicitKey != null && explicitKey.trim().isNotEmpty)
                ? explicitKey.trim().toLowerCase().replaceAll(' ', '_')
                : 'mem_${_uuid.v4().substring(0, 8)}',
            text: cleanText,
            category: normCat,
            createdAt: now,
            lastUsedAt: now,
            source: source,
            pinned: pinned,
          );

    final row = item.toMap();
    if (inMemoryOnly) {
      _memMemories[item.id] = row;
    } else {
      final db = await _database();
      await db.insert('memories', row, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    return item;
  }

  Future<Map<String, dynamic>> setMemory(
    String key,
    String value, {
    String category = 'preference',
    String source = 'explicit',
  }) async {
    final cleanVal = value.trim();
    final cleanKey = key.trim().toLowerCase().replaceAll(' ', '_');
    if (cleanKey.isEmpty || cleanVal.isEmpty) {
      return {'status': 'error', 'message': 'Key and value are required.'};
    }
    final saved = await upsertMemory(
      text: cleanVal,
      category: category,
      source: source,
      explicitKey: cleanKey,
    );
    if (saved == null) {
      return {'status': 'error', 'message': 'Could not save memory.'};
    }
    return {'status': 'saved', ...saved.toMap()};
  }

  Future<List<MemoryItem>> listMemoryItems() async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      final items = _memMemories.values.map(MemoryItem.fromMap).toList();
      items.sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.lastUsedAt.compareTo(a.lastUsedAt);
      });
      return items;
    }
    final db = await _database();
    final rows = await db.query(
      'memories',
      orderBy: 'pinned DESC, updated_at DESC',
    );
    return rows.map(MemoryItem.fromMap).toList();
  }

  Future<List<Map<String, dynamic>>> getAllMemories() async {
    final items = await listMemoryItems();
    return items.map((m) => m.toMap()).toList();
  }

  Future<MemoryItem?> getMemoryById(String id) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    if (inMemoryOnly) {
      final r = _memMemories[cleanId];
      return r == null ? null : MemoryItem.fromMap(r);
    }
    final db = await _database();
    final rows = await db.query(
      'memories',
      where: 'key = ?',
      whereArgs: [cleanId],
      limit: 1,
    );
    return rows.isEmpty ? null : MemoryItem.fromMap(rows.first);
  }

  Future<bool> updateMemoryItem({
    required String id,
    String? text,
    String? category,
    bool? pinned,
  }) async {
    final existing = await getMemoryById(id);
    if (existing == null) return false;
    final updated = existing.copyWith(
      text: text?.trim().isNotEmpty == true ? text!.trim() : existing.text,
      category: category != null
          ? MemoryCategory.normalize(category)
          : existing.category,
      pinned: pinned ?? existing.pinned,
      lastUsedAt: DateTime.now(),
    );
    final row = updated.toMap();
    if (inMemoryOnly) {
      _memMemories[updated.id] = row;
      return true;
    }
    final db = await _database();
    final count = await db.update(
      'memories',
      row,
      where: 'key = ?',
      whereArgs: [updated.id],
    );
    return count > 0;
  }

  Future<bool> deleteMemory(String idOrKey) async {
    final clean = idOrKey.trim();
    if (clean.isEmpty) return false;
    if (inMemoryOnly) {
      if (_memMemories.remove(clean) != null) return true;
      final norm = clean.toLowerCase().replaceAll(' ', '_');
      return _memMemories.remove(norm) != null;
    }
    final db = await _database();
    var count = await db.delete('memories', where: 'key = ?', whereArgs: [clean]);
    if (count == 0) {
      final norm = clean.toLowerCase().replaceAll(' ', '_');
      count = await db.delete('memories', where: 'key = ?', whereArgs: [norm]);
    }
    return count > 0;
  }

  Future<List<MemoryItem>> forgetMatchingMemories(String query) async {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) return const [];
    final all = await listMemoryItems();
    final qTokens = _tokensFor(clean);
    final matched = <MemoryItem>[];
    for (final m in all) {
      final textLow = m.text.toLowerCase();
      final mTokens = _tokensFor(textLow);
      final hit = m.id.toLowerCase() == clean ||
          textLow.contains(clean) ||
          (qTokens.isNotEmpty && qTokens.intersection(mTokens).isNotEmpty);
      if (hit) {
        final removed = await deleteMemory(m.id);
        if (removed) matched.add(m);
      }
    }
    return matched;
  }

  Future<void> forgetAllMemories() async {
    _memMemories.clear();
    if (inMemoryOnly) return;
    final db = await _database();
    await db.delete('memories');
  }

  /// Scores stored memories by pinned state, exact + stem token overlap,
  /// category intent match, and recency. Updates `last_used_at` only on items
  /// that actually matched the query so unrelated items keep honest recency.
  Future<List<MemoryItem>> retrieveRelevantMemories(
    String query, {
    int limit = 10,
  }) async {
    final all = await listMemoryItems();
    if (all.isEmpty) return const [];
    final qTokens = _tokensFor(query);
    final qLow = query.trim().toLowerCase();

    final boostedCategories = <String>{};
    if (RegExp(r'\b(prefer|preference|like|always|never|style|format|tone)\b')
        .hasMatch(qLow)) {
      boostedCategories.add('preference');
    }
    if (RegExp(r'\b(routine|morning|evening|night|daily|weekly|habit|schedule)\b')
        .hasMatch(qLow)) {
      boostedCategories.add('routine');
    }
    if (RegExp(r'\b(goal|exam|study|project|deadline|target|plan|finish)\b')
        .hasMatch(qLow)) {
      boostedCategories.add('goal');
    }
    if (RegExp(r'\b(who|person|friend|mom|dad|sister|brother|boss|team|email|call)\b')
        .hasMatch(qLow)) {
      boostedCategories.add('person');
    }

    final scored = <({MemoryItem item, double score, bool matched})>[];
    for (final m in all) {
      double score = 0;
      if (m.pinned) score += 100;
      final mTokens = _tokensFor('${m.text} ${m.category}');
      final exactOverlap = qTokens.intersection(mTokens).length;
      score += exactOverlap * 15;

      // Lightweight 4-char prefix stem matching for plurals & inflections.
      int stemMatches = 0;
      if (qTokens.isNotEmpty) {
        for (final qt in qTokens) {
          if (qt.length < 4 || mTokens.contains(qt)) continue;
          final stem = qt.substring(0, 4);
          if (mTokens.any((mt) => mt.length >= 4 && mt.startsWith(stem))) {
            stemMatches++;
          }
        }
        score += stemMatches * 8;
      }

      final substrMatch =
          qLow.length >= 4 && m.text.toLowerCase().contains(qLow);
      if (substrMatch) score += 20;

      final catBoost = boostedCategories.contains(m.category.toLowerCase());
      if (catBoost) score += 12;

      // Recency boost up to 10 points (decay over 30 days)
      final ageHours =
          DateTime.now().difference(m.lastUsedAt).inHours.clamp(0, 720);
      score += (720 - ageHours) / 72.0;

      final matched =
          exactOverlap > 0 || stemMatches > 0 || substrMatch || catBoost;
      scored.add((item: m, score: score, matched: matched));
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final top = scored.take(limit).toList();
    final selected = top.map((e) => e.item).toList();
    final nowIso = DateTime.now().toIso8601String();
    final toTouch = qLow.isEmpty
        ? const <MemoryItem>[]
        : top.where((e) => e.matched).map((e) => e.item).toList();
    for (final m in toTouch) {
      if (inMemoryOnly) {
        final cur = _memMemories[m.id];
        if (cur != null) {
          cur['last_used_at'] = nowIso;
          cur['updated_at'] = nowIso;
        }
      } else {
        try {
          final db = await _database();
          await db.update(
            'memories',
            {'last_used_at': nowIso, 'updated_at': nowIso},
            where: 'key = ?',
            whereArgs: [m.id],
          );
        } catch (_) {}
      }
    }
    return selected;
  }

  Future<String> formatMemoriesForPrompt({String query = ''}) async {
    final mems = await retrieveRelevantMemories(query, limit: 10);
    if (mems.isEmpty) return '';
    final lines = [
      'SAVED USER CONTEXT (use naturally when relevant; never recite unprompted):'
    ];
    for (final m in mems) {
      lines.add('- [${m.category}] ${m.text}');
    }
    return lines.join('\n');
  }

  // ------------------------------------------------------------------
  // PROCESSED EMAIL IDS (DEDUPLICATION)
  // ------------------------------------------------------------------
  Future<bool> isEmailProcessed(String messageId) async {
    if (messageId.isEmpty) return true;
    if (inMemoryOnly) return _memProcessedEmails.contains(messageId);
    final db = await _database();
    final rows = await db.query(
      'processed_emails',
      columns: ['message_id'],
      where: 'message_id = ?',
      whereArgs: [messageId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> markEmailProcessed(
    String messageId, {
    String sender = '',
    String subject = '',
  }) async {
    if (messageId.isEmpty) return;
    if (inMemoryOnly) {
      _memProcessedEmails.add(messageId);
      return;
    }
    final db = await _database();
    await db.insert(
      'processed_emails',
      {
        'message_id': messageId,
        'processed_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  // ------------------------------------------------------------------
  // PENDING SAFETY ACTIONS
  // ------------------------------------------------------------------
  Future<ActionConfirmation> createPendingAction({
    required String actionType,
    required String title,
    required String summary,
    required Map<String, dynamic> payload,
  }) async {
    await initializeAndSeed();
    final actionId = 'act_${_uuid.v4().substring(0, 10)}';
    final conf = ActionConfirmation(
      actionId: actionId,
      actionType: actionType,
      title: title,
      summary: summary,
      payload: payload,
    );
    if (inMemoryOnly) {
      _memPendingActions[actionId] = conf;
      return conf;
    }
    final db = await _database();
    await db.insert('pending_actions', {
      'action_id': actionId,
      'action_type': actionType,
      'title': title,
      'summary': summary,
      'payload_json': jsonEncode(payload),
      'is_confirmed': 0,
      'is_cancelled': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
    return conf;
  }

  Future<ActionConfirmation?> getPendingAction(String actionId) async {
    if (inMemoryOnly) return _memPendingActions[actionId];
    final db = await _database();
    final rows = await db.query(
      'pending_actions',
      where: 'action_id = ?',
      whereArgs: [actionId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return ActionConfirmation(
      actionId: r['action_id'] as String,
      actionType: r['action_type'] as String,
      title: r['title'] as String,
      summary: r['summary'] as String,
      payload: Map<String, dynamic>.from(
        jsonDecode(r['payload_json'] as String) as Map,
      ),
      isConfirmed: (r['is_confirmed'] as int? ?? 0) == 1,
      isCancelled: (r['is_cancelled'] as int? ?? 0) == 1,
    );
  }

  Future<void> markPendingActionResolved(String actionId, bool confirmed) async {
    if (inMemoryOnly) {
      final existing = _memPendingActions[actionId];
      if (existing != null) {
        if (confirmed) existing.isConfirmed = true;
        if (!confirmed) existing.isCancelled = true;
      }
      return;
    }
    final db = await _database();
    await db.update(
      'pending_actions',
      {
        'is_confirmed': confirmed ? 1 : 0,
        'is_cancelled': confirmed ? 0 : 1,
      },
      where: 'action_id = ?',
      whereArgs: [actionId],
    );
  }

  // ------------------------------------------------------------------
  // TRACKED IKY CALENDAR EVENTS
  // ------------------------------------------------------------------
  Future<void> updateMessageActionState(
    String messageId, {
    String? text,
    bool? isIncomplete,
    String? incompleteReason,
    String? actionType,
    String? actionLabel,
    String? secondaryActionType,
    String? secondaryActionLabel,
    Map<String, dynamic>? actionPayload,
  }) async {
    final hasAction = actionType != null ||
        secondaryActionType != null ||
        actionPayload != null ||
        isIncomplete == true ||
        incompleteReason != null;
    final actionJson = hasAction
        ? jsonEncode({
            if (isIncomplete == true) 'is_incomplete': true,
            if (incompleteReason != null)
              'incomplete_reason': incompleteReason,
            if (actionType != null) 'action_type': actionType,
            if (actionLabel != null) 'action_label': actionLabel,
            if (secondaryActionType != null)
              'secondary_action_type': secondaryActionType,
            if (secondaryActionLabel != null)
              'secondary_action_label': secondaryActionLabel,
            if (actionPayload != null) 'action_payload': actionPayload,
          })
        : null;
    if (inMemoryOnly) {
      final idx = _memMessages.indexWhere((m) => m['id'] == messageId);
      if (idx != -1) {
        if (text != null) _memMessages[idx]['content'] = text;
        _memMessages[idx]['action_json'] = actionJson;
      }
      return;
    }
    final db = await _database();
    await db.update(
      'messages',
      {
        if (text != null) 'content': text,
        'action_json': actionJson,
      },
      where: 'id = ?',
      whereArgs: [messageId],
    );
  }

  Future<void> saveTrackedCalendarEvent(Map<String, dynamic> event) async {
    await initializeAndSeed();
    final eventId = (event['event_id'] ?? event['id'] ?? '').toString().trim();
    if (eventId.isEmpty) return;
    final row = <String, dynamic>{
      'event_id': eventId,
      'calendar_id': (event['calendar_id'] ?? '').toString(),
      'calendar_name': (event['calendar_name'] ?? '').toString(),
      'title': (event['title'] ?? 'Untitled Event').toString(),
      'description': (event['description'] ?? '').toString(),
      'location': (event['location'] ?? '').toString(),
      'start_iso': (event['start_iso'] ?? '').toString(),
      'end_iso': (event['end_iso'] ?? '').toString(),
      'all_day': (event['all_day'] == true || event['all_day'] == 1) ? 1 : 0,
      'recurrence': (event['recurrence'] ?? '').toString(),
      'reminder_minutes': (event['reminder_minutes'] as num?)?.toInt() ?? 10,
      'created_at':
          (event['created_at'] ?? DateTime.now().toIso8601String()).toString(),
    };
    if (inMemoryOnly) {
      _memTrackedCalendarEvents[eventId] = row;
      return;
    }
    final db = await _database();
    await db.insert(
      'iky_calendar_events',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, dynamic>?> getTrackedCalendarEvent(String eventId) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      final m = _memTrackedCalendarEvents[eventId];
      return m == null ? null : Map<String, dynamic>.from(m);
    }
    final db = await _database();
    final rows = await db.query(
      'iky_calendar_events',
      where: 'event_id = ?',
      whereArgs: [eventId],
      limit: 1,
    );
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  Future<List<Map<String, dynamic>>> listTrackedCalendarEvents() async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      final list = _memTrackedCalendarEvents.values
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      list.sort((a, b) => (a['start_iso'] ?? '').toString().compareTo((b['start_iso'] ?? '').toString()));
      return list;
    }
    final rows = await _runWithDb(
      (db) => db.query(
        'iky_calendar_events',
        orderBy: 'start_iso ASC',
      ),
    );
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  Future<bool> deleteTrackedCalendarEvent(String eventId) async {
    if (inMemoryOnly) {
      return _memTrackedCalendarEvents.remove(eventId) != null;
    }
    final count = await _runWithDb(
      (db) => db.delete(
        'iky_calendar_events',
        where: 'event_id = ?',
        whereArgs: [eventId],
      ),
    );
    return count > 0;
  }

  // ------------------------------------------------------------------
  // TO-DOS (Real To-do List, separate from scheduled Routines)
  // ------------------------------------------------------------------
  @visibleForTesting
  bool failNextTodoWriteForTest = false;

  Future<List<TodoItem>> listTodos({
    String? bucket,
    bool? done,
    String? query,
  }) async {
    await initializeAndSeed();
    List<TodoItem> items;
    if (inMemoryOnly) {
      items = List<TodoItem>.from(_memTodos)
        ..sort((a, b) {
          if (a.done != b.done) return a.done ? 1 : -1;
          if (a.isHighPriority != b.isHighPriority) {
            return a.isHighPriority ? -1 : 1;
          }
          final aDue = a.dueDate ?? '\uffff';
          final bDue = b.dueDate ?? '\uffff';
          final dueCmp = aDue.compareTo(bDue);
          if (dueCmp != 0) return dueCmp;
          return b.createdAt.compareTo(a.createdAt);
        });
    } else {
      final rows = await _runWithDb(
        (db) => db.query(
          'todos',
          orderBy:
              'done ASC, is_high_priority DESC, due_date IS NULL ASC, due_date ASC, created_at DESC',
        ),
      );
      items = rows.map(TodoItem.fromMap).toList();
    }
    final now = DateTime.now();
    if (done != null) {
      items = items.where((t) => t.done == done).toList();
    }
    if (bucket != null && bucket.trim().isNotEmpty) {
      final b = bucket.trim().toLowerCase();
      items = items.where((t) => t.bucket(now) == b).toList();
    }
    if (query != null && query.trim().isNotEmpty) {
      final q = query.trim().toLowerCase();
      items = items
          .where((t) =>
              t.title.toLowerCase().contains(q) ||
              (t.notes ?? '').toLowerCase().contains(q))
          .toList();
    }
    return items;
  }

  Future<TodoItem?> getTodo(String id) async {
    await initializeAndSeed();
    if (inMemoryOnly) {
      for (final t in _memTodos) {
        if (t.id == id) return t;
      }
      return null;
    }
    final db = await _database();
    final rows = await db.query(
      'todos',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : TodoItem.fromMap(rows.first);
  }

  Future<TodoItem?> createTodo({
    required String title,
    String? notes,
    String? dueDate,
    String? dueTime,
    bool reminderEnabled = false,
    String? reminderTime,
    bool addToCalendar = false,
    String? calendarId,
    String? calendarEventId,
    bool isHighPriority = false,
    String caller = 'user',
  }) async {
    await initializeAndSeed();
    if (failNextTodoWriteForTest) {
      failNextTodoWriteForTest = false;
      return null;
    }
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return null;
    final id = 'todo_${_uuid.v4().substring(0, 8)}';
    final item = TodoItem(
      id: id,
      title: cleanTitle,
      notes: (notes?.trim().isNotEmpty ?? false) ? notes!.trim() : null,
      dueDate: (dueDate?.trim().isNotEmpty ?? false) ? dueDate!.trim() : null,
      dueTime: (dueTime?.trim().isNotEmpty ?? false) ? dueTime!.trim() : null,
      done: false,
      createdAt: _now(),
      reminderEnabled: reminderEnabled,
      reminderTime: (reminderTime?.trim().isNotEmpty ?? false)
          ? reminderTime!.trim()
          : null,
      addToCalendar: addToCalendar,
      calendarId: calendarId,
      calendarEventId: calendarEventId,
      isHighPriority: isHighPriority,
    );

    if (inMemoryOnly) {
      _memTodos.insert(0, item);
      await _recordTaskAudit(
        taskId: id,
        title: cleanTitle,
        action: 'create_todo',
        caller: caller,
        reason: 'due=${item.dueDate ?? "none"}',
      );
      return await getTodo(id);
    }

    final db = await _database();
    await db.insert('todos', item.toMap());
    await _recordTaskAudit(
      taskId: id,
      title: cleanTitle,
      action: 'create_todo',
      caller: caller,
      reason: 'due=${item.dueDate ?? "none"}',
    );
    return await getTodo(id);
  }

  Future<TodoItem?> updateTodo(
    String id, {
    String? title,
    String? notes,
    bool clearNotes = false,
    String? dueDate,
    bool clearDueDate = false,
    String? dueTime,
    bool clearDueTime = false,
    bool? done,
    bool? reminderEnabled,
    String? reminderTime,
    bool clearReminderTime = false,
    bool? addToCalendar,
    String? calendarId,
    String? calendarEventId,
    bool clearCalendarLink = false,
    bool? isHighPriority,
    String caller = 'user',
  }) async {
    await initializeAndSeed();
    if (failNextTodoWriteForTest) {
      failNextTodoWriteForTest = false;
      return null;
    }
    final existing = await getTodo(id);
    if (existing == null) return null;
    final nextDone = done ?? existing.done;
    final nextCompletedAt = done == null
        ? existing.completedAt
        : (done ? (existing.completedAt ?? _now()) : null);
    final updated = existing.copyWith(
      title: (title != null && title.trim().isNotEmpty) ? title.trim() : null,
      notes: notes,
      clearNotes: clearNotes,
      dueDate: dueDate,
      clearDueDate: clearDueDate,
      dueTime: dueTime,
      clearDueTime: clearDueTime,
      done: nextDone,
      completedAt: nextCompletedAt,
      clearCompletedAt: done == false,
      reminderEnabled: reminderEnabled,
      reminderTime: reminderTime,
      clearReminderTime: clearReminderTime,
      addToCalendar: addToCalendar,
      calendarId: calendarId,
      calendarEventId: calendarEventId,
      clearCalendarLink: clearCalendarLink,
      isHighPriority: isHighPriority,
    );

    if (inMemoryOnly) {
      final idx = _memTodos.indexWhere((t) => t.id == id);
      if (idx != -1) _memTodos[idx] = updated;
      await _recordTaskAudit(
        taskId: id,
        title: updated.title,
        action: done != null
            ? (nextDone ? 'complete_todo' : 'reopen_todo')
            : 'update_todo',
        caller: caller,
      );
      if (done == true) {
        await syncLinkedRemindersForItem(
          id,
          linkedItemType: 'todo',
          deleteRows: false,
          caller: '$caller.linked_reminder',
        );
      }
      return await getTodo(id);
    }

    final db = await _database();
    await db.update('todos', updated.toMap(), where: 'id = ?', whereArgs: [id]);
    await _recordTaskAudit(
      taskId: id,
      title: updated.title,
      action: done != null
          ? (nextDone ? 'complete_todo' : 'reopen_todo')
          : 'update_todo',
      caller: caller,
    );
    if (done == true) {
      await syncLinkedRemindersForItem(
        id,
        linkedItemType: 'todo',
        deleteRows: false,
        caller: '$caller.linked_reminder',
      );
    }
    return await getTodo(id);
  }

  Future<bool> deleteTodo(
    String id, {
    String caller = 'user',
    String? reason,
  }) async {
    await initializeAndSeed();
    if (failNextTodoWriteForTest) {
      failNextTodoWriteForTest = false;
      return false;
    }
    final existing = await getTodo(id);
    if (existing == null) return false;
    if (inMemoryOnly) {
      _memTodos.removeWhere((t) => t.id == id);
    } else {
      final db = await _database();
      await db.delete('todos', where: 'id = ?', whereArgs: [id]);
    }
    await recordTombstone(id, kind: 'todo');
    await syncLinkedRemindersForItem(
      id,
      linkedItemType: 'todo',
      deleteRows: true,
      caller: '$caller.linked_reminder',
    );
    await _recordTaskAudit(
      taskId: id,
      title: existing.title,
      action: 'delete_todo',
      caller: caller,
      reason: reason ?? 'deleted',
    );
    return (await getTodo(id)) == null;
  }

  Future<void> _runV9ReminderTombstoneMigration(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reminder_tombstones (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        deleted_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS fired_occurrences (
        occurrence_id TEXT PRIMARY KEY,
        reminder_id TEXT NOT NULL,
        fire_at_ms INTEGER NOT NULL,
        fired_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> _runV10ReminderLinkMigration(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(reminders)');
    final names = cols.map((c) => (c['name'] ?? '').toString()).toSet();
    if (!names.contains('linked_item_id')) {
      await db.execute('ALTER TABLE reminders ADD COLUMN linked_item_id TEXT');
    }
    if (!names.contains('linked_item_type')) {
      await db.execute('ALTER TABLE reminders ADD COLUMN linked_item_type TEXT');
    }
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_reminders_linked_item
      ON reminders (linked_item_id)
    ''');
  }

  Future<void> recordTombstone(String id, {String kind = 'reminder'}) async {
    final clean = id.trim();
    if (clean.isEmpty) return;
    _memTombstones.add(clean);
    if (inMemoryOnly) return;
    try {
      final db = await _database();
      await db.execute('''
        CREATE TABLE IF NOT EXISTS reminder_tombstones (
          id TEXT PRIMARY KEY,
          kind TEXT NOT NULL,
          deleted_at TEXT NOT NULL
        )
      ''');
      await db.insert(
        'reminder_tombstones',
        {
          'id': clean,
          'kind': kind,
          'deleted_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<bool> isTombstoned(String id) async {
    final clean = id.trim();
    if (clean.isEmpty) return false;
    if (_memTombstones.contains(clean)) return true;
    if (inMemoryOnly) return false;
    try {
      final db = await _database();
      final rows = await db.query(
        'reminder_tombstones',
        where: 'id = ?',
        whereArgs: [clean],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        _memTombstones.add(clean);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Verifies against tombstones and active DB tables (`tasks`, `todos`,
  /// `reminders`) that [itemId] still exists and is active/armed.
  Future<bool> isReminderAllowedToFire(String itemId) async {
    final clean = itemId.trim();
    if (clean.isEmpty) return true;
    if (await isTombstoned(clean)) return false;

    final todo = await getTodo(clean);
    if (todo != null) return !todo.done && todo.reminderEnabled;

    final task = await getTask(clean);
    if (task != null) return task.isActive && !task.isCompleted;

    final rems = await listReminders(includeCompleted: true);
    for (final r in rems) {
      if (r['id'] == clean) {
        final done = r['is_completed'] == 1 || r['is_completed'] == true;
        return !done;
      }
    }
    return false;
  }

  /// Atomically records `(reminderId + scheduledTimestamp)` so an individual
  /// occurrence can never notify twice across AlarmManager / SafetyNet / boot.
  Future<bool> claimOccurrenceIfUnfired(
    String occurrenceId, {
    required String reminderId,
    required int fireAtMs,
  }) async {
    if (_memFiredOccurrences.contains(occurrenceId)) return false;
    if (inMemoryOnly) {
      _memFiredOccurrences.add(occurrenceId);
      return true;
    }
    try {
      final db = await _database();
      await db.execute('''
        CREATE TABLE IF NOT EXISTS fired_occurrences (
          occurrence_id TEXT PRIMARY KEY,
          reminder_id TEXT NOT NULL,
          fire_at_ms INTEGER NOT NULL,
          fired_at TEXT NOT NULL
        )
      ''');
      final existing = await db.query(
        'fired_occurrences',
        where: 'occurrence_id = ?',
        whereArgs: [occurrenceId],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        _memFiredOccurrences.add(occurrenceId);
        return false;
      }
      await db.insert('fired_occurrences', {
        'occurrence_id': occurrenceId,
        'reminder_id': reminderId,
        'fire_at_ms': fireAtMs,
        'fired_at': DateTime.now().toIso8601String(),
      });
      _memFiredOccurrences.add(occurrenceId);
      return true;
    } catch (_) {
      _memFiredOccurrences.add(occurrenceId);
      return true;
    }
  }

  /// Mirrors non-secret profile + onboarding state inside SQLCipher `meta_flags`.
  Future<void> saveProfileSnapshot(Map<String, dynamic> profile) async {
    final encoded = jsonEncode(profile);
    if (inMemoryOnly) {
      memProfileSnapshotOverride = Map<String, dynamic>.from(profile);
      return;
    }
    try {
      final db = await _database();
      await db.execute('''
        CREATE TABLE IF NOT EXISTS meta_flags (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''');
      await db.insert(
        'meta_flags',
        {'key': _flagProfileSnapshot, 'value': encoded},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> loadProfileSnapshot() async {
    if (inMemoryOnly) {
      return memProfileSnapshotOverride != null
          ? Map<String, dynamic>.from(memProfileSnapshotOverride!)
          : null;
    }
    try {
      final db = await _database();
      final rows = await db.query(
        'meta_flags',
        where: 'key = ?',
        whereArgs: [_flagProfileSnapshot],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      final raw = (rows.first['value'] ?? '').toString();
      if (raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  /// Returns true if the encrypted DB already holds user-created records
  /// (tasks, todos, memories, or conversations), indicating a non-fresh install.
  Future<bool> hasSavedUserContent() async {
    if (inMemoryOnly) {
      return _memTasks.isNotEmpty ||
          _memTodos.isNotEmpty ||
          _memMemories.isNotEmpty ||
          _memConversations.isNotEmpty ||
          memProfileSnapshotOverride != null;
    }
    try {
      final db = await _database();
      for (final tbl in const ['tasks', 'todos', 'memories', 'conversations']) {
        final rows = await db.query(tbl, limit: 1);
        if (rows.isNotEmpty) return true;
      }
    } catch (_) {}
    return false;
  }

  Future<Directory?> _resolveBackupsRoot(String dbPath) async {
    try {
      if (backupDirOverride != null) {
        final d = await backupDirOverride!();
        if (!await d.exists()) await d.create(recursive: true);
        return d;
      }
      if (openDatabaseOverride != null) {
        final d = Directory(p.join(p.dirname(dbPath), 'backups'));
        if (!await d.exists()) await d.create(recursive: true);
        return d;
      }
      final support = await getApplicationSupportDirectory();
      final d = Directory(p.join(support.path, 'backups'));
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  Future<File?> _resolveProfileBackupFile() async {
    try {
      if (profileBackupFileOverride != null) {
        return await profileBackupFileOverride!();
      }
      if (openDatabaseOverride != null) return null;
      final support = await getApplicationSupportDirectory();
      final f = File(p.join(support.path, 'iky_profile_backup.json'));
      return await f.exists() ? f : null;
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> _savePreMigrationBackupPair(String dbPath) async {
    final root = await _resolveBackupsRoot(dbPath);
    if (root == null) return null;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final snapDir = Directory(p.join(root.path, 'mig_$stamp'));
    await snapDir.create(recursive: true);

    await _copyFile(dbPath, p.join(snapDir.path, 'iky_bot_encrypted.db'));
    final profileFile = await _resolveProfileBackupFile();
    if (profileFile != null && await _pathExists(profileFile.path)) {
      await _copyFile(
        profileFile.path,
        p.join(snapDir.path, 'iky_profile_backup.json'),
      );
    }

    // Prune older snapshots, retaining only the 2 latest folders.
    try {
      final dirs = root
          .listSync()
          .whereType<Directory>()
          .toList()
        ..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
      for (int i = 2; i < dirs.length; i++) {
        await dirs[i].delete(recursive: true);
      }
    } catch (_) {}
    return snapDir;
  }

  Future<void> _restoreProfileBackupFrom(Directory snapDir) async {
    final snapProfile = File(p.join(snapDir.path, 'iky_profile_backup.json'));
    if (!await _pathExists(snapProfile.path)) return;
    final target = await _resolveProfileBackupFile();
    if (target != null) {
      await _copyFile(snapProfile.path, target.path);
    }
  }

  Future<int> _safeTableCount(Database db, String table) async {
    try {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      if (rows.isEmpty) return 0;
      return ((rows.first['c'] as num?) ?? 0).toInt();
    } catch (_) {
      return 0;
    }
  }

  Future<DataCountsSnapshot> _countRowsInDb(Database db) async {
    // Support mock test databases that may not implement rawQuery COUNT(*).
    Future<int> countTable(String tbl) async {
      try {
        final raw = await _safeTableCount(db, tbl);
        if (raw > 0) return raw;
        final rows = await db.query(tbl);
        return rows.length;
      } catch (_) {
        try {
          final rows = await db.query(tbl);
          return rows.length;
        } catch (_) {
          return 0;
        }
      }
    }

    return DataCountsSnapshot(
      todos: await countTable('todos'),
      routines: await countTable('tasks'),
      reminders: await countTable('reminders'),
      memories: await countTable('memories'),
      conversations: await countTable('conversations'),
      messages: await countTable('messages'),
    );
  }

  Future<DataCountsSnapshot> readDataSummaryCounts() async {
    if (inMemoryOnly) {
      final snap = DataCountsSnapshot(
        todos: _memTodos.length,
        routines: _memTasks.length,
        reminders: _memReminders.length,
        memories: _memMemories.length,
        conversations: _memConversations.length,
        messages: _memMessages.length,
      );
      _lastDataCounts = snap;
      return snap;
    }
    try {
      final db = await _database();
      final snap = await _countRowsInDb(db);
      _lastDataCounts = snap;
      return snap;
    } catch (_) {
      return _lastDataCounts ?? const DataCountsSnapshot();
    }
  }

  Future<void> _recordUpgradeSelfCheck(
    DataCountsSnapshot? before,
    DataCountsSnapshot after, {
    required bool restoredOldSchema,
  }) async {
    if (before == null) {
      _lastUpgradeCheck = UpgradeCheckResult(
        preserved: true,
        restoredOldSchema: restoredOldSchema,
        summaryLine: 'Upgrade check: all data preserved',
        details: 'Current data — ${after.toSummaryLine()}',
        after: after,
      );
      return;
    }

    final diffs = <String>[];
    void check(String label, int b, int a) {
      if (a < b) diffs.add('$label: $b -> $a');
    }

    check('To-dos', before.todos, after.todos);
    check('Routines', before.routines, after.routines);
    check('Reminders', before.reminders, after.reminders);
    check('Memories', before.memories, after.memories);
    check('Conversations', before.conversations, after.conversations);
    check('Messages', before.messages, after.messages);

    final preserved = diffs.isEmpty;
    final summary = preserved
        ? 'Upgrade check: all data preserved'
        : 'Upgrade check: difference found (${diffs.join(', ')})';
    final detail =
        'Before: [${before.toSummaryLine()}] | After: [${after.toSummaryLine()}]';
    _lastUpgradeCheck = UpgradeCheckResult(
      preserved: preserved,
      restoredOldSchema: restoredOldSchema,
      summaryLine: summary,
      details: detail,
      before: before,
      after: after,
    );
    DiagnosticLogService.instance.log('UpgradeCheck', '$summary — $detail');
  }
}
