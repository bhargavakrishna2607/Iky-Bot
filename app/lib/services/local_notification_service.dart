import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import '../models/scheduled_task.dart';
import '../models/todo_item.dart';
import '../utils/time_formatter.dart';
import 'alarm_audio_service.dart';
import 'voice_service.dart';

class LocalNotificationService extends ChangeNotifier {
  static const String channelId = 'iky_reminders';
  static const String channelName = 'Iky Reminders & Briefings';
  static const String channelDesc =
      'Scheduled task reminders, morning briefings, and email alerts.';
  static const String updatesChannelId = 'iky_app_updates';
  static const String updatesChannelName = 'App updates';
  static const String updatesChannelDesc =
      'Low-priority notifications when a new version of Iky is available.';
  static const int updateNotificationId = 77007;

  final FlutterLocalNotificationsPlugin? _plugin;
  final bool _skipPlatformInit;

  bool _initialized = false;
  int _scheduledCount = 0;
  DateTime? _lastSyncedAt;
  String _statusMessage = 'Preparing reminders...';
  bool _notificationsGranted = false;
  bool _exactAlarmsGranted = false;
  bool _batteryOptIgnored = false;
  bool _microphoneGranted = false;
  bool _calendarGranted = false;
  void Function(String? payload)? onNotificationTap;
  void Function()? onOpenUpdate;
  void Function()? onTaskDoneFromNotification;
  bool _pendingOpenChat = false;
  bool _pendingOpenUpdate = false;

  bool get isPlatformInitSkipped => _skipPlatformInit;
  bool get pendingOpenChat => _pendingOpenChat;
  void clearPendingOpenChat() => _pendingOpenChat = false;
  bool get pendingOpenUpdate => _pendingOpenUpdate;
  void clearPendingOpenUpdate() => _pendingOpenUpdate = false;

  bool get initialized => _initialized;
  int get scheduledCount => _scheduledCount;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String get statusMessage => _statusMessage;
  bool get notificationsGranted => _notificationsGranted;
  bool get exactAlarmsGranted => _exactAlarmsGranted;
  bool get batteryOptIgnored => _batteryOptIgnored;
  bool get microphoneGranted => _microphoneGranted;
  bool get calendarGranted => _calendarGranted;

  LocalNotificationService({bool skipPlatformInit = false})
      : _skipPlatformInit = skipPlatformInit,
        _plugin = (skipPlatformInit || kIsWeb)
            ? null
            : FlutterLocalNotificationsPlugin();

  Future<void> initialize({bool requestPermissions = true}) async {
    if (_skipPlatformInit) {
      _statusMessage = 'Reminders ready';
      return;
    }
    if (kIsWeb || _plugin == null) {
      _statusMessage = 'Reminders require Android';
      notifyListeners();
      return;
    }

    try {
      tz_data.initializeTimeZones();
      _configureLocalTimezone();

      const androidInit = AndroidInitializationSettings('ic_stat_iky');
      const initSettings = InitializationSettings(android: androidInit);

      await _plugin!.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (NotificationResponse response) {
          if (response.actionId == 'done' || response.actionId == 'snooze_10') {
            ikyHandleNotificationAction(
              response,
              onDoneUiRefresh: () async => onTaskDoneFromNotification?.call(),
            );
            return;
          }
          if ((response.payload ?? '').startsWith('open_update')) {
            if (onOpenUpdate != null) {
              onOpenUpdate!();
            } else {
              _pendingOpenUpdate = true;
            }
            return;
          }
          onNotificationTap?.call(response.payload);
        },
        onDidReceiveBackgroundNotificationResponse:
            ikyBackgroundNotificationActionHandler,
      );

      final launchDetails = await _plugin!.getNotificationAppLaunchDetails();
      if (launchDetails != null &&
          launchDetails.didNotificationLaunchApp &&
          launchDetails.notificationResponse != null) {
        final r = launchDetails.notificationResponse!;
        if ((r.payload ?? '').startsWith('open_update')) {
          _pendingOpenUpdate = true;
        } else if (r.actionId == null || r.actionId!.isEmpty) {
          _pendingOpenChat = true;
        }
      }

      final androidImpl = _plugin!.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await androidImpl?.createNotificationChannel(
        const AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDesc,
          importance: Importance.max,
        ),
      );
      await androidImpl?.createNotificationChannel(
        const AndroidNotificationChannel(
          updatesChannelId,
          updatesChannelName,
          description: updatesChannelDesc,
          importance: Importance.low,
        ),
      );

