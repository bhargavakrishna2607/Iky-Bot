import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'local_db_service.dart';
import 'safe_logger.dart';
import 'secret_store_service.dart';
import 'voice_service.dart';

const String ikyAlarmPrefsPrefix = 'iky_alarm_meta_';
const String ikyActiveTaskAlarmIdsKey = 'iky_active_task_alarm_ids';
const String ikySafetyNetRemindersKey = 'iky_safety_net_reminders_v1';
const MethodChannel _ikySystemChannel = MethodChannel('iky/system');

String buildReminderNotificationBody({
  required String taskTitle,
  String? note,
  String? userName,
}) {
  final cleanTitle = taskTitle.trim();
  final cleanNote = (note ?? '').trim();
  final cleanName = (userName ?? '').trim();
  final useNote =
      cleanNote.isNotEmpty && cleanNote.toLowerCase() != cleanTitle.toLowerCase();
  final lead = useNote ? cleanNote : cleanTitle;
  if (cleanName.isNotEmpty) {
    return "$lead — it's time, $cleanName.";
  }
  return "$lead — it's time.";
}

String buildReminderChatLine({
  required String taskTitle,
  String? note,
}) {
  final cleanTitle = taskTitle.trim();
  final cleanNote = (note ?? '').trim();
  if (cleanNote.isNotEmpty && cleanNote.toLowerCase() != cleanTitle.toLowerCase()) {
    return 'Reminder: $cleanTitle - $cleanNote';
  }
  return 'Reminder: $cleanTitle';
}

List<AndroidNotificationAction> reminderNotificationActions() {
  return const [
    AndroidNotificationAction(
      'done',
      'Done',
      showsUserInterface: false,
      cancelNotification: true,
    ),
    AndroidNotificationAction(
      'snooze_10',
      'Snooze 10 min',
      showsUserInterface: false,
      cancelNotification: true,
    ),
  ];
}

@pragma('vm:entry-point')
void ikyBackgroundNotificationActionHandler(NotificationResponse response) {
  ikyHandleNotificationAction(response);
}

@pragma('vm:entry-point')
Future<void> ikyHandleNotificationAction(
  NotificationResponse response, {
  Future<void> Function()? onDoneUiRefresh,
  Future<void> Function()? onOpenChatTap,
}) async {
  try {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();

    final actionId = response.actionId ?? '';
    final rawPayload = response.payload ?? '';
    Map<String, dynamic> data = {};
    if (rawPayload.startsWith('{')) {
      try {
        data = Map<String, dynamic>.from(jsonDecode(rawPayload) as Map);
      } catch (_) {}
    }

    final taskId = (data['task_id'] ?? '').toString();
    final taskTitle = (data['task_title'] ?? 'Reminder').toString();
    final note = (data['note'] ?? '').toString();
    final userName = (data['user_name'] ?? '').toString();
    final audioPath = (data['audio_path'] ?? '').toString();
    final alarmId = (data['alarm_id'] as num?)?.toInt() ?? 95001;
    final notifId = response.id ?? (data['notif_id'] as num?)?.toInt();

    final plugin = FlutterLocalNotificationsPlugin();
    if (notifId != null && (actionId == 'done' || actionId == 'snooze_10')) {
      try {
        await plugin.cancel(notifId);
      } catch (_) {}
    }

    if (actionId == 'done') {
      final db = LocalDbService();
      try {
        await db.initialize();
        if (taskId.isNotEmpty) {
          await db.markTaskCompleted(
            taskId,
            caller: 'NotificationAction.Done',
            reason: 'User tapped Done',
          );
          await AlarmAudioService.cancelAlarm(taskId.hashCode.abs() % 50000);
        } else {
          await db.recordTaskAuditEvent(
            taskId: 'quick_$alarmId',
            title: taskTitle,
            action: 'done',
            caller: 'NotificationAction.Done',
            reason: 'User tapped Done on one-shot reminder',
          );
        }
      } finally {
        await db.close();
      }
      await AlarmAudioService.removeSafetyNetEntry(taskId.isNotEmpty ? taskId : 'alarm_$alarmId');
      await onDoneUiRefresh?.call();
      return;
    }

    if (actionId == 'snooze_10') {
      final snoozeTime = DateTime.now().add(const Duration(minutes: 10));
      final snoozeAlarmId = 80000 + ((taskId.isNotEmpty ? taskId.hashCode : alarmId).abs() % 9000);
      await AlarmAudioService.initialize();
      await AlarmAudioService.scheduleAlarm(
        alarmId: snoozeAlarmId,
        fireAt: snoozeTime,
        taskTitle: taskTitle,
        note: note,
        userName: userName,
        notifId: 100000 + snoozeAlarmId,
        audioPath: audioPath.isNotEmpty ? audioPath : null,
        mode: 'one_off',
        taskId: taskId,
      );
      final db = LocalDbService();
      try {
        await db.initialize();
        await db.recordTaskAuditEvent(
          taskId: taskId.isNotEmpty ? taskId : 'quick_$alarmId',
          title: taskTitle,
          action: 'snooze',
          caller: 'NotificationAction.Snooze10',
          reason: 'Snoozed 10 min from notification',
        );
      } finally {
        await db.close();
      }
      return;
    }

    await onOpenChatTap?.call();
  } catch (e) {
    SafeLogger.warn('NotificationAction', 'warning: ${e.runtimeType}');
  }
}

