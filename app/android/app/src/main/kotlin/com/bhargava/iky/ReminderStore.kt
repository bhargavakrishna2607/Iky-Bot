package com.bhargava.iky

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.net.Uri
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
    const val MAIN_CHANNEL_ID = "iky_reminders"
    const val ACTION_FIRE_REMINDER = "com.bhargava.iky.ACTION_FIRE_REMINDER"
    const val ACTION_DONE = "com.bhargava.iky.ACTION_REMINDER_DONE"
    const val ACTION_SNOOZE_10 = "com.bhargava.iky.ACTION_REMINDER_SNOOZE_10"

    fun saveAndSchedule(context: Context, payload: JSONObject) {
        val alarmId = payload.optInt("alarm_id", 95001)
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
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

    fun cancelReminder(context: Context, alarmId: Int, channelKey: String? = null) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        val existing = root.optJSONObject(alarmId.toString())
        val chKey = channelKey ?: existing?.optString("channel_key", alarmId.toString()) ?: alarmId.toString()
        root.remove(alarmId.toString())
        prefs.edit().putString(KEY_REMINDERS, root.toString()).apply()

        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = Intent(context, ReminderAlarmReceiver::class.java).apply {
            action = ACTION_FIRE_REMINDER
        }
        val pi = PendingIntent.getBroadcast(
            context,
            alarmId,
            intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        )
        if (pi != null) {
            am.cancel(pi)
            pi.cancel()
        }
        deletePerReminderChannel(context, chKey)
    }

    fun cancelAll(context: Context) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
        val keys = root.keys().asSequence().toList()
        for (k in keys) {
            k.toIntOrNull()?.let { cancelReminder(context, it) }
        }
        prefs.edit().remove(KEY_REMINDERS).apply()
    }

    fun rescheduleAllAfterBoot(context: Context) {
        val prefs = context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_REMINDERS, "{}") ?: "{}"
        val root = try { JSONObject(raw) } catch (_: Exception) { return }
        val now = System.currentTimeMillis()
        var changed = false
        for (k in root.keys().asSequence().toList()) {
            val item = root.optJSONObject(k) ?: continue
            val mode = item.optString("mode", "one_off")
            var fireAtMs = item.optLong("fire_at_ms", 0L)
            if (fireAtMs <= now) {
                if (mode == "one_off") {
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
