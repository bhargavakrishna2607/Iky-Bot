package com.bhargava.iky

import android.app.Activity
import android.app.ActivityManager
import android.app.AlarmManager
import android.app.ApplicationExitInfo
import android.app.NotificationManager
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.provider.CalendarContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.TimeZone

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val REQ_DEVICE_ADMIN = 9101
        private const val REQ_PICK_PPN = 9102
        private const val REQ_PICK_SCREENSHOT = 9103
    }

    private var pendingAdminResult: MethodChannel.Result? = null
    private var pendingPpnResult: MethodChannel.Result? = null
    private var pendingScreenshotResult: MethodChannel.Result? = null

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
                    "getDeviceEnvSnapshot" -> {
                        try {
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                            val networkType = try {
                                val net = cm.activeNetwork
                                val caps = if (net != null) cm.getNetworkCapabilities(net) else null
                                when {
                                    caps == null -> "none"
                                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
                                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                                    else -> "other"
                                }
                            } catch (_: Throwable) {
                                "unknown"
                            }
                            val freeBytes = try {
                                val stat = StatFs(filesDir.absolutePath)
                                stat.availableBytes
                            } catch (_: Throwable) {
                                -1L
                            }
                            val installer = try {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                    packageManager.getInstallSourceInfo(packageName).installingPackageName
                                } else {
                                    @Suppress("DEPRECATION")
                                    packageManager.getInstallerPackageName(packageName)
                                }
                            } catch (_: Throwable) {
                                null
                            }
                            val installSource = when {
                                installer.isNullOrBlank() -> "GitHub / direct install"
                                installer.contains("vending", ignoreCase = true) -> "Play Store"
                                else -> "Sideload ($installer)"
                            }
                            val tzOffsetMin = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 60000
                            val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown"
                            result.success(mapOf(
                                "brand" to Build.BRAND,
                                "model" to Build.MODEL,
                                "androidRelease" to Build.VERSION.RELEASE,
                                "sdkInt" to Build.VERSION.SDK_INT,
                                "abi" to abi,
                                "batterySaver" to pm.isPowerSaveMode,
                                "networkType" to networkType,
                                "freeStorageBytes" to freeBytes,
                                "installSource" to installSource,
                                "timezoneOffsetMinutes" to tzOffsetMin,
                                "ignoringBatteryOptimizations" to pm.isIgnoringBatteryOptimizations(packageName)
                            ))
                        } catch (_: Throwable) {
                            result.success(mapOf<String, Any>())
                        }
                    }
                    "pickImageCompressed" -> {
                        pendingScreenshotResult?.success(null)
                        pendingScreenshotResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "image/*"
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_SCREENSHOT)
                    }
                    "getLastExitInfo" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                                val exits = am.getHistoricalProcessExitReasons(packageName, 0, 1)
                                if (exits.isNotEmpty()) {
                                    val info = exits[0]
                                    val reason = info.reason
                                    val isFatal = reason == ApplicationExitInfo.REASON_CRASH ||
                                        reason == ApplicationExitInfo.REASON_CRASH_NATIVE ||
                                        reason == ApplicationExitInfo.REASON_ANR
                                    val reasonName = when (reason) {
                                        ApplicationExitInfo.REASON_EXIT_SELF -> "REASON_EXIT_SELF"
                                        ApplicationExitInfo.REASON_SIGNALED -> "REASON_SIGNALED"
                                        ApplicationExitInfo.REASON_LOW_MEMORY -> "REASON_LOW_MEMORY"
                                        ApplicationExitInfo.REASON_CRASH -> "REASON_CRASH"
                                        ApplicationExitInfo.REASON_CRASH_NATIVE -> "REASON_CRASH_NATIVE"
                                        ApplicationExitInfo.REASON_ANR -> "REASON_ANR"
                                        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "REASON_INITIALIZATION_FAILURE"
                                        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "REASON_PERMISSION_CHANGE"
                                        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "REASON_EXCESSIVE_RESOURCE_USAGE"
                                        ApplicationExitInfo.REASON_USER_REQUESTED -> "REASON_USER_REQUESTED"
                                        ApplicationExitInfo.REASON_USER_STOPPED -> "REASON_USER_STOPPED"
                                        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "REASON_DEPENDENCY_DIED"
                                        ApplicationExitInfo.REASON_OTHER -> "REASON_OTHER"
                                        ApplicationExitInfo.REASON_FREEZER -> "REASON_FREEZER"
                                        ApplicationExitInfo.REASON_PACKAGE_STATE_CHANGE -> "REASON_PACKAGE_STATE_CHANGE"
                                        ApplicationExitInfo.REASON_PACKAGE_UPDATED -> "REASON_PACKAGE_UPDATED"
                                        else -> "REASON_UNKNOWN_$reason"
                                    }
                                    val desc = (info.description ?: "").take(200)
                                    result.success(mapOf(
                                        "supported" to true,
                                        "reasonCode" to reason,
                                        "reasonName" to reasonName,
                                        "description" to desc,
                                        "timestampMs" to info.timestamp,
                                        "isFatal" to isFatal
                                    ))
                                } else {
                                    result.success(mapOf("supported" to true, "hasExit" to false, "isFatal" to false))
                                }
                            } else {
                                result.success(mapOf("supported" to false, "isFatal" to false))
                            }
                        } catch (_: Throwable) {
                            result.success(mapOf("supported" to false, "isFatal" to false))
                        }
                    }
                    "shareReportFile" -> {
                        try {
                            val title = call.argument<String>("title") ?: "Iky feedback report"
                            val body = call.argument<String>("body") ?: ""
                            val fileName = (call.argument<String>("fileName") ?: "iky_report.txt")
                                .replace(Regex("[^A-Za-z0-9._-]"), "_")
                            val fileContent = call.argument<String>("fileContent") ?: ""
                            val mimeType = call.argument<String>("mimeType") ?: "text/plain"
                            val imagePath = call.argument<String>("imagePath")
                            val recipientEmail = call.argument<String>("recipientEmail")?.trim()

                            val shareDir = File(cacheDir, "feedback_share").apply { mkdirs() }
                            val reportFile = File(shareDir, fileName)
                            reportFile.writeText(fileContent, Charsets.UTF_8)
                            val reportUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                reportFile
                            )

                            val uris = ArrayList<Uri>()
                            uris.add(reportUri)
                            if (!imagePath.isNullOrBlank()) {
                                val imgFile = File(imagePath)
                                if (imgFile.exists()) {
                                    val copiedImg = File(shareDir, imgFile.name.replace(Regex("[^A-Za-z0-9._-]"), "_"))
                                    if (imgFile.canonicalPath != copiedImg.canonicalPath) {
                                        imgFile.copyTo(copiedImg, overwrite = true)
                                    }
                                    uris.add(
                                        FileProvider.getUriForFile(
                                            this,
                                            "$packageName.fileprovider",
                                            copiedImg
                                        )
                                    )
                                }
                            }

                            val intent = if (uris.size > 1) {
                                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                                    type = "*/*"
                                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                                    putExtra(Intent.EXTRA_SUBJECT, title)
                                    putExtra(Intent.EXTRA_TEXT, body)
                                }
                            } else {
                                Intent(Intent.ACTION_SEND).apply {
                                    type = mimeType
                                    putExtra(Intent.EXTRA_STREAM, reportUri)
                                    putExtra(Intent.EXTRA_SUBJECT, title)
                                    putExtra(Intent.EXTRA_TEXT, body)
                                }
                            }
                            if (!recipientEmail.isNullOrEmpty()) {
                                intent.putExtra(Intent.EXTRA_EMAIL, arrayOf(recipientEmail))
                            }
                            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            val chooserTitle = if (!recipientEmail.isNullOrEmpty()) "Send report via email" else "Send Iky report"
                            val chooser = Intent.createChooser(intent, chooserTitle)
                            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(chooser)
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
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
            return
        }
        if (requestCode == REQ_PICK_SCREENSHOT) {
            val res = pendingScreenshotResult
            pendingScreenshotResult = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                res?.success(null)
                return
            }
            val uri = data.data!!
            try {
                val rawBytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (rawBytes == null || rawBytes.isEmpty()) {
                    res?.success(mapOf("ok" to false, "reason" to "Could not read selected image."))
                    return
                }
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
                var sample = 1
                val maxDim = maxOf(bounds.outWidth, bounds.outHeight)
                while (maxDim / sample > 1280) {
                    sample *= 2
                }
                val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sample }
                val bmp = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
                if (bmp == null) {
                    res?.success(mapOf("ok" to false, "reason" to "Selected file is not a supported image."))
                    return
                }
                val outBytes = ByteArrayOutputStream()
                var quality = 82
                var scaled = bmp
                if (maxOf(bmp.width, bmp.height) > 1280) {
                    val scale = 1280f / maxOf(bmp.width, bmp.height).toFloat()
                    scaled = Bitmap.createScaledBitmap(
                        bmp,
                        (bmp.width * scale).toInt().coerceAtLeast(1),
                        (bmp.height * scale).toInt().coerceAtLeast(1),
                        true
                    )
                }
                do {
                    outBytes.reset()
                    scaled.compress(Bitmap.CompressFormat.JPEG, quality, outBytes)
                    quality -= 10
                } while (outBytes.size() > 1_000_000 && quality >= 30)

                val shareDir = File(cacheDir, "feedback_share").apply { mkdirs() }
                val dest = File(shareDir, "iky_screenshot_${System.currentTimeMillis()}.jpg")
                dest.writeBytes(outBytes.toByteArray())
                if (scaled !== bmp) scaled.recycle()
                bmp.recycle()
                res?.success(mapOf(
                    "ok" to true,
                    "path" to dest.absolutePath,
                    "name" to dest.name,
                    "bytes" to outBytes.size()
                ))
            } catch (_: Throwable) {
                res?.success(mapOf("ok" to false, "reason" to "Could not process screenshot."))
            }
            return
        }
    }
}