      await AlarmAudioService.initialize();

      if (requestPermissions) {
        await requestAllFriendlyPermissions();
      } else {
        await refreshPermissionStatus();
      }

      _initialized = true;
      _statusMessage = _notificationsGranted
          ? 'Reminders & spoken alerts active'
          : 'Allow notifications so reminders reach you on time';
    } catch (_) {
      _initialized = false;
      _statusMessage = 'Could not initialize reminders';
    }
    notifyListeners();
  }

  Future<void> refreshPermissionStatus() async {
    if (_skipPlatformInit || kIsWeb) return;
    try {
      _notificationsGranted = await Permission.notification.isGranted;
      _exactAlarmsGranted = await Permission.scheduleExactAlarm.isGranted;
      _batteryOptIgnored =
          await Permission.ignoreBatteryOptimizations.isGranted;
      _microphoneGranted = await Permission.microphone.isGranted;
      _calendarGranted = await Permission.calendarFullAccess.isGranted ||
          await Permission.calendarWriteOnly.isGranted;
    } catch (_) {}
    notifyListeners();
  }

  Future<void> requestSinglePermission(Permission perm) async {
    if (_skipPlatformInit || kIsWeb) return;
    try {
      await perm.request();
      await refreshPermissionStatus();
    } catch (_) {}
  }

  Future<void> requestAllFriendlyPermissions() async {
    if (_skipPlatformInit || kIsWeb) return;
    try {
      await Permission.notification.request();
      await Permission.microphone.request();
      await Permission.calendarFullAccess.request();
      if (!(await Permission.scheduleExactAlarm.isGranted)) {
        await Permission.scheduleExactAlarm.request();
      }
      if (!(await Permission.ignoreBatteryOptimizations.isGranted)) {
        await Permission.ignoreBatteryOptimizations.request();
      }
      await refreshPermissionStatus();
    } catch (_) {}
  }

  void _configureLocalTimezone() {
    try {
      final offsetMs = DateTime.now().timeZoneOffset.inMilliseconds;
      for (final loc in tz.timeZoneDatabase.locations.values) {
        if (loc.currentTimeZone.offset == offsetMs) {
          tz.setLocalLocation(loc);
          return;
        }
      }
      tz.setLocalLocation(tz.UTC);
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
  }

  NotificationDetails _defaultDetails({bool includeActions = false}) {
    return NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        channelDescription: channelDesc,
        importance: Importance.max,
        priority: Priority.high,
        ticker: 'Iky reminder',
        actions: includeActions ? reminderNotificationActions() : null,
      ),
    );
  }

  Future<bool> showNow({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    if (!_initialized || _plugin == null) return false;
    try {
      final notifId = 100000 + (id.abs() % 890000);
      await _plugin!.show(
        notifId,
        title,
        body,
        _defaultDetails(),
        payload: payload,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Displays a low-importance notification on the `App updates` channel.
  Future<bool> showUpdateAvailableNotification({
    required String version,
  }) async {
    if (_skipPlatformInit || !_initialized || _plugin == null) return false;
    try {
      await _plugin!.show(
        updateNotificationId,
        'Iky $version is available',
        'Tap to view release notes and install the update.',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            updatesChannelId,
            updatesChannelName,
            channelDescription: updatesChannelDesc,
            importance: Importance.low,
            priority: Priority.low,
            ticker: 'Iky update available',
          ),
        ),
        payload: 'open_update:$version',
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static String buildReminderSpeech({
    required String title,
    String? spokenName,
  }) {
    final cleanName = (spokenName ?? '').trim();
    if (cleanName.isNotEmpty) {
      return 'Hey $cleanName, reminder: $title.';
    }
    return 'Reminder: $title.';
  }

  /// Schedules an exact wake alarm that fires a notification AND speaks [spokenText]
  /// via cached ElevenLabs audio (offline-capable even with app closed).
  Future<bool> scheduleSpokenOneShot({
    required int id,
    required Duration delay,
    required String title,
    required String body,
    String? payload,
    VoiceService? voiceService,
    String? spokenText,
    String? spokenName,
    String? userName,
    String? taskId,
  }) async {
    if (_skipPlatformInit) return false;
    final fireAt = DateTime.now().add(delay);
    final alarmId = 90000 + (id.abs() % 9000);
    final notifId = 100000 + alarmId;
    final finalSpeech =
        spokenText ?? buildReminderSpeech(title: title, spokenName: spokenName);

    String? audioPath;
    if (voiceService != null) {
      final res = await voiceService.precacheAudioWithRetry(
        finalSpeech,
        timeout: const Duration(seconds: 6),
        maxAttempts: 2,
      );
      audioPath = res.audioPath;
    }

    await AlarmAudioService.scheduleAlarm(
      alarmId: alarmId,
      fireAt: fireAt,
      taskTitle: title,
      note: body,
      userName: (userName ?? spokenName ?? '').trim(),
      notifId: notifId,
      audioPath: audioPath,
      speechText: finalSpeech,
      voiceId: voiceService?.selectedVoiceId,
      readAloud: voiceService?.readUpdatesAloud ?? true,
      channelKey: 'oneshot_$alarmId',
      mode: 'one_off',
      taskId: taskId,
    );
    return true;
  }

  /// Explicitly cancels scheduled notifications, exact AlarmManager wakeups,
  /// and cached speech audio for a deleted/removed task.
  Future<void> cancelTaskSchedule(
    String taskId, {
    String? taskTitle,
    VoiceService? voiceService,
    String? spokenName,
  }) async {
    if (_skipPlatformInit || kIsWeb) return;
    final baseId = taskId.hashCode.abs() % 50000;
    if (_plugin != null && _initialized) {
      try {
        await _plugin!.cancel(baseId);
        await _plugin!.cancel(100000 + baseId);
        for (int wd = DateTime.monday; wd <= DateTime.friday; wd++) {
          await _plugin!.cancel(baseId + wd);
        }
      } catch (_) {}
    }
    await AlarmAudioService.cancelAlarm(
      baseId,
      taskId: taskId,
      channelKey: 'task_$taskId',
    );
    if (voiceService != null &&
        taskTitle != null &&
        taskTitle.trim().isNotEmpty) {
      await voiceService.deleteCachedAudioFor(
        buildReminderSpeech(title: taskTitle, spokenName: spokenName),
      );
      await voiceService.deleteCachedAudioFor(
        buildReminderSpeech(title: taskTitle, spokenName: null),
      );
    }
  }

  Future<void> syncScheduledTasks(
    List<ScheduledTask> tasks, {
    VoiceService? voiceService,
    String? spokenName,
    String? userName,
  }) async {
    if (!_initialized || _plugin == null) return;
    try {
      final pending = await _plugin!.pendingNotificationRequests();
      for (final req in pending) {
        if (req.id < 90000) {
          await _plugin!.cancel(req.id);
        }
      }
      final keepAlarmIds = <int>{};
      int count = 0;
      final cleanUser = (userName ?? spokenName ?? '').trim();

      for (final task in tasks) {
        if (!task.isActive || task.isCompleted || task.triggerType != 'time') {
          continue;
        }
        final parts = (task.timeOfDay ?? '08:30').split(':');
        final hour = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 8) : 8;
        final minute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 30) : 30;
        final baseId = task.id.hashCode.abs() % 50000;
        keepAlarmIds.add(baseId);
        final noteText = TimeFormatter.formatEmbeddedTimes(task.description);
        final speechText =
            buildReminderSpeech(title: task.title, spokenName: spokenName);

        String? cachedAudio;
        if (voiceService != null) {
          final res = await voiceService.precacheAudioWithRetry(
            speechText,
            timeout: const Duration(seconds: 6),
            maxAttempts: 2,
          );
          cachedAudio = res.audioPath;
        }

        final cron = (task.cronExpression ?? '').trim().toLowerCase();
        final dow = (task.dayOfWeek ?? '').trim().toLowerCase();
        final isWeekdays = task.scheduleType == 'weekdays' ||
            dow == 'weekdays' ||
            dow == 'mon-fri' ||
            cron.endsWith('1-5') ||
            cron.endsWith('mon-fri');

        if (isWeekdays) {
          DateTime? earliestFire;
          for (int wd = DateTime.monday; wd <= DateTime.friday; wd++) {
            final nextTz = _nextWeekdayTime(wd, hour, minute);
            final dtLocal = DateTime(
              nextTz.year,
              nextTz.month,
              nextTz.day,
              nextTz.hour,
              nextTz.minute,
            );
            if (earliestFire == null || dtLocal.isBefore(earliestFire)) {
              earliestFire = dtLocal;
            }
            count++;
          }
          if (earliestFire != null) {
            await AlarmAudioService.scheduleAlarm(
              alarmId: baseId,
              fireAt: earliestFire,
              taskTitle: task.title,
              note: noteText,
              userName: cleanUser,
              notifId: 100000 + baseId,
              audioPath: cachedAudio,
              speechText: speechText,
              voiceId: voiceService?.selectedVoiceId,
              readAloud: voiceService?.readUpdatesAloud ?? true,
              channelKey: 'task_${task.id}',
              mode: 'weekdays',
              taskId: task.id,
              hour: hour,
              minute: minute,
            );
          }
        } else if (task.scheduleType == 'weekly') {
          final targetDay = _parseWeekday(dow);
          final nextTz = _nextWeekdayTime(targetDay, hour, minute);
          await AlarmAudioService.scheduleAlarm(
            alarmId: baseId,
            fireAt: DateTime(
              nextTz.year,
              nextTz.month,
              nextTz.day,
              nextTz.hour,
              nextTz.minute,
            ),
            taskTitle: task.title,
            note: noteText,
            userName: cleanUser,
            notifId: 100000 + baseId,
            audioPath: cachedAudio,
            speechText: speechText,
            voiceId: voiceService?.selectedVoiceId,
            readAloud: voiceService?.readUpdatesAloud ?? true,
            channelKey: 'task_${task.id}',
            mode: 'weekly',
            taskId: task.id,
            hour: hour,
            minute: minute,
          );
          count++;
        } else if (task.scheduleType == 'one_off') {
          final nextTz = _nextDailyTime(hour, minute);
          await AlarmAudioService.scheduleAlarm(
            alarmId: baseId,
            fireAt: DateTime(
              nextTz.year,
              nextTz.month,
              nextTz.day,
              nextTz.hour,
              nextTz.minute,
            ),
            taskTitle: task.title,
            note: noteText,
            userName: cleanUser,
            notifId: 100000 + baseId,
            audioPath: cachedAudio,
            speechText: speechText,
            voiceId: voiceService?.selectedVoiceId,
            readAloud: voiceService?.readUpdatesAloud ?? true,
            channelKey: 'task_${task.id}',
            mode: 'one_off',
            taskId: task.id,
          );
          count++;
        } else {
          final nextTz = _nextDailyTime(hour, minute);
          await AlarmAudioService.scheduleAlarm(
            alarmId: baseId,
            fireAt: DateTime(
              nextTz.year,
              nextTz.month,
              nextTz.day,
              nextTz.hour,
              nextTz.minute,
            ),
            taskTitle: task.title,
            note: noteText,
            userName: cleanUser,
            notifId: 100000 + baseId,
            audioPath: cachedAudio,
            speechText: speechText,
            voiceId: voiceService?.selectedVoiceId,
            readAloud: voiceService?.readUpdatesAloud ?? true,
            channelKey: 'task_${task.id}',
            mode: 'daily',
            taskId: task.id,
            hour: hour,
            minute: minute,
          );
          count++;
        }
      }

      await AlarmAudioService.cancelAllTrackedTaskAlarmsExcept(keepAlarmIds);
      _scheduledCount = count;
      _lastSyncedAt = DateTime.now();
      notifyListeners();
    } catch (_) {}
  }

  tz.TZDateTime _nextDailyTime(int hour, int minute) {
    final now = tz.TZDateTime.now(tz.local);
    var scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);
    if (!scheduled.isAfter(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }

  tz.TZDateTime _nextWeekdayTime(int weekday, int hour, int minute) {
    var scheduled = _nextDailyTime(hour, minute);
    while (scheduled.weekday != weekday) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }

  int _parseWeekday(String dow) {
    switch (dow) {
      case 'tue':
        return DateTime.tuesday;
      case 'wed':
        return DateTime.wednesday;
      case 'thu':
        return DateTime.thursday;
      case 'fri':
        return DateTime.friday;
      case 'sat':
        return DateTime.saturday;
      case 'sun':
        return DateTime.sunday;
      default:
        return DateTime.monday;
    }
  }

  Future<void> cancelTodoReminder(
    String todoId, {
    String? todoTitle,
    VoiceService? voiceService,
    String? spokenName,
  }) async {
    if (_skipPlatformInit || kIsWeb) return;
    final alarmId = 200000 + (todoId.hashCode.abs() % 290000);
    if (_plugin != null && _initialized) {
      try {
        await _plugin!.cancel(alarmId);
        await _plugin!.cancel(100000 + alarmId);
      } catch (_) {}
    }
    await AlarmAudioService.cancelAlarm(
      alarmId,
      taskId: todoId,
      channelKey: 'todo_$todoId',
    );
    if (voiceService != null &&
        todoTitle != null &&
        todoTitle.trim().isNotEmpty) {
      await voiceService.deleteCachedAudioFor(
        buildReminderSpeech(title: todoTitle, spokenName: spokenName),
      );
      await voiceService.deleteCachedAudioFor(
        buildReminderSpeech(title: todoTitle, spokenName: null),
      );
    }
  }

  Future<bool> scheduleTodoReminder(
    TodoItem todo, {
    VoiceService? voiceService,
    String? spokenName,
    String? userName,
    String fallbackTime = '09:00',
  }) async {
    final alarmId = 200000 + (todo.id.hashCode.abs() % 290000);
    if (todo.done || !todo.reminderEnabled || todo.dueDateParsed == null) {
      await cancelTodoReminder(todo.id);
      return false;
    }
    final due = todo.dueDateParsed!;
    final hhmm =
        (todo.reminderTime != null && todo.reminderTime!.trim().isNotEmpty)
            ? todo.reminderTime!.trim()
            : ((todo.dueTime != null && todo.dueTime!.trim().isNotEmpty)
                ? todo.dueTime!.trim()
                : fallbackTime);
    final parts = hhmm.split(':');
    final hh = int.tryParse(parts[0]) ?? 9;
    final mm = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    final fireAt = DateTime(due.year, due.month, due.day, hh, mm);
    if (!fireAt.isAfter(DateTime.now())) {
      return false;
    }
    if (_skipPlatformInit || kIsWeb) return true;
    final cleanSpoken = (spokenName ?? '').trim();
    final cleanUser = (userName ?? '').trim();
    final speechText =
        buildReminderSpeech(title: todo.title, spokenName: cleanSpoken);
    String? audioPath;
    if (voiceService != null) {
      final res = await voiceService.precacheAudioWithRetry(
        speechText,
        timeout: const Duration(seconds: 6),
        maxAttempts: 2,
      );
      audioPath = res.audioPath;
    }
    await AlarmAudioService.scheduleAlarm(
      alarmId: alarmId,
      fireAt: fireAt,
      taskTitle: todo.title,
      note: todo.notes ?? todo.title,
      userName: cleanUser.isNotEmpty ? cleanUser : cleanSpoken,
      notifId: 100000 + alarmId,
      audioPath: audioPath,
      speechText: speechText,
      voiceId: voiceService?.selectedVoiceId,
      readAloud: voiceService?.readUpdatesAloud ?? true,
      channelKey: 'todo_${todo.id}',
      mode: 'one_off',
      taskId: todo.id,
    );
    return true;
  }

  /// Optional lightweight counters used in tests to confirm cancel-before-schedule
  /// behavior with zero duplicate alarms.
  @visibleForTesting
  int debugChatScheduleCount = 0;
  @visibleForTesting
  int debugChatCancelCount = 0;
  @visibleForTesting
  DateTime? lastScheduledChatFireAt;

  /// Schedules a chat-created reminder (`create_reminder`) through the exact same
  /// unified native foreground-service + ElevenLabs spoken pipeline.
  Future<bool> scheduleChatReminder({
    required String reminderId,
    required String title,
    String? dueDateIsoOrYmd,
    VoiceService? voiceService,
    String? spokenName,
    String? userName,
    String fallbackTime = '09:00',
    bool allowImmediateFallback = true,
    DateTime? nowOverride,
  }) async {
    final alarmId = 300000 + (reminderId.hashCode.abs() % 190000);
    DateTime? fireAt;
    final raw = (dueDateIsoOrYmd ?? '').trim();
    final now = (nowOverride ?? DateTime.now()).toLocal();
    if (raw.isNotEmpty) {
      final hasClockTime = RegExp(r'\d{1,2}:\d{2}').hasMatch(raw);
      final normalized = raw.replaceFirst(' ', 'T');
      final parsed = DateTime.tryParse(normalized) ??
          TimeFormatter.parseReminderDue(raw, now: now);
      if (parsed != null) {
        final local = parsed.isUtc ? parsed.toLocal() : parsed;
        if (hasClockTime) {
          fireAt = local;
        } else {
          final fbParts = fallbackTime.split(':');
          final hh = int.tryParse(fbParts[0]) ?? 9;
          final mm = fbParts.length > 1 ? (int.tryParse(fbParts[1]) ?? 0) : 0;
          fireAt = DateTime(local.year, local.month, local.day, hh, mm);
          if (allowImmediateFallback &&
              !fireAt.isAfter(now) &&
              local.year == now.year &&
              local.month == now.month &&
              local.day == now.day) {
            fireAt = now.add(const Duration(minutes: 1));
          }
        }
      } else if (!allowImmediateFallback) {
        return false;
      }
    }
    if (fireAt == null) {
      if (!allowImmediateFallback) return false;
      fireAt = now.add(const Duration(minutes: 1));
    }
    // Never schedule or immediately ring a past reminder.
    if (!fireAt.isAfter(now)) {
      return false;
    }

    // Always cancel any existing alarm for this reminder ID first to prevent duplicates.
    await cancelChatReminder(
      reminderId,
      title: title,
      voiceService: voiceService,
      spokenName: spokenName,
    );

    debugChatScheduleCount++;
    lastScheduledChatFireAt = fireAt;

    final cleanSpoken = (spokenName ?? '').trim();
    final cleanUser = (userName ?? '').trim();
    final speechText =
        buildReminderSpeech(title: title, spokenName: cleanSpoken);
    String? audioPath;
    if (voiceService != null) {
      final res = await voiceService.precacheAudioWithRetry(
        speechText,
        timeout: const Duration(seconds: 6),
        maxAttempts: 2,
      );
      audioPath = res.audioPath;
    }
    if (_skipPlatformInit || kIsWeb) return true;
    await AlarmAudioService.scheduleAlarm(
      alarmId: alarmId,
      fireAt: fireAt,
      taskTitle: title,
      note: title,
      userName: cleanUser.isNotEmpty ? cleanUser : cleanSpoken,
      notifId: 100000 + alarmId,
      audioPath: audioPath,
      speechText: speechText,
      voiceId: voiceService?.selectedVoiceId,
      readAloud: voiceService?.readUpdatesAloud ?? true,
      channelKey: 'rem_$reminderId',
      mode: 'one_off',
      taskId: reminderId,
    );
    return true;
  }

  Future<void> cancelChatReminder(
    String reminderId, {
    String? title,
    VoiceService? voiceService,
    String? spokenName,
  }) async {
    debugChatCancelCount++;
    if (_skipPlatformInit || kIsWeb) return;
    final alarmId = 300000 + (reminderId.hashCode.abs() % 190000);
    if (_plugin != null && _initialized) {
      try {
        await _plugin!.cancel(alarmId);
        await _plugin!.cancel(100000 + alarmId);
      } catch (_) {}
    }
    await AlarmAudioService.cancelAlarm(
      alarmId,
      taskId: reminderId,
      channelKey: 'rem_$reminderId',
    );
    if (voiceService != null && title != null && title.trim().isNotEmpty) {
      await voiceService.deleteCachedAudioFor(
        buildReminderSpeech(title: title, spokenName: spokenName),
      );
      await voiceService.deleteCachedAudioFor(
        buildReminderSpeech(title: title, spokenName: null),
      );
    }
  }

  Future<void> cancelAllNotifications() async {
    if (_skipPlatformInit || kIsWeb) return;
    await AlarmAudioService.cancelAllScheduledAlarms();
    if (_plugin == null) return;
    try {
      await _plugin!.cancelAll();
      _scheduledCount = 0;
      notifyListeners();
    } catch (_) {}
  }
}
