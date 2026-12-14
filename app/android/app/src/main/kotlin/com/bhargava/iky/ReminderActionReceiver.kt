package com.bhargava.iky

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import org.json.JSONObject

class ReminderActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: ""
        val alarmId = intent.getIntExtra("alarm_id", 95001)
        val notifId = intent.getIntExtra("notif_id", 100000 + alarmId)
        val taskId = intent.getStringExtra("task_id") ?: ""
        val taskTitle = intent.getStringExtra("task_title") ?: "Reminder"
        val note = intent.getStringExtra("note") ?: ""
        val userName = intent.getStringExtra("user_name") ?: ""
        val audioPath = intent.getStringExtra("audio_path") ?: ""
        val speechText = intent.getStringExtra("speech_text") ?: ""
        val voiceId = intent.getStringExtra("voice_id") ?: ""
        val channelKey = intent.getStringExtra("channel_key") ?: alarmId.toString()

        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(notifId)
        } catch (_: Exception) {}

        try {
            context.stopService(Intent(context, ReminderPlaybackService::class.java))
        } catch (_: Exception) {}

        if (action == ReminderStore.ACTION_DONE) {
            ReminderStore.appendPendingEvent(
                context,
                JSONObject().apply {
                    put("type", "action_done")
                    put("task_id", taskId)
                    put("alarm_id", alarmId)
                    put("task_title", taskTitle)
                    put("timestamp_ms", System.currentTimeMillis())
                }
            )
            Log.i(ReminderStore.TAG, "Notification action DONE taskId=$taskId alarmId=$alarmId")
            return
        }

        if (action == ReminderStore.ACTION_SNOOZE_10) {
            val snoozeId = 80000 + ((if (taskId.isNotEmpty()) taskId.hashCode() else alarmId).let { kotlin.math.abs(it) } % 9000)
            val fireAtMs = System.currentTimeMillis() + 10L * 60L * 1000L
            val snoozePayload = JSONObject().apply {
                put("alarm_id", snoozeId)
                put("notif_id", 100000 + snoozeId)
                put("fire_at_ms", fireAtMs)
                put("task_id", taskId)
                put("task_title", taskTitle)
                put("note", note)
                put("user_name", userName)
                put("audio_path", audioPath)
                put("speech_text", speechText)
                put("voice_id", voiceId)
                put("channel_key", channelKey)
                put("mode", "one_off")
                put("read_aloud", true)
            }
            ReminderStore.saveAndSchedule(context, snoozePayload)
            ReminderStore.appendPendingEvent(
                context,
                JSONObject().apply {
                    put("type", "action_snooze")
                    put("task_id", taskId)
                    put("alarm_id", alarmId)
                    put("snooze_alarm_id", snoozeId)
                    put("task_title", taskTitle)
                    put("timestamp_ms", System.currentTimeMillis())
                }
            )
            Log.i(ReminderStore.TAG, "Notification action SNOOZE 10m snoozeId=$snoozeId")
        }
    }
}