@pragma('vm:entry-point')
Future<void> ikySynthesizeMissingReminderMp3() async {
  String? resolvedPath;
  const ch = MethodChannel('iky/headless_tts');
  try {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    final req = await ch.invokeMapMethod<String, dynamic>('getSynthesizeRequest');
    final speechText = (req?['speechText'] ?? '').toString().trim();
    final voiceId = (req?['voiceId'] ?? '').toString().trim();
    if (speechText.isNotEmpty) {
      final secrets = SecretStoreService();
      await secrets.initialize();
      final voice = VoiceService(secrets, skipPlatformInit: false);
      final res = await voice.precacheAudioWithRetry(
        speechText,
        voiceId: voiceId.isEmpty ? null : voiceId,
        timeout: const Duration(seconds: 6),
        maxAttempts: 2,
      );
      resolvedPath = res.audioPath;
    }
  } catch (e) {
    SafeLogger.warn('HeadlessTTS', 'failed: ${e.runtimeType}');
  } finally {
    try {
      await ch.invokeMethod<void>(
        'reportSynthesizeResult',
        {'audioPath': resolvedPath ?? ''},
      );
    } catch (_) {}
  }
}

@pragma('vm:entry-point')
Future<void> ikySpokenAlarmEntry(int alarmId, Map<String, dynamic> params) async {
  await AlarmAudioService.fireReminderFromParams(
    alarmId,
    params,
    caller: 'ikySpokenAlarmEntry',
  );
}

class AlarmAudioService {
  static bool _initialized = false;

