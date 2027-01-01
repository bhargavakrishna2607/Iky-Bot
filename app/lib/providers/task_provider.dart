import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/scheduled_task.dart';
import '../models/todo_item.dart';
import '../services/alarm_audio_service.dart';
import '../services/briefing_service.dart';
import '../services/calendar_service.dart';
import '../services/diagnostic_log_service.dart';
import '../services/email_service.dart';
import '../services/local_db_service.dart';
import '../services/local_notification_service.dart';
import '../services/voice_service.dart';
import '../utils/time_formatter.dart';

class OverdueMoveSnapshot {
  final List<TodoItem> originalTodos;
  final List<Map<String, dynamic>> originalReminders;

  const OverdueMoveSnapshot({
    this.originalTodos = const [],
    this.originalReminders = const [],
  });

  int get totalCount => originalTodos.length + originalReminders.length;
  bool get isEmpty => totalCount == 0;
}

class TaskProvider extends ChangeNotifier {
  final LocalDbService _db;
  final LocalNotificationService? _localNotifications;
  final BriefingService? _briefingService;
  final EmailService? _emailService;
  final VoiceService? _voiceService;
  final CalendarService? _calendarService;
  String Function()? getUserName;
  String Function()? getSpokenName;
  String Function()? getDefaultTodoReminderHhMm;

  List<ScheduledTask> _tasks = [];
  List<TodoItem> _todos = [];
  List<Map<String, dynamic>> _reminders = [];
  List<Map<String, dynamic>> _calendarEvents = [];
  List<Map<String, dynamic>> _todayCalendarEvents = [];
  int? _importantUnreadMailCount;
  bool _isLoading = false;
  String? _errorMessage;
  String _selectedFilter = 'all';
  String _selectedSegment = 'todo'; // 'todo' | 'routines'
  DateTime _lastLocalDay = _dayOnly(DateTime.now());
  Timer? _midnightTimer;

  static DateTime _dayOnly(DateTime dt) {
    final l = dt.toLocal();
    return DateTime(l.year, l.month, l.day);
  }

  /// Exposed for tests so midnight rollovers can be verified deterministically.
  DateTime? nowOverride;
  DateTime _now() => nowOverride ?? DateTime.now();

  List<ScheduledTask> get tasks {
    if (_selectedFilter == 'active') {
      return _tasks.where((t) => !t.isCompleted && t.isActive).toList();
    } else if (_selectedFilter == 'paused') {
      return _tasks.where((t) => !t.isCompleted && !t.isActive).toList();
    } else if (_selectedFilter == 'completed') {
      return _tasks.where((t) => t.isCompleted).toList();
    }
    return List.unmodifiable(_tasks);
  }

  List<ScheduledTask> get completedTasks =>
      _tasks.where((t) => t.isCompleted).toList();

  List<ScheduledTask> get todayTasks =>
      _tasks.where((t) => !t.isCompleted && t.isActive).take(5).toList();

  static int _compareTodos(TodoItem a, TodoItem b) {
    if (a.done != b.done) return a.done ? 1 : -1;
    if (a.isHighPriority != b.isHighPriority) {
      return a.isHighPriority ? -1 : 1;
    }
    final aDue = a.dueDate ?? '\uffff';
    final bDue = b.dueDate ?? '\uffff';
    final dueCmp = aDue.compareTo(bDue);
    if (dueCmp != 0) return dueCmp;
    return b.createdAt.compareTo(a.createdAt);
  }

  List<TodoItem> get todos => List.unmodifiable(_todos);
  List<TodoItem> get activeTodos =>
      _todos.where((t) => !t.done).toList()..sort(_compareTodos);
  List<TodoItem> get overdueTodos =>
      _todos.where((t) => t.isOverdue(_now())).toList()..sort(_compareTodos);

  List<Map<String, dynamic>> get overdueOneTimeReminders {
    final ref = _now();
    return _reminders
        .where((r) => TimeFormatter.isReminderOverdue(r, now: ref))
        .toList();
  }

  List<Map<String, dynamic>> get unlinkedOverdueOneTimeReminders {
    final overdueTodoIds = overdueTodos.map((t) => t.id).toSet();
    return overdueOneTimeReminders.where((r) {
      final linkId = (r['linked_item_id'] ?? '').toString().trim();
      final linkType = (r['linked_item_type'] ?? '').toString().trim();
      return !(linkType == 'todo' && overdueTodoIds.contains(linkId));
    }).toList();
  }

  int get overdueOneTimeCount =>
      overdueTodos.length + unlinkedOverdueOneTimeReminders.length;

  /// Moves [rawDue] onto [targetYmd] while preserving its original clock time,
  /// and keeping date-only values strictly date-only.
  static String moveReminderDueToDayPreservingTime(
    String rawDue,
    String targetYmd,
  ) {
    final trimmed = rawDue.trim();
    if (RegExp(r'\d{1,2}:\d{2}').hasMatch(trimmed)) {
      final tod = TimeFormatter.parseTime(trimmed);
      if (tod != null) {
        final hh = tod.hour.toString().padLeft(2, '0');
        final mm = tod.minute.toString().padLeft(2, '0');
        return '$targetYmd $hh:$mm';
      }
    }
    return targetYmd;
  }

