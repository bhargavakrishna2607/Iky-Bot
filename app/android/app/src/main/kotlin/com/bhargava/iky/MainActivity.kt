package com.bhargava.iky

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.provider.CalendarContract
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.TimeZone

class MainActivity : FlutterFragmentActivity() {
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
                    else -> result.notImplemented()
                }
            }
    }
}
