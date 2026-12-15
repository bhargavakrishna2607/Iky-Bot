package com.bhargava.iky

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.util.Log
import androidx.core.content.ContextCompat
import org.json.JSONObject

class ReminderAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: ""
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == "android.intent.action.QUICKBOOT_POWERON" ||
            action == "com.htc.intent.action.QUICKBOOT_POWERON"
        ) {
            Log.i(ReminderStore.TAG, "Boot/replace action=$action -> rescheduling native alarms")
            ReminderStore.rescheduleAllAfterBoot(context)
            return
        }

        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        val wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "iky:ReminderAlarmReceiver").apply {
            setReferenceCounted(false)
            acquire(15000L)
        }
        try {
            val alarmId = intent.getIntExtra("alarm_id", 95001)
            val payloadJson = intent.getStringExtra("payload_json")
                ?: ReminderStore.getPayload(context, alarmId)?.toString()
                ?: "{}"
            val payload = try { JSONObject(payloadJson) } catch (_: Exception) { JSONObject() }
            val taskId = payload.optString("task_id", "")
            val fireAtMs = payload.optLong("fire_at_ms", 0L)

            if (!ReminderStore.shouldAllowFire(context, alarmId, taskId, fireAtMs, source = "ReminderAlarmReceiver")) {
                Log.i(ReminderStore.TAG, "Blocked deleted/duplicate alarmId=$alarmId taskId=$taskId")
                return
            }

            val svcIntent = Intent(context, ReminderPlaybackService::class.java).apply {
                putExtra("alarm_id", alarmId)
                putExtra("payload_json", payloadJson)
            }
            ContextCompat.startForegroundService(context, svcIntent)
            Log.i(ReminderStore.TAG, "Started ReminderPlaybackService for alarmId=$alarmId")
        } catch (e: Exception) {
            Log.e(ReminderStore.TAG, "Receiver startForegroundService error: ${e.javaClass.simpleName}: ${e.message}")
        } finally {
            try {
                if (wakeLock.isHeld) wakeLock.release()
            } catch (_: Exception) {}
        }
    }
}