  static Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    try {
      await AndroidAlarmManager.initialize();
      _initialized = true;
    } catch (e) {
      SafeLogger.warn('AlarmAudio', 'init skipped: ${e.runtimeType}');
    }
  }

  static Future<void> fireReminderFromParams(
    int alarmId,
    Map<String, dynamic> params, {
    String caller = 'ikySpokenAlarmEntry',
  }) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();

      final taskId = (params['task_id'] ?? '').toString();
      final taskTitle = (params['task_title'] ?? params['title'] ?? 'Reminder').toString();
      final note = (params['note'] ?? params['body'] ?? '').toString();
      final userName = (params['user_name'] ?? '').toString();
      final audioPath = params['audio_path']?.toString();
      final mode = (params['mode'] ?? 'one_off').toString();
      final notifId =
          (params['notif_id'] as num?)?.toInt() ?? (100000 + (alarmId.abs() % 89000));

      final bodyText = buildReminderNotificationBody(
        taskTitle: taskTitle,
        note: note,
        userName: userName,
      );
      final payloadJson = jsonEncode({
        'open_chat': true,
        'task_id': taskId,
        'task_title': taskTitle,
        'note': note,
        'user_name': userName,
        'audio_path': audioPath ?? '',
        'alarm_id': alarmId,
        'notif_id': notifId,
      });

      final db = LocalDbService();
      try {
        await db.initialize();
        final safetyKey = taskId.isNotEmpty ? taskId : 'alarm_$alarmId';
      final fireAtMs = (params['fire_at_ms'] as num?)?.toInt() ?? 0;

      // Verify against DB + tombstones BEFORE notifying or re-arming!
      if (taskId.isNotEmpty && !(await db.isReminderAllowedToFire(taskId))) {
        await removeSafetyNetEntry(safetyKey);
        await removeSafetyNetEntry('alarm_$alarmId');
        await cancelAlarm(alarmId, taskId: taskId);
        await db.recordTaskAuditEvent(
          taskId: taskId,
          title: taskTitle,
          action: 'blocked_ghost',
          caller: caller,
          reason: 'Deleted or inactive in DB; ghost suppressed',
        );
        return;
      }

      if (fireAtMs > 0) {
        final occId = '${safetyKey}_$fireAtMs';
        final claimed = await db.claimOccurrenceIfUnfired(
          occId,
          reminderId: safetyKey,
          fireAtMs: fireAtMs,
        );
        if (!claimed) {
          await markSafetyNetFired(safetyKey);
          return;
        }
      }

      final plugin = FlutterLocalNotificationsPlugin();
      const initSettings = InitializationSettings(
        android: AndroidInitializationSettings('ic_stat_iky'),
      );
      await plugin.initialize(
        initSettings,
        onDidReceiveBackgroundNotificationResponse:
            ikyBackgroundNotificationActionHandler,
      );
      await plugin.show(
        notifId,
        'Reminder',
        bodyText,
        NotificationDetails(
          android: AndroidNotificationDetails(
            'iky_reminders',
            'Iky Reminders & Briefings',
            channelDescription: 'Scheduled reminders and daily briefings.',
            importance: Importance.max,
            priority: Priority.high,
            ticker: 'Iky reminder',
            actions: reminderNotificationActions(),
          ),
        ),
        payload: payloadJson,
      );

      await db.appendSystemChatMessage(
        text: buildReminderChatLine(taskTitle: taskTitle, note: note),
      );

      if (taskId.isNotEmpty) {
        if (mode == 'one_off') {
          await db.markTaskCompleted(
            taskId,
            caller: caller,
            reason: 'One-time reminder fired',
          );
        } else {
          await db.markTaskRan(taskId, caller: caller);
        }
      } else {
        await db.recordTaskAuditEvent(
          taskId: 'alarm_$alarmId',
          title: taskTitle,
          action: 'fire',
          caller: caller,
          reason: 'Spoken reminder fired',
        );
      }

      await markSafetyNetFired(safetyKey);

      final hour = (params['hour'] as num?)?.toInt();
      final minute = (params['minute'] as num?)?.toInt();
      final stillAllowedToRearm =
          taskId.isEmpty || await db.isReminderAllowedToFire(taskId);
      if (hour != null &&
          minute != null &&
          mode != 'one_off' &&
          stillAllowedToRearm) {
        final now = DateTime.now();
        var next = DateTime(now.year, now.month, now.day, hour, minute)
            .add(const Duration(days: 1));
        if (mode == 'weekdays') {
          while (next.weekday > DateTime.friday) {
            next = next.add(const Duration(days: 1));
          }
        } else if (mode == 'weekly') {
          next = DateTime(now.year, now.month, now.day, hour, minute)
              .add(const Duration(days: 7));
        }
        await scheduleAlarm(
          alarmId: alarmId,
          fireAt: next,
          taskTitle: taskTitle,
          note: note,
          userName: userName,
          notifId: notifId,
          audioPath: audioPath,
          mode: mode,
          taskId: taskId,
          hour: hour,
          minute: minute,
        );
      }

      final prefs = await SharedPreferences.getInstance();
      final readAloud = prefs.getBool('iky_read_updates_aloud') ?? true;
      if (!readAloud) {
        await db.recordTaskAuditEvent(
          taskId: taskId.isNotEmpty ? taskId : 'alarm_$alarmId',
          title: taskTitle,
          action: 'audio_skip',
          caller: caller,
          reason: 'Spoken updates disabled in Settings',
        );
        await db.appendSystemChatMessage(
          text: "Voice couldn't play: Spoken updates are turned off in Settings.",
        );
      } else {
        String? playablePath = audioPath;
        bool hasFile = playablePath != null &&
            playablePath.isNotEmpty &&
            await File(playablePath).exists();
        String failReason = 'Cached voice clip missing or offline';

        if (!hasFile) {
          final speechText = (params['speech_text'] ?? '').toString().trim();
          final voiceId = (params['voice_id'] ?? '').toString().trim();
          if (speechText.isNotEmpty) {
            final secrets = SecretStoreService();
            await secrets.initialize();
            final voice = VoiceService(secrets, skipPlatformInit: false);
            final synth = await voice.precacheAudioWithRetry(
              speechText,
              voiceId: voiceId.isEmpty ? null : voiceId,
              timeout: const Duration(seconds: 6),
              maxAttempts: 2,
            );
            if (synth.audioPath != null &&
                await File(synth.audioPath!).exists()) {
              playablePath = synth.audioPath;
              hasFile = true;
            } else {
              failReason = synth.reason;
            }
          }
        }

        if (hasFile && playablePath != null) {
          await VoiceService.playCachedFileInBackground(playablePath);
        } else {
          await db.recordTaskAuditEvent(
            taskId: taskId.isNotEmpty ? taskId : 'alarm_$alarmId',
            title: taskTitle,
            action: 'audio_skip',
            caller: caller,
            reason: failReason,
          );
          await db.appendSystemChatMessage(
            text: "Voice couldn't play: $failReason.",
          );
        }
      }
      } finally {
        await db.close();
      }
    } catch (e) {
      SafeLogger.warn('AlarmAudio', 'fireReminder warning: ${e.runtimeType}');
    }
  }

  static Future<void> scheduleAlarm({
    required int alarmId,
    required DateTime fireAt,
    required String taskTitle,
    String note = '',
    String userName = '',
    required int notifId,
    String? audioPath,
    String? speechText,
    String? voiceId,
    bool readAloud = true,
    String? channelKey,
    String mode = 'one_off',
    String? taskId,
    int? hour,
    int? minute,
  }) async {
    if (kIsWeb) return;
    await initialize();

    final safeAudioPath = audioPath ?? '';
    final chKey = (channelKey != null && channelKey.trim().isNotEmpty)
        ? channelKey.trim()
        : ((taskId != null && taskId.isNotEmpty) ? taskId : 'alarm_$alarmId');
    final params = <String, dynamic>{
      'alarm_id': alarmId,
      'fire_at_ms': fireAt.millisecondsSinceEpoch,
      'task_title': taskTitle,
      'note': note,
      'user_name': userName,
      'notif_id': notifId,
      'audio_path': safeAudioPath,
      'speech_text': (speechText ?? '').trim(),
      'voice_id': (voiceId ?? '').trim(),
      'read_aloud': readAloud,
      'channel_key': chKey,
      'mode': mode,
      if (taskId != null && taskId.isNotEmpty) 'task_id': taskId,
      if (hour != null) 'hour': hour,
      if (minute != null) 'minute': minute,
    };

    bool nativeScheduled = false;
    try {
      nativeScheduled = await _ikySystemChannel.invokeMethod<bool>(
            'scheduleNativeReminder',
            {'payloadJson': jsonEncode(params)},
          ) ??
          false;
    } catch (_) {
      nativeScheduled = false;
    }

    try {
      if (!nativeScheduled && _initialized) {
        await AndroidAlarmManager.cancel(alarmId);
        await AndroidAlarmManager.oneShotAt(
          fireAt,
          alarmId,
          ikySpokenAlarmEntry,
          exact: true,
          wakeup: true,
          rescheduleOnReboot: true,
          params: params,
        );
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$ikyAlarmPrefsPrefix$alarmId', safeAudioPath);
      if (mode != 'one_off') {
        final existing =
            prefs.getStringList(ikyActiveTaskAlarmIdsKey) ?? <String>[];
        final keyStr = alarmId.toString();
        if (!existing.contains(keyStr)) {
          await prefs
              .setStringList(ikyActiveTaskAlarmIdsKey, [...existing, keyStr]);
        }
      }

      // Register WorkManager safety-net backup record
      await _upsertSafetyNetEntry(
        key: (taskId != null && taskId.isNotEmpty) ? taskId : 'alarm_$alarmId',
        alarmId: alarmId,
        fireAtMs: fireAt.millisecondsSinceEpoch,
        params: params,
      );
    } catch (e) {
      SafeLogger.warn('AlarmAudio', 'scheduleAlarm warning: ${e.runtimeType}');
    }
  }

  static Future<void> _upsertSafetyNetEntry({
    required String key,
    required int alarmId,
    required int fireAtMs,
    required Map<String, dynamic> params,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(ikySafetyNetRemindersKey);
      final map = raw != null && raw.isNotEmpty
          ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
          : <String, dynamic>{};
      map[key] = {
        'alarm_id': alarmId,
        'fire_at_ms': fireAtMs,
        'fired': false,
        'params': params,
      };
      await prefs.setString(ikySafetyNetRemindersKey, jsonEncode(map));
    } catch (_) {}
  }

  static Future<void> markSafetyNetFired(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(ikySafetyNetRemindersKey);
      if (raw == null || raw.isEmpty) return;
      final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (map[key] is Map) {
        final ent = Map<String, dynamic>.from(map[key] as Map);
        ent['fired'] = true;
        map[key] = ent;
        await prefs.setString(ikySafetyNetRemindersKey, jsonEncode(map));
      }
    } catch (_) {}
  }

  static Future<void> removeSafetyNetEntry(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(ikySafetyNetRemindersKey);
      if (raw == null || raw.isEmpty) return;
      final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (map.remove(key) != null) {
        await prefs.setString(ikySafetyNetRemindersKey, jsonEncode(map));
      }
    } catch (_) {}
  }

  /// Safety net called periodically by WorkManager to catch any reminder missed by OS doze.
  static Future<void> checkDueSafetyNet() async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(ikySafetyNetRemindersKey);
      if (raw == null || raw.isEmpty) return;
      final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      const graceWindowMs = 30 * 60 * 1000;

      for (final entry in map.entries.toList()) {
        if (entry.value is! Map) continue;
        final item = Map<String, dynamic>.from(entry.value as Map);
        final fired = item['fired'] == true;
        final fireAtMs = (item['fire_at_ms'] as num?)?.toInt() ?? 0;
        if (!fired && fireAtMs > 0 && fireAtMs <= nowMs && (nowMs - fireAtMs) <= graceWindowMs) {
          final alarmId = (item['alarm_id'] as num?)?.toInt() ?? 95001;
          final params = Map<String, dynamic>.from(item['params'] as Map? ?? {});
          await fireReminderFromParams(
            alarmId,
            params,
            caller: 'WorkManagerSafetyNet',
          );
        } else if (fired || (fireAtMs > 0 && (nowMs - fireAtMs) > graceWindowMs)) {
          await removeSafetyNetEntry(entry.key);
        }
      }
    } catch (e) {
      SafeLogger.warn('AlarmAudio', 'checkDueSafetyNet warning: ${e.runtimeType}');
    }
  }

  static Future<void> cancelAlarm(
    int alarmId, {
    String? taskId,
    String? channelKey,
  }) async {
    if (kIsWeb) return;
    final cleanTaskId = (taskId ?? '').trim();
    final snoozeId =
        80000 + ((cleanTaskId.isNotEmpty ? cleanTaskId.hashCode : alarmId).abs() % 9000);
    try {
      await _ikySystemChannel.invokeMethod<bool>(
        'cancelNativeReminder',
        {
          'alarmId': alarmId,
          'channelKey': channelKey,
          if (cleanTaskId.isNotEmpty) 'taskId': cleanTaskId,
        },
      );
      if (cleanTaskId.isNotEmpty) {
        await _ikySystemChannel.invokeMethod<bool>(
          'markNativeTombstone',
          {'taskId': cleanTaskId},
        );
      }
      await _ikySystemChannel.invokeMethod<bool>(
        'cancelNativeReminder',
        {'alarmId': snoozeId, 'channelKey': channelKey},
      );
    } catch (_) {}
    await removeSafetyNetEntry('alarm_$alarmId');
    await removeSafetyNetEntry('alarm_$snoozeId');
    if (cleanTaskId.isNotEmpty) {
      await removeSafetyNetEntry(cleanTaskId);
      await removeSafetyNetEntry('task_$cleanTaskId');
      await removeSafetyNetEntry('todo_$cleanTaskId');
      await removeSafetyNetEntry('rem_$cleanTaskId');
    }
    if (!_initialized) return;
    try {
      await AndroidAlarmManager.cancel(alarmId);
      await AndroidAlarmManager.cancel(snoozeId);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$ikyAlarmPrefsPrefix$alarmId');
      await prefs.remove('$ikyAlarmPrefsPrefix$snoozeId');
      final existing =
          prefs.getStringList(ikyActiveTaskAlarmIdsKey) ?? <String>[];
      final keyStr = alarmId.toString();
      final snoozeStr = snoozeId.toString();
      if (existing.contains(keyStr) || existing.contains(snoozeStr)) {
        await prefs.setStringList(
          ikyActiveTaskAlarmIdsKey,
          existing.where((id) => id != keyStr && id != snoozeStr).toList(),
        );
      }
    } catch (_) {}
  }

  /// Reconciles SafetyNet & native `ReminderStore` alarms against SQLite
  /// active items (`tasks`, `todos`, `reminders`), cancelling orphan alarms
  /// without ever deleting user DB rows.
  static Future<List<String>> reconcileWithDatabase(
    LocalDbService db, {
    bool skipPlatformChannel = false,
  }) async {
    final cancelled = <String>[];
    if (kIsWeb) return cancelled;
    try {
      final tasks = await db.listTasks();
      final todos = await db.listTodos();
      final reminders = await db.listReminders();

      final validTaskIds = <String>{};
      final validAlarmIds = <int>{};

      for (final t in tasks) {
        if (t.isActive && !t.isCompleted && t.triggerType == 'time') {
          validTaskIds.add(t.id);
          validAlarmIds.add(t.id.hashCode.abs() % 50000);
        }
      }
      for (final td in todos) {
        if (!td.done && td.reminderEnabled && td.dueDateParsed != null) {
          validTaskIds.add(td.id);
          validAlarmIds.add(200000 + (td.id.hashCode.abs() % 290000));
        }
      }
      for (final r in reminders) {
        final done = r['is_completed'] == 1 || r['is_completed'] == true;
        final id = (r['id'] ?? '').toString();
        if (!done && id.isNotEmpty) {
          validTaskIds.add(id);
          validAlarmIds.add(300000 + (id.hashCode.abs() % 190000));
        }
      }

      // 1. Clean stale/orphan SafetyNet SharedPreferences entries
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(ikySafetyNetRemindersKey);
      if (raw != null && raw.isNotEmpty) {
        final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        bool changed = false;
        for (final key in map.keys.toList()) {
          final item = map[key] is Map
              ? Map<String, dynamic>.from(map[key] as Map)
              : const <String, dynamic>{};
          final params = item['params'] is Map
              ? Map<String, dynamic>.from(item['params'] as Map)
              : const <String, dynamic>{};
          final tid = (params['task_id'] ?? '').toString();
          final aid = (item['alarm_id'] as num?)?.toInt() ?? 0;
          final fireAtMs = (item['fire_at_ms'] as num?)?.toInt() ?? 0;
          final isLiveQuickTest =
              tid.isEmpty && (aid == 95001 || aid == 95030) && fireAtMs > nowMs;
          final keep = isLiveQuickTest ||
              (tid.isNotEmpty && validTaskIds.contains(tid)) ||
              (tid.isEmpty && validAlarmIds.contains(aid));
          if (!keep) {
            map.remove(key);
            changed = true;
            cancelled.add('safetynet:$key');
          }
        }
        if (changed) {
          await prefs.setString(ikySafetyNetRemindersKey, jsonEncode(map));
        }
      }

      // 2. Reconcile native Kotlin ReminderStore + PendingIntents + Channels
      if (!skipPlatformChannel) {
        try {
          final nativeCancelled = await _ikySystemChannel.invokeListMethod<String>(
            'reconcileNativeReminders',
            {
              'validTaskIds': validTaskIds.toList(),
              'validAlarmIds': validAlarmIds.toList(),
            },
          );
          if (nativeCancelled != null && nativeCancelled.isNotEmpty) {
            cancelled.addAll(nativeCancelled);
          }
        } catch (_) {}
      }

      if (cancelled.isNotEmpty) {
        SafeLogger.warn(
          'AlarmReconcile',
          'Cancelled ${cancelled.length} orphan alarm(s): ${cancelled.join(', ')}',
        );
      }
    } catch (_) {}
    return cancelled;
  }

  static Future<List<Map<String, dynamic>>> getScheduledAlarmsSnapshot() async {
    if (kIsWeb) return const [];
    try {
      final raw = await _ikySystemChannel
          .invokeMethod<String>('getScheduledAlarmsSnapshot');
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      }
    } catch (_) {}
    return const [];
  }

  static Future<List<Map<String, dynamic>>> getFireLogSnapshot() async {
    if (kIsWeb) return const [];
    try {
      final raw =
          await _ikySystemChannel.invokeMethod<String>('getFireLogSnapshot');
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
              .reversed
              .toList();
        }
      }
    } catch (_) {}
    return const [];
  }

  static Future<void> cancelAllTrackedTaskAlarmsExcept(Set<int> keepIds) async {
    if (kIsWeb) return;
    await initialize();
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing =
          prefs.getStringList(ikyActiveTaskAlarmIdsKey) ?? <String>[];
      final kept = <String>[];
      for (final raw in existing) {
        final id = int.tryParse(raw);
        if (id == null) continue;
        if (keepIds.contains(id)) {
          kept.add(raw);
        } else {
          await cancelAlarm(id);
        }
      }
      await prefs.setStringList(ikyActiveTaskAlarmIdsKey, kept);
    } catch (_) {}
  }

  static Future<void> cancelAllScheduledAlarms() async {
    if (kIsWeb) return;
    try {
      await _ikySystemChannel.invokeMethod<bool>('cancelAllNativeReminders');
    } catch (_) {}
    await initialize();
    if (!_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing =
          prefs.getStringList(ikyActiveTaskAlarmIdsKey) ?? <String>[];
      for (final raw in existing) {
        final id = int.tryParse(raw);
        if (id != null) {
          await AndroidAlarmManager.cancel(id);
          await prefs.remove('$ikyAlarmPrefsPrefix$id');
        }
      }
      await AndroidAlarmManager.cancel(95001);
      await prefs.remove('${ikyAlarmPrefsPrefix}95001');
      await prefs.remove(ikyActiveTaskAlarmIdsKey);
      await prefs.remove(ikySafetyNetRemindersKey);
    } catch (_) {}
  }

  /// Drains pending reminder fire/done/snooze/fallback events written natively
  /// by `ReminderPlaybackService` and `ReminderActionReceiver` into SQLite.
  static Future<int> syncPendingNativeEvents(LocalDbService db) async {
    if (kIsWeb) return 0;
    try {
      final raw = await _ikySystemChannel
          .invokeMethod<String>('consumePendingReminderEvents');
      if (raw == null || raw.trim().isEmpty || raw.trim() == '[]') return 0;
      final list = jsonDecode(raw);
      if (list is! List || list.isEmpty) return 0;
      int applied = 0;
      for (final item in list) {
        if (item is! Map) continue;
        final ev = Map<String, dynamic>.from(item);
        final type = (ev['type'] ?? '').toString();
        final taskId = (ev['task_id'] ?? '').toString();
        final taskTitle = (ev['task_title'] ?? 'Reminder').toString();
        final alarmId = (ev['alarm_id'] as num?)?.toInt() ?? 95001;
        final chatLine = (ev['chat_line'] ?? '').toString();
        final mode = (ev['mode'] ?? 'one_off').toString();

        if (type == 'fired') {
          if (chatLine.isNotEmpty) {
            await db.appendSystemChatMessage(text: chatLine);
          }
          if (taskId.isNotEmpty) {
            final existingTodo = await db.getTodo(taskId);
            if (existingTodo != null) {
              await db.recordTaskAuditEvent(
                taskId: taskId,
                title: taskTitle,
                action: 'fire',
                caller: 'ReminderPlaybackService',
                reason: 'To-do reminder fired',
              );
            } else if (mode == 'one_off') {
              await db.markTaskCompleted(
                taskId,
                caller: 'ReminderPlaybackService',
                reason: 'One-time reminder fired',
              );
            } else {
              await db.markTaskRan(taskId, caller: 'ReminderPlaybackService');
            }
          } else {
            await db.recordTaskAuditEvent(
              taskId: 'alarm_$alarmId',
              title: taskTitle,
              action: 'fire',
              caller: 'ReminderPlaybackService',
              reason: 'Spoken reminder fired',
            );
          }
          await markSafetyNetFired(taskId.isNotEmpty ? taskId : 'alarm_$alarmId');
          applied++;
        } else if (type == 'audio_fallback_note') {
          if (chatLine.isNotEmpty) {
            await db.appendSystemChatMessage(text: chatLine);
            applied++;
          }
        } else if (type == 'action_done') {
          if (taskId.isNotEmpty) {
            final existingTodo = await db.getTodo(taskId);
            if (existingTodo != null) {
              await db.updateTodo(
                taskId,
                done: true,
                caller: 'NotificationAction.Done',
              );
            } else {
              await db.markTaskCompleted(
                taskId,
                caller: 'NotificationAction.Done',
                reason: 'User tapped Done',
              );
            }
          } else {
            await db.recordTaskAuditEvent(
              taskId: 'quick_$alarmId',
              title: taskTitle,
              action: 'done',
              caller: 'NotificationAction.Done',
              reason: 'User tapped Done on one-shot reminder',
            );
          }
          applied++;
        } else if (type == 'action_snooze') {
          await db.recordTaskAuditEvent(
            taskId: taskId.isNotEmpty ? taskId : 'quick_$alarmId',
            title: taskTitle,
            action: 'snooze',
            caller: 'NotificationAction.Snooze10',
            reason: 'Snoozed 10 min from notification',
          );
          applied++;
        }
      }
      return applied;
    } catch (_) {
      return 0;
    }
  }

  static Future<Map<String, dynamic>> getLastReminderStatus() async {
    if (kIsWeb) return const {'status': 'none', 'reason': 'No reminder fired yet'};
    try {
      final res = await _ikySystemChannel
          .invokeMapMethod<String, dynamic>('getLastReminderStatus');
      return res ?? const {'status': 'none', 'reason': 'No reminder fired yet'};
    } catch (_) {
      return const {'status': 'none', 'reason': 'No reminder fired yet'};
    }
  }

  static Future<Map<String, dynamic>> getReminderVoiceChecklist() async {
    if (kIsWeb) return const {};
    try {
      final res = await _ikySystemChannel
          .invokeMapMethod<String, dynamic>('getReminderVoiceChecklist');
      return res ?? const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<bool> openFixSetting(String method, {Map<String, dynamic>? args}) async {
    if (kIsWeb) return false;
    try {
      return await _ikySystemChannel.invokeMethod<bool>(method, args) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> consumeOpenChatIntent() async {
    if (kIsWeb) return false;
    try {
      return await _ikySystemChannel
              .invokeMethod<bool>('consumeOpenChatIntent') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Reads an encrypted key via the shared async secure-storage accessor,
  /// ensuring alarm/background isolates never rely on compile-time defines.
  static Future<String> readKeyInAlarmIsolate(
    SecretKeyType type, {
    SecretStoreService? secrets,
  }) async {
    final store = secrets ?? SecretStoreService();
    return store.readSecret(type);
  }
}
