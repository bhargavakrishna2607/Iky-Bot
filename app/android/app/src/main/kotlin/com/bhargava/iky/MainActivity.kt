package com.bhargava.iky

import android.app.Activity
import android.app.AlarmManager
import android.app.NotificationManager
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.CalendarContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.TimeZone

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val REQ_DEVICE_ADMIN = 9101
        private const val REQ_PICK_PPN = 9102
    }

    private var pendingAdminResult: MethodChannel.Result? = null
    private var pendingPpnResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "iky/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAudioState" -> {
                        try {
                            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val mediaVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                            val mediaMax = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                            val alarmVol = am.getStreamVolume(AudioManager.STREAM_ALARM)
                            val ringer = am.ringerMode
                            result.success(
                                mapOf(
                                    "mediaVolume" to mediaVol,
                                    "mediaMax" to mediaMax,
                                    "alarmVolume" to alarmVol,
                                    "ringerMode" to ringer
                                )
                            )
                        } catch (e: Exception) {
                            result.success(mapOf("mediaVolume" to 1, "mediaMax" to 1, "alarmVolume" to 1, "ringerMode" to 2))
                        }
                    }
                    "getLocalTimeZoneId" -> {
                        result.success(TimeZone.getDefault().id)
                    }
                    "openCalendarApp" -> {
                        try {
                            val startMs = call.argument<Number>("startMs")?.toLong()
                            val intent = if (startMs != null && startMs > 0L) {
                                val builder = CalendarContract.CONTENT_URI.buildUpon()
                                    .appendPath("time")
                                    .appendPath(startMs.toString())
                                Intent(Intent.ACTION_VIEW).setData(builder.build())
                            } else {
                                Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_CALENDAR)
                            }
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                val fallback = Intent(Intent.ACTION_VIEW, Uri.parse("content://com.android.calendar/time"))
                                fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(fallback)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "setSecureScreen" -> {
                        val enable = call.argument<Boolean>("enable") ?: false
                        runOnUiThread {
                            if (enable) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                        }
                        result.success(true)
                    }
                    "isSecureScreen" -> {
                        val flags = window.attributes.flags
                        result.success((flags and WindowManager.LayoutParams.FLAG_SECURE) != 0)
                    }
                    "logStartupStage" -> {
                        val msg = call.argument<String>("message") ?: ""
                        if (msg.isNotEmpty()) {
                            android.util.Log.i("IKY_STARTUP", msg)
                        }
                        result.success(null)
                    }
                    "canRequestPackageInstalls" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }
                    "openUnknownAppSourcesSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                )
                                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                                result.success(true)
                            } else {
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "installApk" -> {
                        try {
                            val filePath = call.argument<String>("filePath") ?: ""
                            val file = File(filePath)
                            if (!file.exists()) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val apkUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(apkUri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "scheduleNativeReminder" -> {
                        try {
                            val rawJson = call.argument<String>("payloadJson") ?: "{}"
                            val obj = JSONObject(rawJson)
                            ReminderStore.saveAndSchedule(applicationContext, obj)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "cancelNativeReminder" -> {
                        val alarmId = call.argument<Int>("alarmId") ?: -1
                        val chKey = call.argument<String>("channelKey")
                        val tid = call.argument<String>("taskId")
                        if (alarmId >= 0) {
                            ReminderStore.cancelReminder(applicationContext, alarmId, chKey, tid)
                        }
                        result.success(true)
                    }
                    "markNativeTombstone" -> {
                        val tid = call.argument<String>("taskId") ?: ""
                        if (tid.isNotEmpty()) {
                            ReminderStore.markTombstone(applicationContext, tid)
                        }
                        result.success(true)
                    }
                    "reconcileNativeReminders" -> {
                        val validTasks = (call.argument<List<String>>("validTaskIds") ?: emptyList()).toSet()
                        val validAlarms = (call.argument<List<Int>>("validAlarmIds") ?: emptyList()).toSet()
                        val cancelled = ReminderStore.reconcileActiveIds(applicationContext, validTasks, validAlarms)
                        result.success(cancelled)
                    }
                    "getScheduledAlarmsSnapshot" -> {
                        result.success(ReminderStore.getScheduledAlarmsJson(applicationContext))
                    }
                    "getFireLogSnapshot" -> {
                        result.success(ReminderStore.getFireLogJson(applicationContext))
                    }
                    "cancelAllNativeReminders" -> {
                        ReminderStore.cancelAll(applicationContext)
                        result.success(true)
                    }
                    "deletePerReminderChannel" -> {
                        val chKey = call.argument<String>("channelKey") ?: ""
                        if (chKey.isNotEmpty()) {
                            ReminderStore.deletePerReminderChannel(applicationContext, chKey)
                        }
                        result.success(true)
                    }
                    "consumePendingReminderEvents" -> {
                        result.success(ReminderStore.consumePendingEvents(applicationContext))
                    }
                    "getLastReminderStatus" -> {
                        result.success(ReminderStore.getLastStatus(applicationContext))
                    }
                    "consumeOpenChatIntent" -> {
                        val shouldOpen = intent?.getBooleanExtra("open_chat", false) == true
                        intent?.removeExtra("open_chat")
                        result.success(shouldOpen)
                    }
                    "getReminderVoiceChecklist" -> {
                        try {
                            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val alarmVol = am.getStreamVolume(AudioManager.STREAM_ALARM)
                            val alarmMax = am.getStreamMaxVolume(AudioManager.STREAM_ALARM).coerceAtLeast(1)
                            val ringerMode = am.ringerMode
                            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                            val dndFilter = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                nm.currentInterruptionFilter
                            } else 1
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            val batteryIgnored = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                pm.isIgnoringBatteryOptimizations(packageName)
                            } else true
                            val alm = getSystemService(Context.ALARM_SERVICE) as AlarmManager
                            val exactAlarms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                alm.canScheduleExactAlarms()
                            } else true
                            val chImportance = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                nm.getNotificationChannel(ReminderStore.MAIN_CHANNEL_ID)?.importance
                                    ?: NotificationManager.IMPORTANCE_HIGH
                            } else NotificationManager.IMPORTANCE_HIGH
                            val notifEnabled = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                                nm.areNotificationsEnabled()
                            } else true
                            result.success(
                                mapOf(
                                    "manufacturer" to (Build.MANUFACTURER ?: "Android"),
                                    "model" to (Build.MODEL ?: "Phone"),
                                    "sdkInt" to Build.VERSION.SDK_INT,
                                    "ringerMode" to ringerMode,
                                    "alarmVolume" to alarmVol,
                                    "alarmMax" to alarmMax,
                                    "dndFilter" to dndFilter,
                                    "batteryIgnored" to batteryIgnored,
                                    "exactAlarms" to exactAlarms,
                                    "notificationsEnabled" to notifEnabled,
                                    "channelImportance" to chImportance,
                                )
                            )
                        } catch (_: Exception) {
                            result.success(emptyMap<String, Any>())
                        }
                    }
                    "openBatteryOptimizationSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                val reqIntent = Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(reqIntent)
                                result.success(true)
                                return@setMethodCallHandler
                            }
                        } catch (_: Exception) {}
                        try {
                            startActivity(
                                Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openOemAutostartSettings" -> {
                        val candidates = listOf(
                            Intent().setComponent(ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity")),
                            Intent().setComponent(ComponentName("com.letv.android.letvsafe", "com.letv.android.letvsafe.AutobootManageActivity")),
                            Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity")),
                            Intent().setComponent(ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity")),
                            Intent().setComponent(ComponentName("com.oplus.safecenter", "com.oplus.safecenter.permission.startup.StartupAppListActivity")),
                            Intent().setComponent(ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity")),
                            Intent().setComponent(ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity")),
                            Intent().setComponent(ComponentName("com.samsung.android.lool", "com.samsung.android.sm.ui.battery.BatteryActivity")),
                            Intent().setComponent(ComponentName("com.oneplus.security", "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"))
                        )
                        var opened = false
                        for (c in candidates) {
                            try {
                                c.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                if (packageManager.resolveActivity(c, 0) != null) {
                                    startActivity(c)
                                    opened = true
                                    break
                                }
                            } catch (_: Exception) {}
                        }
                        if (!opened) {
                            try {
                                startActivity(
                                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                                opened = true
                            } catch (_: Exception) {}
                        }
                        result.success(opened)
                    }
                    "openExactAlarmSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                startActivity(
                                    Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName"))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                                result.success(true)
                                return@setMethodCallHandler
                            }
                        } catch (_: Exception) {}
                        result.success(false)
                    }
                    "openDndPolicySettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                startActivity(
                                    Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                                result.success(true)
                                return@setMethodCallHandler
                            }
                        } catch (_: Exception) {}
                        result.success(false)
                    }
                    "openNotificationChannelSettings" -> {
                        try {
                            val chId = call.argument<String>("channelId") ?: ReminderStore.MAIN_CHANNEL_ID
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                val intent = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                                    putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                    putExtra(Settings.EXTRA_CHANNEL_ID, chId)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                                return@setMethodCallHandler
                            }
                        } catch (_: Exception) {}
                        result.success(false)
                    }
                    "openSoundSettings" -> {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_SOUND_SETTINGS)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "isDeviceAdminActive" -> {
                        val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
                        val admin = ComponentName(this, IkyDeviceAdminReceiver::class.java)
                        result.success(dpm.isAdminActive(admin))
                    }
                    "requestDeviceAdmin" -> {
                        val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
                        val admin = ComponentName(this, IkyDeviceAdminReceiver::class.java)
                        if (dpm.isAdminActive(admin)) {
                            result.success(true)
                        } else {
                            pendingAdminResult?.success(false)
                            pendingAdminResult = result
                            val intent = Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN).apply {
                                putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, admin)
                                putExtra(
                                    DevicePolicyManager.EXTRA_ADD_EXPLANATION,
                                    "Allow Iky to lock your phone screen when you say \"lock the screen\"."
                                )
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_DEVICE_ADMIN)
                        }
                    }
                    "deactivateDeviceAdmin" -> {
                        try {
                            val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
                            val admin = ComponentName(this, IkyDeviceAdminReceiver::class.java)
                            if (dpm.isAdminActive(admin)) {
                                dpm.removeActiveAdmin(admin)
                            }
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    "lockScreenNow" -> {
                        try {
                            val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
                            val admin = ComponentName(this, IkyDeviceAdminReceiver::class.java)
                            if (!dpm.isAdminActive(admin)) {
                                result.success(mapOf(
                                    "ok" to false,
                                    "reason" to "device_admin_inactive"
                                ))
                            } else {
                                dpm.lockNow()
                                result.success(mapOf("ok" to true))
                            }
                        } catch (e: SecurityException) {
                            result.success(mapOf(
                                "ok" to false,
                                "reason" to "permission_denied"
                            ))
                        } catch (e: Throwable) {
                            result.success(mapOf(
                                "ok" to false,
                                "reason" to (e.message ?: "lock_failed")
                            ))
                        }
                    }
                    "pickWakeWordFile" -> {
                        pendingPpnResult?.success(null)
                        pendingPpnResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_PPN)
                    }
                    "startWakeWordForeground" -> {
                        try {
                            WakeWordForegroundService.start(this)
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    "stopWakeWordForeground" -> {
                        try {
                            WakeWordForegroundService.stop(this, userInitiated = true)
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    "getWakeWordNativeStatus" -> {
                        result.success(mapOf(
                            "running" to WakeWordForegroundService.isRunning,
                            "stoppedBySystem" to WakeWordForegroundService.wasStoppedBySystem(this)
                        ))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_DEVICE_ADMIN) {
            val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
            val admin = ComponentName(this, IkyDeviceAdminReceiver::class.java)
            pendingAdminResult?.success(dpm.isAdminActive(admin))
            pendingAdminResult = null
            return
        }
        if (requestCode == REQ_PICK_PPN) {
            val res = pendingPpnResult
            pendingPpnResult = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                res?.success(null)
                return
            }
            val uri = data.data!!
            try {
                var displayName = "hey_iky.ppn"
                contentResolver.query(uri, null, null, null, null)?.use { c ->
                    val nameIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && c.moveToFirst()) {
                        displayName = c.getString(nameIdx) ?: displayName
                    }
                }
                if (!displayName.lowercase().endsWith(".ppn")) {
                    res?.success(mapOf("ok" to false, "reason" to "Please select a Picovoice .ppn keyword file."))
                    return
                }
                val dir = File(filesDir, "wake_word").apply { mkdirs() }
                val dest = File(dir, displayName.replace(Regex("[^A-Za-z0-9._-]"), "_"))
                contentResolver.openInputStream(uri)?.use { input ->
                    dest.outputStream().use { output -> input.copyTo(output) }
                }
                res?.success(mapOf("ok" to true, "path" to dest.absolutePath, "name" to displayName))
            } catch (e: Throwable) {
                res?.success(mapOf("ok" to false, "reason" to "Could not read selected file."))
            }
        }
    }
}
