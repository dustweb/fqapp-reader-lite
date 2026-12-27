package com.fqapp.fqapp

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** One visible, user-initiated download. The Dart worker still owns the
 * private file and all verification. Never restart a download or install. */
class UpdateDownloadService : Service() {
    companion object {
        private const val CHANNEL = "apk_updates"
        private const val NOTICE = 9203
        private var owner: Long? = null
        private var running: UpdateDownloadService? = null
        private var percent = 0
    }

    class Bridge(private val activity: Activity, messenger: BinaryMessenger) {
        private val channel = MethodChannel(messenger, "fqapp/update_progress")
        private var mine: Long? = null
        init {
            channel.setMethodCallHandler { call, result ->
                val id = (call.arguments as? Map<*, *>)?.get("id") as? Number
                val token = id?.toLong()
                if (token == null) {
                    result.success(false)
                } else when (call.method) {
                    "metered" -> result.success(runCatching {
                        activity.getSystemService(android.net.ConnectivityManager::class.java).isActiveNetworkMetered
                    }.getOrDefault(true))
                    "start" -> {
                        if (owner != null) {
                            result.success(false)
                        } else {
                            val ok = runCatching {
                                percent = 0
                                owner = token
                                mine = token
                                val intent = Intent(activity, UpdateDownloadService::class.java)
                                if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(intent)
                                else activity.startService(intent)
                            }.getOrNull() != null
                            if (!ok) release()
                            result.success(ok)
                            if (ok && Build.VERSION.SDK_INT >= 33 &&
                                activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                                val prefs = activity.getSharedPreferences(CHANNEL, MODE_PRIVATE)
                                if (!prefs.getBoolean("asked", false)) runCatching {
                                    activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTICE)
                                    prefs.edit().putBoolean("asked", true).apply()
                                }
                            }
                        }
                    }
                    "progress" -> {
                        if (token == owner && token == mine) {
                            val next = (call.argument<Int>("percent") ?: 0).coerceIn(0, 100)
                            if (next != percent) {
                                percent = next
                                running?.let { service ->
                                    runCatching { service.manager.notify(NOTICE, service.notification()) }
                                }
                            }
                        }
                        result.success(null)
                    }
                    "end" -> {
                        if (mine == token) release()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        private fun release() {
            if (mine != null && owner == mine) {
                owner = null
                running?.finish()
            }
            mine = null
        }
        fun close() {
            release()
            channel.setMethodCallHandler(null)
        }
    }

    private val manager get() = getSystemService(NotificationManager::class.java)
    private var wake: PowerManager.WakeLock? = null

    @Suppress("DEPRECATION")
    private fun notification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this)
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        if (launch != null) builder.setContentIntent(PendingIntent.getActivity(
            this, NOTICE, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        return builder.setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("正在下载应用更新")
            .setContentText(if (percent == 100) "正在校验安装包" else "$percent% · 点按返回应用")
            .setOnlyAlertOnce(true).setOngoing(true)
            .setProgress(100, percent, percent == 100).build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "应用更新下载", NotificationManager.IMPORTANCE_LOW))
            if (Build.VERSION.SDK_INT >= 29)
                startForeground(NOTICE, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(NOTICE, notification())
            running = this
            if (owner == null) finish()
            else if (wake == null) {
                wake = getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "fqapp:apk-update")
                    .apply { acquire(21 * 60_000L) }
            }
        } catch (_: Exception) {
            finish()
        }
        return START_NOT_STICKY
    }

    private fun finish() {
        if (running === this) running = null
        wake?.let { if (it.isHeld) it.release() }
        wake = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) = finish()
    override fun onDestroy() {
        if (running === this) running = null
        wake?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }
    override fun onBind(intent: Intent?): IBinder? = null
}
