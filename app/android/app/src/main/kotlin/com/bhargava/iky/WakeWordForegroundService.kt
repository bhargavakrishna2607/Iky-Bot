package com.bhargava.iky

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

class WakeWordForegroundService : Service() {
    companion object {
        const val CHANNEL_ID = "iky_wake_word"
        const val NOTIFICATION_ID = 9201
        const val ACTION_START = "com.bhargava.iky.WAKE_WORD_START"
        const val ACTION_STOP = "com.bhargava.iky.WAKE_WORD_STOP"
        private const val PREF_NAME = "iky_wake_word_native"
        private const val KEY_ACTIVE = "fg_active"
        private const val KEY_EXPECTED = "fg_expected"
        private const val KEY_USER_STOPPED = "fg_user_stopped"

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(context: Context) {
            val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            prefs.edit()
                .putBoolean(KEY_EXPECTED, true)
                .putBoolean(KEY_USER_STOPPED, false)
                .apply()
            val intent = Intent(context, WakeWordForegroundService::class.java).apply {
                action = ACTION_START
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context, userInitiated: Boolean = true) {
            val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            prefs.edit()
                .putBoolean(KEY_ACTIVE, false)
                .putBoolean(KEY_EXPECTED, false)
                .putBoolean(KEY_USER_STOPPED, userInitiated)
                .apply()
            isRunning = false
            context.stopService(Intent(context, WakeWordForegroundService::class.java))
        }

        fun wasStoppedBySystem(context: Context): Boolean {
            val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            val expected = prefs.getBoolean(KEY_EXPECTED, false)
            val userStopped = prefs.getBoolean(KEY_USER_STOPPED, false)
            return expected && !isRunning && !userStopped
        }
    }

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stop(this, userInitiated = true)
            stopSelf()
            return START_NOT_STICKY
        }

        isRunning = true
        getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ACTIVE, true)
            .putBoolean(KEY_EXPECTED, true)
            .putBoolean(KEY_USER_STOPPED, false)
            .apply()

        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ACTIVE, false)
            .apply()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ch = NotificationChannel(
            CHANNEL_ID,
            "Hey Iky Voice Wake",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Keeps offline Hey Iky wake word active when turned on"
            setShowBadge(false)
        }
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            9202,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, WakeWordForegroundService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            9203,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Iky is listening for Hey Iky")
            .setContentText("Audio stays on-device · Tap Stop anytime")
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(openPending)
            .addAction(0, "Stop", stopPending)
            .build()
    }
}