  /// Moves every one-time overdue to-do and reminder to tomorrow while keeping
  /// each item's original time (date-only stays date-only), skipping recurring
  /// reminders, cancelling old alarms first, and keeping linked to-dos synced.
  /// Returns an [OverdueMoveSnapshot] so a single Undo restores everything.
  Future<OverdueMoveSnapshot> moveAllOverdueToTomorrow() async {
    final now = _now().toLocal();
    final tomorrowYmd =
        DateFormat('yyyy-MM-dd').format(DateTime(now.year, now.month, now.day + 1));

    final todosToMove = List<TodoItem>.from(overdueTodos);
    final movedTodoIds = todosToMove.map((t) => t.id).toSet();

    // Capture linked active reminders for moved to-dos + unlinked overdue reminders
    final remindersToMove = <Map<String, dynamic>>[];
    final seenRemIds = <String>{};
    for (final rem in _reminders) {
      final id = (rem['id'] ?? '').toString();
      if (id.isEmpty || seenRemIds.contains(id)) continue;
      final done = rem['is_completed'] == true || rem['is_completed'] == 1;
      if (done) continue;
      final linkId = (rem['linked_item_id'] ?? '').toString().trim();
      final linkType = (rem['linked_item_type'] ?? '').toString().trim();
      final isLinkedToMovedTodo =
          linkType == 'todo' && movedTodoIds.contains(linkId);
      final isOverdueOneTime = TimeFormatter.isReminderOverdue(rem, now: now);
      if (isLinkedToMovedTodo || isOverdueOneTime) {
        seenRemIds.add(id);
        remindersToMove.add(Map<String, dynamic>.from(rem));
      }
    }

    if (todosToMove.isEmpty && remindersToMove.isEmpty) {
      return const OverdueMoveSnapshot();
    }

    for (final todo in todosToMove) {
      await _localNotifications?.cancelTodoReminder(
        todo.id,
        todoTitle: todo.title,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
      final updated = await _db.updateTodo(
        todo.id,
        dueDate: tomorrowYmd,
        dueTime: todo.dueTime,
        clearDueTime: todo.dueTime == null,
        reminderTime: todo.reminderTime,
        clearReminderTime: todo.reminderTime == null,
        caller: 'TaskProvider.moveAllOverdueToTomorrow',
      );
      if (updated != null && updated.reminderEnabled) {
        await _localNotifications?.scheduleTodoReminder(
          updated,
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
          userName: _safeUserName(),
          fallbackTime: _fallbackTodoTime(),
        );
      }
    }

    for (final rem in remindersToMove) {
      final remId = (rem['id'] ?? '').toString();
      final title = (rem['title'] ?? 'Reminder').toString();
      final origDue = (rem['due_date'] ?? '').toString();
      final nextDue = moveReminderDueToDayPreservingTime(origDue, tomorrowYmd);
      await _localNotifications?.cancelChatReminder(
        remId,
        title: title,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
      await _db.updateReminder(
        remId,
        dueDate: nextDue,
        isCompleted: false,
        caller: 'TaskProvider.moveAllOverdueToTomorrow',
      );
      await _localNotifications?.scheduleChatReminder(
        reminderId: remId,
        title: title,
        dueDateIsoOrYmd: nextDue,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
        userName: _safeUserName(),
        fallbackTime: _fallbackTodoTime(),
        allowImmediateFallback: false,
        nowOverride: now,
      );
    }

    _todos = List<TodoItem>.from(await _db.listTodos());
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return OverdueMoveSnapshot(
      originalTodos: todosToMove,
      originalReminders: remindersToMove,
    );
  }

  /// Restores every to-do and reminder from [snapshot] back to its exact
  /// original date/time and alarm state (never rings past items immediately).
  Future<bool> undoMoveOverdueToTomorrow(OverdueMoveSnapshot snapshot) async {
    if (snapshot.isEmpty) return false;
    final now = _now().toLocal();

    for (final orig in snapshot.originalTodos) {
      await _localNotifications?.cancelTodoReminder(
        orig.id,
        todoTitle: orig.title,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
      final restored = await _db.updateTodo(
        orig.id,
        dueDate: orig.dueDate,
        clearDueDate: orig.dueDate == null,
        dueTime: orig.dueTime,
        clearDueTime: orig.dueTime == null,
        reminderTime: orig.reminderTime,
        clearReminderTime: orig.reminderTime == null,
        reminderEnabled: orig.reminderEnabled,
        done: orig.done,
        caller: 'TaskProvider.undoMoveOverdueToTomorrow',
      );
      if (restored != null && !restored.done && restored.reminderEnabled) {
        final origFire = restored.dueDateTimeLocal;
        if (origFire != null && origFire.isAfter(now)) {
          await _localNotifications?.scheduleTodoReminder(
            restored,
            voiceService: _voiceService,
            spokenName: _safeSpokenName(),
            userName: _safeUserName(),
            fallbackTime: _fallbackTodoTime(),
          );
        }
      }
    }

    for (final rem in snapshot.originalReminders) {
      final remId = (rem['id'] ?? '').toString();
      final title = (rem['title'] ?? 'Reminder').toString();
      final origDue = (rem['due_date'] ?? 'Upcoming').toString();
      final wasDone = rem['is_completed'] == true || rem['is_completed'] == 1;
      await _localNotifications?.cancelChatReminder(
        remId,
        title: title,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
      await _db.updateReminder(
        remId,
        dueDate: origDue,
        isCompleted: wasDone,
        caller: 'TaskProvider.undoMoveOverdueToTomorrow',
      );
      if (!wasDone) {
        await _localNotifications?.scheduleChatReminder(
          reminderId: remId,
          title: title,
          dueDateIsoOrYmd: origDue,
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
          userName: _safeUserName(),
          fallbackTime: _fallbackTodoTime(),
          allowImmediateFallback: false,
          nowOverride: now,
        );
      }
    }

    _todos = List<TodoItem>.from(await _db.listTodos());
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return true;
  }
  List<TodoItem> get todayTodos =>
      _todos.where((t) => t.bucket(_now()) == 'today').toList()
        ..sort(_compareTodos);
  List<TodoItem> get upcomingTodos =>
      _todos.where((t) => t.bucket(_now()) == 'upcoming').toList()
        ..sort(_compareTodos);
  List<TodoItem> get noDateTodos =>
      _todos.where((t) => t.bucket(_now()) == 'no_date').toList()
        ..sort(_compareTodos);
  List<TodoItem> get doneTodos =>
      _todos.where((t) => t.done).toList();

  List<Map<String, dynamic>> get reminders => List.unmodifiable(_reminders);
  int get activeRemindersCount => _reminders
      .where((r) => r['is_completed'] != true && r['is_completed'] != 1)
      .length;
  List<Map<String, dynamic>> get calendarEvents =>
      List.unmodifiable(_calendarEvents);
  List<Map<String, dynamic>> get todayCalendarEvents =>
      List.unmodifiable(_todayCalendarEvents);
  int? get importantUnreadMailCount => _importantUnreadMailCount;

  /// Returns the earliest upcoming calendar event today (skipping finished meetings).
  Map<String, dynamic>? get nextUpcomingEventToday {
    if (_todayCalendarEvents.isEmpty) return null;
    final ref = _now().toLocal();
    final nowMins = ref.hour * 60 + ref.minute;
    final parsed = <({int? mins, Map<String, dynamic> event})>[];
    for (final e in _todayCalendarEvents) {
      final raw = (e['start_time'] ?? '').toString();
      final mins = BriefingService.parseMinutesOfDay(raw);
      if (mins != null && mins < nowMins) continue;
      parsed.add((mins: mins, event: e));
    }
    if (parsed.isEmpty) return null;
    parsed.sort((a, b) => (a.mins ?? 1440).compareTo(b.mins ?? 1440));
    return parsed.first.event;
  }

  /// Refreshes the cached important unread email count without blocking the UI.
  Future<void> refreshImportantUnreadCount() async {
    if (_emailService == null || !_emailService!.isConfigured) {
      if (_importantUnreadMailCount != null) {
        _importantUnreadMailCount = null;
        notifyListeners();
      }
      return;
    }
    try {
      final mails = await _emailService!.readUnreadEmails(
        maxResults: 15,
        includeBody: false,
      );
      final ranked = EmailService.buildRankedInboxSnapshot(mails, maxReturned: 10);
      final count = (ranked['important_count'] as num?)?.toInt() ?? 0;
      if (_importantUnreadMailCount != count) {
        _importantUnreadMailCount = count;
        notifyListeners();
      }
    } catch (_) {}
  }
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  String get selectedFilter => _selectedFilter;
  String get selectedSegment => _selectedSegment;

  TaskProvider({
    required LocalDbService db,
    LocalNotificationService? localNotifications,
    BriefingService? briefingService,
    EmailService? emailService,
    VoiceService? voiceService,
    CalendarService? calendarService,
    this.getUserName,
    this.getSpokenName,
    bool skipAutoLoad = false,
  })  : _db = db,
        _localNotifications = localNotifications,
        _briefingService = briefingService,
        _emailService = emailService,
        _voiceService = voiceService,
        _calendarService = calendarService {
    if (!skipAutoLoad) {
      loadTasks();
      _scheduleMidnightRefresh();
    }
  }

  void _scheduleMidnightRefresh() {
    _midnightTimer?.cancel();
    final now = _now().toLocal();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1, 0, 0, 2);
    final delay = nextMidnight.difference(now);
    if (delay.isNegative) return;
    _midnightTimer = Timer(delay, () {
      unawaited(refreshOnResumeOrDayChange());
      _scheduleMidnightRefresh();
    });
  }

  /// Refreshes day-dependent buckets (`Today` / `Overdue`) and calendar agenda
  /// whenever the local calendar date rolls over or the app resumes.
  Future<bool> refreshOnResumeOrDayChange([DateTime? overrideNow]) async {
    if (overrideNow != null) nowOverride = overrideNow;
    final currentDay = _dayOnly(_now());
    final dayChanged = currentDay != _lastLocalDay;
    _lastLocalDay = currentDay;
    if (dayChanged) {
      await loadTasks();
      return true;
    }
    if (_calendarService != null && _calendarService!.isConfigured) {
      try {
        _todayCalendarEvents = await _calendarService!.getTodayAgenda();
      } catch (_) {}
    }
    notifyListeners();
    return false;
  }

  @override
  void dispose() {
    _midnightTimer?.cancel();
    super.dispose();
  }

  String _safeUserName() => (getUserName?.call() ?? '').trim();
  String _safeSpokenName() {
    final s = (getSpokenName?.call() ?? '').trim();
    return s.isNotEmpty ? s : _safeUserName();
  }

  Future<void> _syncNotifications() async {
    await _localNotifications?.syncScheduledTasks(
      _tasks,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
      userName: _safeUserName(),
    );
  }

  bool isReminderVoiceReady(String title) {
    if (_voiceService == null || !_voiceService!.readUpdatesAloud) {
      return false;
    }
    final speech = LocalNotificationService.buildReminderSpeech(
      title: title,
      spokenName: _safeSpokenName(),
    );
    return _voiceService!.isClipCachedSync(speech);
  }

  String? get nextScheduledReminderTitle {
    for (final t in _tasks) {
      if (t.isActive && !t.isCompleted && t.triggerType == 'time') {
        return t.title;
      }
    }
    for (final td in _todos) {
      if (!td.done && td.reminderEnabled && td.dueDateParsed != null) {
        return td.title;
      }
    }
    for (final r in _reminders) {
      final done = r['is_completed'] == 1 || r['is_completed'] == true;
      if (!done) {
        final t = (r['title'] ?? '').toString().trim();
        if (t.isNotEmpty) return t;
      }
    }
    return null;
  }

  bool get isNextReminderVoiceReady {
    final title = nextScheduledReminderTitle;
    if (title == null) return false;
    return isReminderVoiceReady(title);
  }

  Future<void> resyncReminderAudio() async {
    try {
      await _syncNotifications();
      await _syncTodoNotifications();
      if (_localNotifications != null && !_localNotifications!.isPlatformInitSkipped) {
        final orphans = await AlarmAudioService.reconcileWithDatabase(_db);
        if (orphans.isNotEmpty) {
          DiagnosticLogService.instance.log(
            'AlarmReconcile',
            'Cancelled ${orphans.length} orphan reminder alarm(s): ${orphans.join(', ')}',
          );
        }
      }
      if (_voiceService != null) {
        for (final r in _reminders) {
          final done = r['is_completed'] == 1 || r['is_completed'] == true;
          final title = (r['title'] ?? '').toString().trim();
          if (!done && title.isNotEmpty) {
            await _localNotifications?.scheduleChatReminder(
              reminderId: (r['id'] ?? '').toString(),
              title: title,
              dueDateIsoOrYmd: r['due_date']?.toString(),
              voiceService: _voiceService,
              spokenName: _safeSpokenName(),
              userName: _safeUserName(),
              fallbackTime: _fallbackTodoTime(),
            );
          }
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> loadTasks() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      if (_localNotifications != null && !_localNotifications!.isPlatformInitSkipped) {
        await AlarmAudioService.syncPendingNativeEvents(_db);
      }
      final purgedLegacy = _db.consumePendingLegacyAlarmPurge();
      if (purgedLegacy.isNotEmpty && _localNotifications != null) {
        for (final item in purgedLegacy) {
          await _localNotifications!.cancelTaskSchedule(
            item['id'] ?? '',
            taskTitle: item['title'],
            voiceService: _voiceService,
            spokenName: _safeSpokenName(),
          );
        }
      }
      final repaired = await _db.runOneTimeLegacyReminderRepair(now: _now());
      if (repaired.isNotEmpty && _localNotifications != null) {
        for (final rem in repaired) {
          await _localNotifications!.cancelChatReminder(
            rem['id'] ?? '',
            title: rem['title'],
            voiceService: _voiceService,
            spokenName: _safeSpokenName(),
          );
        }
        DiagnosticLogService.instance.log(
          'Tasks',
          'Repaired ${repaired.length} stuck linked reminder(s).',
        );
      }
      _tasks = List<ScheduledTask>.from(await _db.listTasks());
      _todos = List<TodoItem>.from(await _db.listTodos());
      _reminders = List<Map<String, dynamic>>.from(
        await _db.listReminders(includeCompleted: true),
      );
      _calendarEvents =
          List<Map<String, dynamic>>.from(await _db.listTrackedCalendarEvents());
      _lastLocalDay = _dayOnly(_now());
      // Render cached/local DB items immediately before background calendar/alarm sync.
      _isLoading = false;
      notifyListeners();

      unawaited(() async {
        try {
          if (_calendarService != null && _calendarService!.isConfigured) {
            _todayCalendarEvents = await _calendarService!.getTodayAgenda();
            notifyListeners();
          } else {
            _todayCalendarEvents = [];
          }
        } catch (_) {}
        await refreshImportantUnreadCount();
        try {
          await _syncNotifications();
          await _syncTodoNotifications();
          if (_localNotifications != null && !_localNotifications!.isPlatformInitSkipped) {
            final orphans = await AlarmAudioService.reconcileWithDatabase(_db);
            if (orphans.isNotEmpty) {
              DiagnosticLogService.instance.log(
                'AlarmReconcile',
                'Cancelled ${orphans.length} orphan reminder alarm(s): ${orphans.join(', ')}',
              );
            }
          }
        } catch (_) {}
      }());
    } catch (e) {
      DiagnosticLogService.instance.log('Tasks', 'loadTasks error: $e');
      _errorMessage = 'Could not load tasks right now.';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void setFilter(String filter) {
    _selectedFilter = filter;
    notifyListeners();
  }

  void setSegment(String segment) {
    if (segment != 'todo' && segment != 'reminders' && segment != 'routines') {
      return;
    }
    _selectedSegment = segment;
    notifyListeners();
  }

  String _fallbackTodoTime() =>
      getDefaultTodoReminderHhMm?.call() ?? '09:00';

  Future<void> _syncTodoNotifications() async {
    if (_localNotifications == null) return;
    for (final todo in _todos) {
      await _localNotifications!.scheduleTodoReminder(
        todo,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
        userName: _safeUserName(),
        fallbackTime: _fallbackTodoTime(),
      );
    }
  }

  Future<Map<String, dynamic>> addTodo({
    required String title,
    String? notes,
    String? dueDate,
    String? dueTime,
    bool reminderEnabled = false,
    String? reminderTime,
    bool addToCalendar = false,
    bool isHighPriority = false,
  }) async {
    final created = await _db.createTodo(
      title: title,
      notes: notes,
      dueDate: dueDate,
      dueTime: dueTime,
      reminderEnabled: reminderEnabled,
      reminderTime: reminderTime ??
          (reminderEnabled
              ? (dueTime != null && dueTime.trim().isNotEmpty
                  ? dueTime.trim()
                  : _fallbackTodoTime())
              : null),
      addToCalendar: addToCalendar,
      isHighPriority: isHighPriority,
      caller: 'TaskProvider.addTodo',
    );
    if (created == null) {
      return {'ok': false, 'reason': 'Could not save to-do.'};
    }

    TodoItem finalItem = created;
    if (addToCalendar && created.dueDateParsed != null && _calendarService != null) {
      final d = created.dueDateParsed!;
      final hasTime = created.dueTime != null && created.dueTime!.trim().isNotEmpty;
      int hh = 9;
      int mm = 0;
      if (hasTime) {
        final parts = created.dueTime!.split(':');
        hh = int.tryParse(parts[0]) ?? 9;
        mm = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
      }
      final calRes = await _calendarService!.createEvent(
        title: created.title,
        start: DateTime(d.year, d.month, d.day, hh, mm),
        allDay: !hasTime,
        description: created.notes,
      );
      if (calRes['ok'] == true) {
        await _db.saveTrackedCalendarEvent({
          ...calRes,
          'event_id': calRes['id'],
        });
        final updated = await _db.updateTodo(
          created.id,
          calendarId: calRes['calendar_id']?.toString(),
          calendarEventId: calRes['id']?.toString(),
          caller: 'TaskProvider.linkCalendar',
        );
        if (updated != null) finalItem = updated;
      }
    }

    _todos = List<TodoItem>.from(await _db.listTodos());
    _calendarEvents = await _db.listTrackedCalendarEvents();
    await _localNotifications?.scheduleTodoReminder(
      finalItem,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
      userName: _safeUserName(),
      fallbackTime: _fallbackTodoTime(),
    );
    notifyListeners();
    return {'ok': true, 'id': finalItem.id, 'todo': finalItem};
  }

  Future<bool> toggleTodoDone(String todoId) async {
    final existing = await _db.getTodo(todoId);
    if (existing == null) return false;
    final next = await _db.updateTodo(
      todoId,
      done: !existing.done,
      caller: 'TaskProvider.toggleTodoDone',
    );
    if (next == null) return false;
    _todos = List<TodoItem>.from(await _db.listTodos());
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    if (next.done) {
      await _localNotifications?.cancelTodoReminder(
        todoId,
        todoTitle: existing.title,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
      final linkedReminders = await _db.listLinkedReminders(
        todoId,
        linkedItemType: 'todo',
        includeCompleted: true,
      );
      for (final rem in linkedReminders) {
        await _localNotifications?.cancelChatReminder(
          (rem['id'] ?? '').toString(),
          title: (rem['title'] ?? '').toString(),
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
        );
      }
    } else {
      await _localNotifications?.scheduleTodoReminder(
        next,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
        userName: _safeUserName(),
        fallbackTime: _fallbackTodoTime(),
      );
    }
    notifyListeners();
    return true;
  }

  Future<bool> updateTodoItem(
    String todoId, {
    String? title,
    String? notes,
    bool clearNotes = false,
    String? dueDate,
    bool clearDueDate = false,
    String? dueTime,
    bool clearDueTime = false,
    bool? reminderEnabled,
    String? reminderTime,
    bool clearReminderTime = false,
    bool? isHighPriority,
  }) async {
    final next = await _db.updateTodo(
      todoId,
      title: title,
      notes: notes,
      clearNotes: clearNotes,
      dueDate: dueDate,
      clearDueDate: clearDueDate,
      dueTime: dueTime,
      clearDueTime: clearDueTime,
      reminderEnabled: reminderEnabled,
      reminderTime: reminderTime,
      clearReminderTime: clearReminderTime,
      isHighPriority: isHighPriority,
      caller: 'TaskProvider.updateTodoItem',
    );
    if (next == null) return false;
    _todos = List<TodoItem>.from(await _db.listTodos());
    await _localNotifications?.scheduleTodoReminder(
      next,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
      userName: _safeUserName(),
      fallbackTime: _fallbackTodoTime(),
    );
    notifyListeners();
    return true;
  }

  Future<bool> toggleTodoHighPriority(String todoId) async {
    final existing = await _db.getTodo(todoId);
    if (existing == null) return false;
    return updateTodoItem(
      todoId,
      isHighPriority: !existing.isHighPriority,
    );
  }

  Future<bool> deleteTodoItem(String todoId) async {
    final existing = await _db.getTodo(todoId);
    final linkedReminders = existing == null
        ? const <Map<String, dynamic>>[]
        : await _db.listLinkedReminders(
            todoId,
            linkedItemType: 'todo',
            includeCompleted: true,
          );
    final ok = await _db.deleteTodo(
      todoId,
      caller: 'TaskProvider.deleteTodoItem',
    );
    if (!ok) return false;
    if (existing?.calendarEventId != null &&
        existing!.calendarEventId!.isNotEmpty) {
      await deleteTrackedCalendarEvent(existing.calendarEventId!);
    }
    await _localNotifications?.cancelTodoReminder(
      todoId,
      todoTitle: existing?.title,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
    );
    for (final rem in linkedReminders) {
      await _localNotifications?.cancelChatReminder(
        (rem['id'] ?? '').toString(),
        title: (rem['title'] ?? '').toString(),
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
    }
    _todos = List<TodoItem>.from(await _db.listTodos());
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return true;
  }

  Future<Map<String, dynamic>> addReminderItem({
    required String title,
    String? dueDate,
    String? linkedItemId,
    String? linkedItemType,
  }) async {
    final created = await _db.createReminder(
      title: title,
      dueDate: dueDate,
      linkedItemId: linkedItemId,
      linkedItemType: linkedItemType,
    );
    final rem = created['reminder'] is Map
        ? Map<String, dynamic>.from(created['reminder'] as Map)
        : const <String, dynamic>{};
    final remId = (rem['id'] ?? '').toString();
    if (remId.isNotEmpty) {
      await _localNotifications?.scheduleChatReminder(
        reminderId: remId,
        title: title,
        dueDateIsoOrYmd: dueDate,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
        userName: _safeUserName(),
        fallbackTime: _fallbackTodoTime(),
      );
    }
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return created;
  }

  Future<bool> updateReminderItem(
    String reminderId, {
    String? title,
    String? dueDate,
    bool? isCompleted,
  }) async {
    final existing = _reminders.where((r) => r['id'] == reminderId).toList();
    final oldTitle =
        existing.isNotEmpty ? (existing.first['title'] ?? '').toString() : null;
    final ok = await _db.updateReminder(
      reminderId,
      title: title,
      dueDate: dueDate,
      isCompleted: isCompleted,
      caller: 'TaskProvider.updateReminderItem',
    );
    if (!ok) return false;
    if (isCompleted == true) {
      await _localNotifications?.cancelChatReminder(
        reminderId,
        title: oldTitle,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
      );
    } else {
      final finalTitle =
          (title != null && title.trim().isNotEmpty) ? title.trim() : (oldTitle ?? 'Reminder');
      final finalDue = dueDate ??
          (existing.isNotEmpty ? existing.first['due_date']?.toString() : null);
      await _localNotifications?.scheduleChatReminder(
        reminderId: reminderId,
        title: finalTitle,
        dueDateIsoOrYmd: finalDue,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
        userName: _safeUserName(),
        fallbackTime: _fallbackTodoTime(),
      );
    }
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return true;
  }

  Future<bool> deleteReminderItem(String reminderId, {String? title}) async {
    final existing = _reminders.where((r) => r['id'] == reminderId).toList();
    final resolvedTitle = title ??
        (existing.isNotEmpty ? (existing.first['title'] ?? '').toString() : null);
    final ok = await _db.deleteReminder(
      reminderId,
      caller: 'TaskProvider.deleteReminderItem',
    );
    await _localNotifications?.cancelChatReminder(
      reminderId,
      title: resolvedTitle,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
    );
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return ok;
  }

  /// Restores a deleted reminder (including its ID link and tombstone removal).
  /// Cancels any stale alarm first, and re-schedules ONLY when incomplete and
  /// strictly in the future so undoing a past reminder never rings immediately.
  Future<bool> restoreDeletedReminder(Map<String, dynamic> snapshot) async {
    final id = (snapshot['id'] ?? '').toString().trim();
    final title = (snapshot['title'] ?? 'Reminder').toString();
    final due = snapshot['due_date']?.toString();
    final isCompleted =
        snapshot['is_completed'] == true || snapshot['is_completed'] == 1;
    if (id.isEmpty) return false;

    final restored = await _db.restoreReminder(
      snapshot,
      caller: 'TaskProvider.restoreDeletedReminder',
    );
    if (!restored) return false;

    await _localNotifications?.cancelChatReminder(
      id,
      title: title,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
    );

    if (!isCompleted) {
      final parsedDue = TimeFormatter.parseReminderDue(due, now: _now());
      final hasClockTime = RegExp(r'\d{1,2}:\d{2}').hasMatch(due ?? '');
      final isFuture = parsedDue != null &&
          (hasClockTime
              ? parsedDue.isAfter(_now())
              : !DateTime(parsedDue.year, parsedDue.month, parsedDue.day, 23, 59, 59)
                  .isBefore(_now()));
      if (isFuture) {
        await _localNotifications?.scheduleChatReminder(
          reminderId: id,
          title: title,
          dueDateIsoOrYmd: due,
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
          userName: _safeUserName(),
          fallbackTime: _fallbackTodoTime(),
          allowImmediateFallback: false,
          nowOverride: _now(),
        );
      }
    }

    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return true;
  }

  /// Marks an overdue/active reminder done, cancels its scheduled alarm, and
  /// keeps any ID-linked to-do or routine in sync (never matching by title).
  Future<bool> completeReminderWithSync(String reminderId) async {
    final all = await _db.listReminders(includeCompleted: true);
    final match = all.where((r) => r['id'] == reminderId).toList();
    if (match.isEmpty) return false;
    final rem = match.first;
    final title = (rem['title'] ?? 'Reminder').toString();
    final linkedId = (rem['linked_item_id'] ?? '').toString().trim();
    final linkedType = (rem['linked_item_type'] ?? '').toString().trim();

    await _localNotifications?.cancelChatReminder(
      reminderId,
      title: title,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
    );
    final ok = await _db.updateReminder(
      reminderId,
      isCompleted: true,
      caller: 'TaskProvider.completeReminderWithSync',
    );
    if (!ok) return false;

    if (linkedId.isNotEmpty && linkedType == 'todo') {
      final todo = await _db.getTodo(linkedId);
      if (todo != null && !todo.done) {
        await _db.updateTodo(
          linkedId,
          done: true,
          caller: 'TaskProvider.completeReminderWithSync',
        );
        await _localNotifications?.cancelTodoReminder(
          linkedId,
          todoTitle: todo.title,
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
        );
      }
    } else if (linkedId.isNotEmpty && linkedType == 'task') {
      final task = await _db.getTask(linkedId);
      if (task != null && !task.isCompleted) {
        await _db.markTaskCompleted(
          linkedId,
          caller: 'TaskProvider.completeReminderWithSync',
        );
        await _localNotifications?.cancelTaskSchedule(
          linkedId,
          taskTitle: task.title,
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
        );
      }
    }

    _todos = List<TodoItem>.from(await _db.listTodos());
    _tasks = List<ScheduledTask>.from(await _db.listTasks());
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return true;
  }

  /// Snoozes a reminder by [delta], cancelling the old alarm first and
  /// recreating a single alarm at the new time while keeping linked to-dos synced.
  Future<bool> snoozeReminder(String reminderId, Duration delta) {
    return rescheduleReminder(reminderId, _now().add(delta));
  }

  /// Reschedules a reminder to [newDueLocal], cancelling the old alarm first
  /// (never creating duplicate alarms and never ringing if set in the past),
  /// and keeps any ID-linked to-do in sync.
  Future<bool> rescheduleReminder(
    String reminderId,
    DateTime newDueLocal,
  ) async {
    final all = await _db.listReminders(includeCompleted: true);
    final match = all.where((r) => r['id'] == reminderId).toList();
    if (match.isEmpty) return false;
    final rem = match.first;
    final title = (rem['title'] ?? 'Reminder').toString();
    final linkedId = (rem['linked_item_id'] ?? '').toString().trim();
    final linkedType = (rem['linked_item_type'] ?? '').toString().trim();
    final localTarget = newDueLocal.toLocal();
    final dueText = DateFormat('yyyy-MM-dd HH:mm').format(localTarget);

    await _localNotifications?.cancelChatReminder(
      reminderId,
      title: title,
      voiceService: _voiceService,
      spokenName: _safeSpokenName(),
    );
    final ok = await _db.updateReminder(
      reminderId,
      dueDate: dueText,
      isCompleted: false,
      caller: 'TaskProvider.rescheduleReminder',
    );
    if (!ok) return false;

    if (localTarget.isAfter(_now())) {
      await _localNotifications?.scheduleChatReminder(
        reminderId: reminderId,
        title: title,
        dueDateIsoOrYmd: dueText,
        voiceService: _voiceService,
        spokenName: _safeSpokenName(),
        userName: _safeUserName(),
        fallbackTime: _fallbackTodoTime(),
        allowImmediateFallback: false,
        nowOverride: _now(),
      );
    }

    if (linkedId.isNotEmpty && linkedType == 'todo') {
      final ymd = DateFormat('yyyy-MM-dd').format(localTarget);
      final hm = DateFormat('HH:mm').format(localTarget);
      final updatedTodo = await _db.updateTodo(
        linkedId,
        dueDate: ymd,
        dueTime: hm,
        reminderTime: hm,
        done: false,
        caller: 'TaskProvider.rescheduleReminder',
      );
      if (updatedTodo != null) {
        await _localNotifications?.cancelTodoReminder(
          linkedId,
          todoTitle: updatedTodo.title,
          voiceService: _voiceService,
          spokenName: _safeSpokenName(),
        );
        if (updatedTodo.reminderEnabled && localTarget.isAfter(_now())) {
          await _localNotifications?.scheduleTodoReminder(
            updatedTodo,
            voiceService: _voiceService,
            spokenName: _safeSpokenName(),
            userName: _safeUserName(),
            fallbackTime: _fallbackTodoTime(),
          );
        }
      }
      _todos = List<TodoItem>.from(await _db.listTodos());
    }

    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    return true;
  }

  Future<void> toggleTaskStatus(String taskId) async {
    final index = _tasks.indexWhere((t) => t.id == taskId);
    if (index == -1) return;

    final next = await _db.toggleTask(taskId, caller: 'TaskProvider.toggleTask');
    if (next != null) {
      _tasks[index] = _tasks[index].copyWith(
        isActive: next,
        isCompleted: next ? false : _tasks[index].isCompleted,
      );
      notifyListeners();
      await _syncNotifications();
    }
  }

  Future<ScheduledTask?> addTask(Map<String, dynamic> taskData) async {
    _isLoading = true;
    notifyListeners();

    try {
      final created = await _db.createTask(
        title: (taskData['title'] ?? 'Reminder').toString(),
        description: (taskData['description'] ?? '').toString(),
        triggerType: (taskData['trigger_type'] ?? 'time').toString(),
        scheduleType: (taskData['schedule_type'] ?? 'daily').toString(),
        timeOfDay: taskData['time_of_day']?.toString(),
        dayOfWeek: taskData['day_of_week']?.toString(),
        cronExpression: taskData['cron_expression']?.toString(),
        eventType: taskData['event_type']?.toString(),
        taskType: (taskData['task_type'] ?? 'automation').toString(),
        isActive: taskData['is_active'] != false,
        caller: 'TaskProvider.addTask',
      );
      _tasks = List<ScheduledTask>.from(_tasks)..insert(0, created);
      await _syncNotifications();
      return created;
    } catch (e) {
      DiagnosticLogService.instance.log('Tasks', 'addTask error: $e');
      return null;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> scheduleQuickOneMinuteAlert({
    required String title,
    String description = 'One-minute spoken reminder',
    String? userName,
    String? taskId,
  }) async {
    final spoken = _safeSpokenName();
    final display = (userName ?? _safeUserName()).trim();
    final ok = await _localNotifications?.scheduleSpokenOneShot(
      id: DateTime.now().millisecondsSinceEpoch % 8900 + 1000,
      delay: const Duration(minutes: 1),
      title: title,
      body: description,
      payload: 'quick_1m',
      voiceService: _voiceService,
      spokenName: spoken,
      userName: display,
      taskId: taskId,
      spokenText: LocalNotificationService.buildReminderSpeech(
        title: title,
        spokenName: spoken,
      ),
    );
    return ok == true;
  }

  Future<Map<String, dynamic>> runTaskNow(
    ScheduledTask task, {
    String? userName,
  }) async {
    final display = (userName ?? _safeUserName()).trim();
    final spoken = _safeSpokenName();
    String body = task.description.isNotEmpty ? task.description : task.title;

    if (task.taskType == 'briefing' && _briefingService != null) {
      final briefing = await _briefingService!.buildTodayBriefing(
        userName: display,
        spokenName: spoken,
      );
      body = briefing.speechText;
      if (_voiceService != null && _voiceService!.readUpdatesAloud) {
        await _voiceService!.speak(briefing.speechText);
      }
    } else if (task.scheduleType == 'email_arrival' && _emailService != null) {
      if (!_emailService!.isConfigured) {
        body = 'Email is not linked yet — connect it in Settings.';
      } else {
        try {
          final unread = await _emailService!.readUnreadEmails(maxResults: 3);
          body = unread.isEmpty
              ? 'Inbox is clear.'
              : '${unread.length} unread — latest: "${unread.first['subject']}".';
        } catch (_) {
          body = 'Could not check inbox right now.';
        }
      }
    } else if (_voiceService != null && _voiceService!.readUpdatesAloud) {
      await _voiceService!.speak(
        LocalNotificationService.buildReminderSpeech(
          title: task.title,
          spokenName: spoken,
        ),
      );
    }

    await _db.markTaskRan(task.id, caller: 'TaskProvider.runTaskNow');
    await _db.appendSystemChatMessage(
      text: buildReminderChatLine(
        taskTitle: task.title,
        note: task.description,
      ),
    );
    await _localNotifications?.showNow(
      id: task.id.hashCode.abs() % 89000,
      title: task.taskType == 'briefing' ? 'Morning Briefing' : 'Reminder',
      body: buildReminderNotificationBody(
        taskTitle: task.title,
        note: body,
        userName: display,
      ),
      payload: task.taskType == 'briefing' ? 'briefing' : 'task:${task.id}',
    );
    await loadTasks();

    return {'ok': true, 'task_id': task.id, 'result': body};
  }

  Future<ScheduledTask?> addDailyBriefingRoutine({
    TimeOfDay time = const TimeOfDay(hour: 8, minute: 30),
  }) async {
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    return addTask({
      'title': 'Daily Morning Briefing',
      'description':
          'Reads your unread emails and today\'s calendar agenda aloud each morning',
      'trigger_type': 'time',
      'schedule_type': 'daily',
      'time_of_day': '$hh:$mm',
      'cron_expression': '${time.minute} ${time.hour} * * *',
      'task_type': 'briefing',
      'is_active': true,
    });
  }

  Future<void> deleteTask(String taskId, {String? userName}) async {
    ScheduledTask? removed;
    for (final t in _tasks) {
      if (t.id == taskId) {
        removed = t;
        break;
      }
    }
    final linkedReminders = await _db.listLinkedReminders(
      taskId,
      linkedItemType: 'task',
      includeCompleted: true,
    );
    _tasks.removeWhere((t) => t.id == taskId);
    notifyListeners();
    await _db.deleteTask(taskId, caller: 'TaskProvider.deleteTask');
    final spoken = (userName ?? _safeSpokenName()).trim();
    await _localNotifications?.cancelTaskSchedule(
      taskId,
      taskTitle: removed?.title,
      voiceService: _voiceService,
      spokenName: spoken,
    );
    for (final rem in linkedReminders) {
      await _localNotifications?.cancelChatReminder(
        (rem['id'] ?? '').toString(),
        title: (rem['title'] ?? '').toString(),
        voiceService: _voiceService,
        spokenName: spoken,
      );
    }
    _reminders = List<Map<String, dynamic>>.from(
      await _db.listReminders(includeCompleted: true),
    );
    notifyListeners();
    await _syncNotifications();
  }

  Future<void> completeReminder(String reminderId) async {
    await deleteReminderItem(reminderId);
  }

  Future<Map<String, dynamic>> createCalendarEventForTask({
    required String title,
    required DateTime start,
    String? description,
    String? recurrence,
  }) async {
    if (_calendarService == null) {
      return {'ok': false, 'reason': 'Calendar service is unavailable.'};
    }
    final res = await _calendarService!.createEvent(
      title: title,
      start: start,
      description: description,
      recurrence: recurrence,
    );
    if (res['ok'] == true) {
      await _db.saveTrackedCalendarEvent({
        ...res,
        'event_id': res['id'],
      });
      _calendarEvents = await _db.listTrackedCalendarEvents();
      notifyListeners();
    }
    return res;
  }

  Future<Map<String, dynamic>> deleteTrackedCalendarEvent(String eventId) async {
    final existing = await _db.getTrackedCalendarEvent(eventId);
    if (existing == null) {
      return {'ok': false, 'reason': 'Event not found.'};
    }
    final calId = (existing['calendar_id'] ?? '').toString();
    if (_calendarService != null && calId.isNotEmpty) {
      final res = await _calendarService!.deleteEvent(
        calendarId: calId,
        eventId: eventId,
      );
      if (res['ok'] != true) return res;
    }
    await _db.deleteTrackedCalendarEvent(eventId);
    _calendarEvents = await _db.listTrackedCalendarEvents();
    notifyListeners();
    return {'ok': true, 'id': eventId, 'reason': 'Removed from calendar.'};
  }

  Future<bool> openTrackedCalendarEvent(Map<String, dynamic> event) async {
    if (_calendarService == null) return false;
    final dt = DateTime.tryParse((event['start_iso'] ?? '').toString());
    return _calendarService!.openSystemCalendar(at: dt);
  }
}
