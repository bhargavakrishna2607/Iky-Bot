package com.bhargava.iky

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.util.Log
import androidx.core.content.FileProvider
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Calendar

object ReminderStore {
    const val TAG = "IKY_REMINDER"
    private const val PREF_FILE = "iky_native_reminders_v1"
    private const val KEY_REMINDERS = "reminders_map"
    private const val KEY_PENDING_EVENTS = "pending_events_list"
    private const val KEY_LAST_STATUS = "last_reminder_status"
    private const val KEY_TOMBSTONES = "reminder_tombstones_v1"
    private const val KEY_FIRED_OCCURRENCES = "fired_occurrences_v1"
    private const val KEY_FIRE_LOG = "reminder_fire_log_v1"
    const val MAIN_CHANNEL_ID = "iky_reminders"
    const val ACTION_FIRE_REMINDER = "com.bhargava.iky.ACTION_FIRE_REMINDER"
    const val ACTION_DONE = "com.bhargava.iky.ACTION_REMINDER_DONE"
    const val ACTION_SNOOZE_10 = "com.bhargava.iky.ACTION_REMINDER_SNOOZE_10"

    fun saveAndSchedule(context: Context, payload: JSONObject) {
        val alarmId = payload.optInt("alarm_id", 95001)
        val taskId = payload.optString("task_id", "")
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        if (taskId.isNotEmpty()) {
            removeTombstoneLocked(prefs, taskId)
        }
        removeTombstoneLocked(prefs, "alarm_$alarmId")

        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        root.put(alarmId.toString(), payload)
        prefs.edit().putString(KEY_REMINDERS, root.toString()).apply()

        val audioPath = payload.optString("audio_path", "")
        val channelKey = payload.optString("channel_key", alarmId.toString())
        if (audioPath.isNotEmpty() && File(audioPath).exists()) {
            ensurePerReminderChannel(context, channelKey, audioPath)
        }
        scheduleOsAlarm(context, payload)
    }

