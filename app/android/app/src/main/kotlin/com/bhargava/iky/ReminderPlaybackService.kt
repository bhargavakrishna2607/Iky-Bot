package com.bhargava.iky

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class ReminderPlaybackService : Service() {
    private var mediaPlayer: MediaPlayer? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val payloadRaw = intent?.getStringExtra("payload_json") ?: "{}"
        val payload = try { JSONObject(payloadRaw) } catch (_: Exception) { JSONObject() }
        val alarmId = intent?.getIntExtra("alarm_id", payload.optInt("alarm_id", 95001)) ?: 95001
        val notifId = payload.optInt("notif_id", 100000 + (kotlin.math.abs(alarmId) % 89000))
        val taskId = payload.optString("task_id", "")
        val taskTitle = payload.optString("task_title", "Reminder").ifBlank { "Reminder" }
        val note = payload.optString("note", "")
        val userName = payload.optString("user_name", "")
        val audioPath = payload.optString("audio_path", "")
        val speechText = payload.optString("speech_text", "")
        val voiceId = payload.optString("voice_id", "")
        val channelKey = payload.optString("channel_key", alarmId.toString())
        val mode = payload.optString("mode", "one_off")
        val readAloud = payload.optBoolean("read_aloud", true)

        acquireWakeLock()
        ensureMainNotificationChannel()

        val bodyText = buildBodyText(taskTitle, note, userName)
        val hasClipNow = audioPath.isNotEmpty() && File(audioPath).let { it.exists() && it.length() > 120L }
        val notification = buildNotification(
            notifId = notifId,
            alarmId = alarmId,
            channelId = ReminderStore.MAIN_CHANNEL_ID,
            bodyText = bodyText,
            taskId = taskId,
            taskTitle = taskTitle,
            note = note,
            userName = userName,
            audioPath = audioPath,
            speechText = speechText,
            voiceId = voiceId,
            channelKey = channelKey,
            silentForDirectMedia = readAloud && hasClipNow,
        )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(notifId, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(notifId, notification)
        }

        // Queue chat line + task run metadata immediately so UI stays synchronized.
        val chatLine = if (note.isNotBlank() && !note.equals(taskTitle, ignoreCase = true)) {
            "Reminder: $taskTitle - $note"
        } else {
            "Reminder: $taskTitle"
        }
        ReminderStore.appendPendingEvent(
            this,
            JSONObject().apply {
                put("type", "fired")
                put("alarm_id", alarmId)
                put("task_id", taskId)
                put("task_title", taskTitle)
                put("note", note)
                put("mode", mode)
                put("chat_line", chatLine)
                put("timestamp_ms", System.currentTimeMillis())
            }
        )

        // Advance recurring alarm cleanly in native storage ONLY if not tombstoned.
        if (mode != "one_off" && !ReminderStore.isTombstoned(this, taskId, alarmId)) {
            val nextMs = ReminderStore.computeNextOccurrenceMs(payload)
            payload.put("fire_at_ms", nextMs)
            ReminderStore.saveAndSchedule(this, payload)
        } else {
            ReminderStore.cancelReminder(
                this,
                alarmId,
                channelKey = channelKey,
                taskId = taskId.ifEmpty { null },
                markTombstone = false,
            )
        }

        if (!readAloud) {
            ReminderStore.recordLastStatus(this, "message_only", "Spoken updates disabled in Settings", taskTitle)
            postFallbackAudibleNotification(notifId, alarmId, bodyText, taskId, taskTitle, note, userName, audioPath, speechText, voiceId, channelKey, "Voice couldn't play: Spoken updates are turned off in Settings.")
            stopPlaybackAndDetach(keepNotification = true)
            return START_NOT_STICKY
        }

        thread(name = "IkyReminderPlayback") {
            try {
                var playablePath = audioPath
                if (playablePath.isEmpty() || !File(playablePath).let { it.exists() && it.length() > 120L }) {
                    // Clip missing at fire time: try synthesizing right now (6s timeout, 1 retry) in headless Dart.
                    val generated = trySynthesizeMissingClip(speechText, voiceId)
                    if (!generated.isNullOrEmpty() && File(generated).let { it.exists() && it.length() > 120L }) {
                        playablePath = generated
                    }
                }

                if (playablePath.isNotEmpty() && File(playablePath).let { it.exists() && it.length() > 120L }) {
                    val playedDirect = playMp3WithMediaPlayer(playablePath)
                    if (playedDirect) {
                        ReminderStore.recordLastStatus(this, "spoke", "Played spoken reminder audio cleanly", taskTitle)
                    } else {
                        // Backup path: per-reminder NotificationChannel using FileProvider audio URI.
                        val chId = ReminderStore.ensurePerReminderChannel(this, channelKey, playablePath)
                        if (chId != ReminderStore.MAIN_CHANNEL_ID) {
                            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                            nm.notify(
                                notifId + 1,
                                buildNotification(
                                    notifId = notifId + 1,
                                    alarmId = alarmId,
                                    channelId = chId,
                                    bodyText = bodyText,
                                    taskId = taskId,
                                    taskTitle = taskTitle,
                                    note = note,
                                    userName = userName,
                                    audioPath = playablePath,
                                    speechText = speechText,
                                    voiceId = voiceId,
                                    channelKey = channelKey,
                                    silentForDirectMedia = false,
                                )
                            )
                            ReminderStore.recordLastStatus(this, "fallback_channel", "Used backup per-reminder notification voice channel", taskTitle)
                        } else {
                            postFallbackAudibleNotification(notifId, alarmId, bodyText, taskId, taskTitle, note, userName, playablePath, speechText, voiceId, channelKey, "Voice couldn't play: Android blocked background audio playback.")
                            ReminderStore.recordLastStatus(this, "message_only", "Android blocked MediaPlayer playback", taskTitle)
                        }
                    }
                } else {
                    postFallbackAudibleNotification(notifId, alarmId, bodyText, taskId, taskTitle, note, userName, "", speechText, voiceId, channelKey, "Voice couldn't play: Clip missing and could not generate online.")
                    ReminderStore.recordLastStatus(this, "message_only", "Cached voice clip missing or offline", taskTitle)
                }
            } catch (e: Exception) {
                Log.e(ReminderStore.TAG, "Playback worker error: ${e.javaClass.simpleName}: ${e.message}")
                postFallbackAudibleNotification(notifId, alarmId, bodyText, taskId, taskTitle, note, userName, "", speechText, voiceId, channelKey, "Voice couldn't play: ${e.javaClass.simpleName}.")
                ReminderStore.recordLastStatus(this, "message_only", "Playback error: ${e.javaClass.simpleName}", taskTitle)
            } finally {
                stopPlaybackAndDetach(keepNotification = true)
            }
        }

        return START_NOT_STICKY
    }

    private fun buildBodyText(title: String, note: String, userName: String): String {
        val lead = if (note.isNotBlank() && !note.equals(title, ignoreCase = true)) note.trim() else title.trim()
        return if (userName.isNotBlank()) "$lead — it's time, ${userName.trim()}." else "$lead — it's time."
    }

    private fun ensureMainNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(ReminderStore.MAIN_CHANNEL_ID) == null) {
            val ch = NotificationChannel(
                ReminderStore.MAIN_CHANNEL_ID,
                "Iky Reminders & Briefings",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Scheduled task reminders, briefings, and spoken alerts."
                enableVibration(true)
            }
            nm.createNotificationChannel(ch)
        }
    }

    private fun buildNotification(
        notifId: Int,
        alarmId: Int,
        channelId: String,
        bodyText: String,
        taskId: String,
        taskTitle: String,
        note: String,
        userName: String,
        audioPath: String,
        speechText: String,
        voiceId: String,
        channelKey: String,
        silentForDirectMedia: Boolean,
    ): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("open_chat", true)
        }
        val openPending = PendingIntent.getActivity(
            this,
            notifId,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val doneIntent = Intent(this, ReminderActionReceiver::class.java).apply {
            action = ReminderStore.ACTION_DONE
            putExtra("alarm_id", alarmId)
            putExtra("notif_id", notifId)
            putExtra("task_id", taskId)
            putExtra("task_title", taskTitle)
            putExtra("channel_key", channelKey)
        }
        val donePending = PendingIntent.getBroadcast(
            this,
            notifId + 1001,
            doneIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val snoozeIntent = Intent(this, ReminderActionReceiver::class.java).apply {
            action = ReminderStore.ACTION_SNOOZE_10
            putExtra("alarm_id", alarmId)
            putExtra("notif_id", notifId)
            putExtra("task_id", taskId)
            putExtra("task_title", taskTitle)
            putExtra("note", note)
            putExtra("user_name", userName)
            putExtra("audio_path", audioPath)
            putExtra("speech_text", speechText)
            putExtra("voice_id", voiceId)
            putExtra("channel_key", channelKey)
        }
        val snoozePending = PendingIntent.getBroadcast(
            this,
            notifId + 1002,
            snoozeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Reminder")
            .setContentText(bodyText)
            .setStyle(NotificationCompat.BigTextStyle().bigText(bodyText))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setContentIntent(openPending)
            .addAction(0, "Done", donePending)
            .addAction(0, "Snooze 10 min", snoozePending)

        if (silentForDirectMedia) {
            builder.setSilent(true)
        }
        return builder.build()
    }

    private fun postFallbackAudibleNotification(
        notifId: Int,
        alarmId: Int,
        bodyText: String,
        taskId: String,
        taskTitle: String,
        note: String,
        userName: String,
        audioPath: String,
        speechText: String,
        voiceId: String,
        channelKey: String,
        chatFailureReason: String,
    ) {
        ReminderStore.appendPendingEvent(
            this,
            JSONObject().apply {
                put("type", "audio_fallback_note")
                put("chat_line", chatFailureReason)
                put("timestamp_ms", System.currentTimeMillis())
            }
        )
        try {
            val defaultUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val rt = RingtoneManager.getRingtone(applicationContext, defaultUri)
            rt?.play()
        } catch (_: Exception) {}
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(
            notifId,
            buildNotification(
                notifId = notifId,
                alarmId = alarmId,
                channelId = ReminderStore.MAIN_CHANNEL_ID,
                bodyText = bodyText,
                taskId = taskId,
                taskTitle = taskTitle,
                note = note,
                userName = userName,
                audioPath = audioPath,
                speechText = speechText,
                voiceId = voiceId,
                channelKey = channelKey,
                silentForDirectMedia = false,
            )
        )
    }

    private fun playMp3WithMediaPlayer(path: String): Boolean {
        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        audioManager = am
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()

        var granted = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                .setAudioAttributes(attrs)
                .build()
            focusRequest = req
            granted = am.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } else {
            @Suppress("DEPRECATION")
            am.requestAudioFocus(null, AudioManager.STREAM_ALARM, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
        }
        Log.i(ReminderStore.TAG, "AudioFocus requested granted=$granted path=$path")

        val doneLatch = CountDownLatch(1)
        var startedOk = false
        try {
            val mp = MediaPlayer().apply {
                setAudioAttributes(attrs)
                setDataSource(path)
                setOnCompletionListener { doneLatch.countDown() }
                setOnErrorListener { _, what, extra ->
                    Log.e(ReminderStore.TAG, "MediaPlayer error what=$what extra=$extra")
                    doneLatch.countDown()
                    true
                }
                prepare()
                start()
            }
            mediaPlayer = mp
            startedOk = true
            Log.i(ReminderStore.TAG, "MediaPlayer started usage=USAGE_ALARM content=CONTENT_TYPE_SPEECH durationMs=${mp.duration}")
            doneLatch.await(30L, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.e(ReminderStore.TAG, "MediaPlayer playback failed: ${e.javaClass.simpleName}: ${e.message}")
            startedOk = false
        } finally {
            releasePlayerAndFocus()
        }
        return startedOk
    }

    private fun trySynthesizeMissingClip(speechText: String, voiceId: String): String? {
        if (speechText.isBlank()) return null
        val resultLatch = CountDownLatch(1)
        var resolvedPath: String? = null
        var bgEngine: FlutterEngine? = null

        mainHandler.post {
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(applicationContext)
                loader.ensureInitializationComplete(applicationContext, null)
                val engine = FlutterEngine(applicationContext)
                bgEngine = engine
                MethodChannel(engine.dartExecutor.binaryMessenger, "iky/headless_tts")
                    .setMethodCallHandler { call, result ->
                        if (call.method == "getSynthesizeRequest") {
                            result.success(mapOf("speechText" to speechText, "voiceId" to voiceId))
                        } else if (call.method == "reportSynthesizeResult") {
                            resolvedPath = call.argument<String>("audioPath")
                            result.success(null)
                            resultLatch.countDown()
                        } else {
                            result.notImplemented()
                        }
                    }
                val entrypoint = DartExecutor.DartEntrypoint(
                    loader.findAppBundlePath(),
                    "ikySynthesizeMissingReminderMp3"
                )
                engine.dartExecutor.executeDartEntrypoint(entrypoint)
            } catch (e: Exception) {
                Log.w(ReminderStore.TAG, "Headless Dart TTS spawn failed: ${e.javaClass.simpleName}")
                resultLatch.countDown()
            }
        }

        // Wait up to 14s total (6s timeout + 1 retry inside Dart) before falling back.
        resultLatch.await(14L, TimeUnit.SECONDS)
        mainHandler.post {
            try {
                bgEngine?.destroy()
            } catch (_: Exception) {}
        }
        return resolvedPath
    }

    private fun acquireWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "iky:ReminderPlaybackService").apply {
                setReferenceCounted(false)
                acquire(45000L)
            }
        } catch (_: Exception) {}
    }

    private fun releasePlayerAndFocus() {
        try {
            mediaPlayer?.stop()
        } catch (_: Exception) {}
        try {
            mediaPlayer?.release()
        } catch (_: Exception) {}
        mediaPlayer = null

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                focusRequest?.let { audioManager?.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                audioManager?.abandonAudioFocus(null)
            }
        } catch (_: Exception) {}
        focusRequest = null
    }

    private fun stopPlaybackAndDetach(keepNotification: Boolean) {
        releasePlayerAndFocus()
        mainHandler.post {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(if (keepNotification) STOP_FOREGROUND_DETACH else STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(!keepNotification)
                }
            } catch (_: Exception) {}
            try {
                if (wakeLock?.isHeld == true) wakeLock?.release()
            } catch (_: Exception) {}
            wakeLock = null
            stopSelf()
        }
    }

    override fun onDestroy() {
        releasePlayerAndFocus()
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {}
        super.onDestroy()
    }
}