    fun isTombstoned(context: Context, taskId: String, alarmId: Int): Boolean {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_TOMBSTONES, "{}") ?: "{}"
        val tom = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        if (taskId.isNotEmpty() && tom.has(taskId)) return true
        if (tom.has("alarm_$alarmId")) return true
        return false
    }

    private fun addTombstoneLocked(prefs: android.content.SharedPreferences, id: String) {
        if (id.isBlank()) return
        val raw = prefs.getString(KEY_TOMBSTONES, "{}") ?: "{}"
        val tom = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        tom.put(id, System.currentTimeMillis())
        prefs.edit().putString(KEY_TOMBSTONES, tom.toString()).apply()
    }

    private fun removeTombstoneLocked(prefs: android.content.SharedPreferences, id: String) {
        if (id.isBlank()) return
        val raw = prefs.getString(KEY_TOMBSTONES, "{}") ?: "{}"
        val tom = try { JSONObject(raw) } catch (_: Exception) { return }
        if (tom.has(id)) {
            tom.remove(id)
            prefs.edit().putString(KEY_TOMBSTONES, tom.toString()).apply()
        }
    }

    fun markTombstone(context: Context, id: String) {
        if (id.isBlank()) return
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        addTombstoneLocked(prefs, id)
        // Cancel every armed native reminder or snooze linked to this taskId
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        val toCancel = mutableListOf<Int>()
        for (k in root.keys().asSequence().toList()) {
            val obj = root.optJSONObject(k) ?: continue
            if (obj.optString("task_id", "") == id || "alarm_$k" == id) {
                k.toIntOrNull()?.let { toCancel.add(it) }
            }
        }
        for (aid in toCancel) {
            cancelReminder(context, aid, taskId = id)
        }
    }

    /**
     * Checks tombstones, active native entry presence, and the fired-occurrence
     * ledger before allowing a notification/playback service launch.
     */
    fun shouldAllowFire(
        context: Context,
        alarmId: Int,
        taskId: String,
        scheduledFireAtMs: Long,
        source: String = "AlarmManager",
    ): Boolean {
        if (isTombstoned(context, taskId, alarmId)) {
            appendFireLog(
                context,
                taskId.ifEmpty { "alarm_$alarmId" },
                source,
                "blocked_tombstone",
                "Deleted/tombstoned reminder suppressed"
            )
            cancelReminder(context, alarmId, taskId = taskId.ifEmpty { null })
            return false
        }

        val existing = getPayload(context, alarmId)
        if (taskId.isNotEmpty() && existing == null) {
            appendFireLog(
                context,
                taskId,
                source,
                "blocked_orphan",
                "No native record found; orphan alarm cancelled"
            )
            cancelReminder(context, alarmId, taskId = taskId)
            return false
        }

        val occId = "${taskId.ifEmpty { "alarm_$alarmId" }}_$scheduledFireAtMs"
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val occRaw = prefs.getString(KEY_FIRED_OCCURRENCES, "{}") ?: "{}"
        val occMap = try { JSONObject(occRaw) } catch (_: Exception) { JSONObject() }
        if (scheduledFireAtMs > 0L && occMap.has(occId)) {
            appendFireLog(
                context,
                taskId.ifEmpty { "alarm_$alarmId" },
                source,
                "suppressed_duplicate",
                "Occurrence $occId already fired"
            )
            return false
        }

        if (scheduledFireAtMs > 0L) {
            occMap.put(occId, System.currentTimeMillis())
            val keys = occMap.keys().asSequence().toList()
            if (keys.size > 150) {
                for (oldK in keys.take(keys.size - 150)) {
                    occMap.remove(oldK)
                }
            }
            prefs.edit().putString(KEY_FIRED_OCCURRENCES, occMap.toString()).apply()
        }

        appendFireLog(
            context,
            taskId.ifEmpty { "alarm_$alarmId" },
            source,
            existing?.optString("mode", "one_off") ?: "one_off",
            "Allowed fire"
        )
        return true
    }

    fun scheduleOsAlarm(context: Context, payload: JSONObject) {
        val alarmId = payload.optInt("alarm_id", 95001)
        val fireAtMs = payload.optLong("fire_at_ms", 0L)
        if (fireAtMs <= System.currentTimeMillis() - 5000L) {
            return
        }
        val effectiveFireMs = maxOf(fireAtMs, System.currentTimeMillis() + 500L)
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        val fireIntent = Intent(context, ReminderAlarmReceiver::class.java).apply {
            action = ACTION_FIRE_REMINDER
            putExtra("alarm_id", alarmId)
            putExtra("payload_json", payload.toString())
        }
        val firePending = PendingIntent.getBroadcast(
            context,
            alarmId,
            fireIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val showIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("open_chat", true)
        }
        val showPending = PendingIntent.getActivity(
            context,
            alarmId + 500000,
            showIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                val info = AlarmManager.AlarmClockInfo(effectiveFireMs, showPending)
                am.setAlarmClock(info, firePending)
                Log.i(TAG, "Scheduled AlarmManager.setAlarmClock id=$alarmId at=$effectiveFireMs")
                return
            }
        } catch (e: Exception) {
            Log.w(TAG, "setAlarmClock failed (${e.javaClass.simpleName}), trying setExactAndAllowWhileIdle")
        }

        try {
            val canExact = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                am.canScheduleExactAlarms()
            } else true
            if (canExact && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, effectiveFireMs, firePending)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, effectiveFireMs, firePending)
            } else {
                am.setExact(AlarmManager.RTC_WAKEUP, effectiveFireMs, firePending)
            }
            Log.i(TAG, "Scheduled fallback alarm id=$alarmId canExact=$canExact at=$effectiveFireMs")
        } catch (e: Exception) {
            Log.e(TAG, "Alarm schedule failed id=$alarmId: ${e.message}")
        }
    }

    fun getPayload(context: Context, alarmId: Int): JSONObject? {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { return null }
        return root.optJSONObject(alarmId.toString())
    }

    fun cancelReminder(
        context: Context,
        alarmId: Int,
        channelKey: String? = null,
        taskId: String? = null,
        markTombstone: Boolean = true,
    ) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        val existing = root.optJSONObject(alarmId.toString())
        val effectiveTaskId = taskId?.takeIf { it.isNotBlank() }
            ?: existing?.optString("task_id", "")?.takeIf { it.isNotBlank() }
        val chKey = channelKey ?: existing?.optString("channel_key", alarmId.toString()) ?: alarmId.toString()
        val notifId = existing?.optInt("notif_id", 100000 + (kotlin.math.abs(alarmId) % 89000))
            ?: (100000 + (kotlin.math.abs(alarmId) % 89000))

        root.remove(alarmId.toString())
        val extraIds = mutableListOf<Int>()
        if (!effectiveTaskId.isNullOrEmpty()) {
            for (k in root.keys().asSequence().toList()) {
                val obj = root.optJSONObject(k) ?: continue
                if (obj.optString("task_id", "") == effectiveTaskId) {
                    k.toIntOrNull()?.let { extraIds.add(it) }
                    root.remove(k)
                }
            }
        }
        prefs.edit().putString(KEY_REMINDERS, root.toString()).apply()

        if (markTombstone) {
            if (!effectiveTaskId.isNullOrEmpty()) {
                addTombstoneLocked(prefs, effectiveTaskId)
            } else {
                addTombstoneLocked(prefs, "alarm_$alarmId")
            }
        }

        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        for (aid in listOf(alarmId) + extraIds) {
            val intent = Intent(context, ReminderAlarmReceiver::class.java).apply {
                action = ACTION_FIRE_REMINDER
            }
            val pi = PendingIntent.getBroadcast(
                context,
                aid,
                intent,
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            )
            if (pi != null) {
                am.cancel(pi)
                pi.cancel()
            }
            try {
                nm.cancel(100000 + (kotlin.math.abs(aid) % 89000))
                nm.cancel(100000 + (kotlin.math.abs(aid) % 89000) + 1)
            } catch (_: Exception) {}
        }
        try {
            nm.cancel(notifId)
            nm.cancel(notifId + 1)
        } catch (_: Exception) {}
        deletePerReminderChannel(context, chKey)
    }

    fun cancelAll(context: Context) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        val keys = root.keys().asSequence().toList()
        for (k in keys) {
            k.toIntOrNull()?.let { cancelReminder(context, it, markTombstone = false) }
        }
        prefs.edit()
            .remove(KEY_REMINDERS)
            .remove(KEY_TOMBSTONES)
            .remove(KEY_FIRED_OCCURRENCES)
            .apply()
    }

    fun reconcileActiveIds(
        context: Context,
        validTaskIds: Set<String>,
        validAlarmIds: Set<Int>,
    ): List<String> {
        val cancelled = mutableListOf<String>()
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { return cancelled }
        for (k in root.keys().asSequence().toList()) {
            val aid = k.toIntOrNull() ?: continue
            val item = root.optJSONObject(k) ?: continue
            val tid = item.optString("task_id", "")
            val chKey = item.optString("channel_key", k)
            val isValid = if (tid.isNotEmpty()) {
                validTaskIds.contains(tid) && !isTombstoned(context, tid, aid)
            } else {
                validAlarmIds.contains(aid) && !isTombstoned(context, "", aid)
            }
            if (!isValid) {
                cancelReminder(context, aid, chKey, tid.ifEmpty { null }, markTombstone = tid.isNotEmpty())
                val desc = "${tid.ifEmpty { "alarm_$aid" }}:${item.optString("task_title", "")}"
                cancelled.add(desc)
                appendFireLog(
                    context,
                    tid.ifEmpty { "alarm_$aid" },
                    "Reconcile",
                    "orphan_cleanup",
                    "Cancelled orphan alarm $desc"
                )
            }
        }
        return cancelled
    }

    fun rescheduleAllAfterBoot(context: Context) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { return }
        val now = System.currentTimeMillis()
        var changed = false
        for (k in root.keys().asSequence().toList()) {
            val aid = k.toIntOrNull() ?: continue
            val item = root.optJSONObject(k) ?: continue
            val tid = item.optString("task_id", "")
            if (isTombstoned(context, tid, aid)) {
                root.remove(k)
                changed = true
                appendFireLog(context, tid.ifEmpty { "alarm_$aid" }, "Boot", "skipped_tombstone", "Skipped deleted reminder on boot")
                continue
            }
            val mode = item.optString("mode", "one_off")
            var fireAtMs = item.optLong("fire_at_ms", 0L)
            if (fireAtMs <= now) {
                if (mode == "one_off") {
                    root.remove(k)
                    changed = true
                    continue
                }
                val next = computeNextOccurrenceMs(item)
                if (next > now) {
                    fireAtMs = next
                    item.put("fire_at_ms", fireAtMs)
                    root.put(k, item)
                    changed = true
                }
            }
            scheduleOsAlarm(context, item)
        }
        if (changed) {
            prefs.edit().putString(KEY_REMINDERS, root.toString()).apply()
        }
        Log.i(TAG, "Rescheduled reminders after boot/upgrade count=${root.length()}")
    }

    fun getScheduledAlarmsJson(context: Context): String {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        val arr = JSONArray()
        for (k in root.keys().asSequence().toList()) {
            val item = root.optJSONObject(k) ?: continue
            arr.put(JSONObject().apply {
                put("alarm_id", item.optInt("alarm_id", k.toIntOrNull() ?: 0))
                put("task_id", item.optString("task_id", ""))
                put("task_title", item.optString("task_title", "Reminder"))
                put("mode", item.optString("mode", "one_off"))
                put("fire_at_ms", item.optLong("fire_at_ms", 0L))
            })
        }
        return arr.toString()
    }

    fun appendFireLog(
        context: Context,
        id: String,
        source: String,
        trigger: String,
        outcome: String,
    ) {
        try {
            val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_FIRE_LOG, "[]") ?: "[]"
            val arr = try { JSONArray(raw) } catch (_: Exception) { JSONArray() }
            arr.put(JSONObject().apply {
                put("ts_ms", System.currentTimeMillis())
                put("id", id)
                put("source", source)
                put("trigger", trigger)
                put("outcome", outcome)
            })
            val trimmed = JSONArray()
            val start = maxOf(0, arr.length() - 100)
            for (i in start until arr.length()) {
                trimmed.put(arr.getJSONObject(i))
            }
            prefs.edit().putString(KEY_FIRE_LOG, trimmed.toString()).apply()
        } catch (_: Exception) {}
    }

    fun getFireLogJson(context: Context): String {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        return prefs.getString(KEY_FIRE_LOG, "[]") ?: "[]"
    }

    fun computeNextOccurrenceMs(item: JSONObject): Long {
        val hour = item.optInt("hour", 8)
        val minute = item.optInt("minute", 30)
        val mode = item.optString("mode", "daily")
        val cal = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val now = System.currentTimeMillis()
        if (cal.timeInMillis <= now) {
            cal.add(Calendar.DAY_OF_YEAR, if (mode == "weekly") 7 else 1)
        }
        if (mode == "weekdays") {
            while (cal.get(Calendar.DAY_OF_WEEK) == Calendar.SATURDAY ||
                cal.get(Calendar.DAY_OF_WEEK) == Calendar.SUNDAY) {
                cal.add(Calendar.DAY_OF_YEAR, 1)
            }
        }
        return cal.timeInMillis
    }

    fun ensurePerReminderChannel(context: Context, channelKey: String, audioPath: String): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return MAIN_CHANNEL_ID
        return try {
            val file = File(audioPath)
            if (!file.exists() || file.length() < 120L) return MAIN_CHANNEL_ID
            val uri = FileProvider.getUriForFile(
                context,
                "${context.packageName}.fileprovider",
                file
            )
            context.grantUriPermission(
                "com.android.systemui",
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
            val safeKey = channelKey.replace(Regex("[^a-zA-Z0-9_]"), "_").take(36)
            val chId = "iky_rem_$safeKey"
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val existing = nm.getNotificationChannel(chId)
            if (existing != null && existing.sound == uri) {
                return chId
            }
            if (existing != null) {
                nm.deleteNotificationChannel(chId)
            }
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val ch = NotificationChannel(
                chId,
                "Iky Voice Reminder",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Per-reminder spoken audio backup channel"
                setSound(uri, attrs)
                enableVibration(true)
            }
            nm.createNotificationChannel(ch)
            chId
        } catch (e: Exception) {
            Log.w(TAG, "Per-reminder channel skipped (${e.javaClass.simpleName})")
            MAIN_CHANNEL_ID
        }
    }

    fun deletePerReminderChannel(context: Context, channelKey: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val safeKey = channelKey.replace(Regex("[^a-zA-Z0-9_]"), "_").take(36)
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.deleteNotificationChannel("iky_rem_$safeKey")
        } catch (_: Exception) {}
    }

    fun appendPendingEvent(context: Context, event: JSONObject) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_PENDING_EVENTS, "[]") ?: "[]"
        val arr = try { JSONArray(raw) } catch (_: Exception) { JSONArray() }
        arr.put(event)
        prefs.edit().putString(KEY_PENDING_EVENTS, arr.toString()).apply()
    }

    fun consumePendingEvents(context: Context): String {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_PENDING_EVENTS, "[]") ?: "[]"
        prefs.edit().putString(KEY_PENDING_EVENTS, "[]").apply()
        return raw
    }

    fun recordLastStatus(
        context: Context,
        status: String,
        reason: String,
        title: String,
    ) {
        val obj = JSONObject().apply {
            put("status", status)
            put("reason", reason)
            put("title", title)
            put("timestamp_ms", System.currentTimeMillis())
        }
        context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LAST_STATUS, obj.toString())
            .apply()
    }

    fun getLastStatus(context: Context): Map<String, Any> {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_LAST_STATUS, "") ?: ""
        if (raw.isEmpty()) {
            return mapOf("status" to "none", "reason" to "No reminder fired yet", "title" to "", "timestampMs" to 0L)
        }
        return try {
            val obj = JSONObject(raw)
            mapOf(
                "status" to obj.optString("status", "none"),
                "reason" to obj.optString("reason", ""),
                "title" to obj.optString("title", ""),
                "timestampMs" to obj.optLong("timestamp_ms", 0L),
            )
        } catch (_: Exception) {
            mapOf("status" to "none", "reason" to "", "title" to "", "timestampMs" to 0L)
        }
    }
}
