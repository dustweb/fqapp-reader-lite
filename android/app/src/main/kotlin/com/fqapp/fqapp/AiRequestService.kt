package com.fqapp.fqapp

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.net.wifi.WifiManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat

internal data class AiTaskProgress(
    val leaseId: String,
    val title: String,
    val text: String,
    val completed: Int,
    val total: Int,
    val finished: Boolean,
    val live: Boolean,
) {
    val percent: Int get() = if (total > 0) (completed * 100L / total).toInt() else 0

    companion object {
        fun parse(arguments: Any?): AiTaskProgress? {
            val data = arguments as? Map<*, *> ?: return null
            val id = (data["leaseId"] as? String)?.takeIf { it.isNotBlank() } ?: return null
            val title = (data["title"] as? String)?.takeIf { it.isNotBlank() } ?: return null
            val text = (data["text"] as? String)?.takeIf { it.isNotBlank() } ?: return null
            val total = (data["total"] as? Int)?.coerceAtLeast(0) ?: 0
            val done = (data["completed"] as? Int)?.coerceIn(0, total) ?: 0
            val finished = data["finished"] == true
            return AiTaskProgress(id, title, text, done, total, finished,
                data["live"] == true && !finished && total > done)
        }
    }
}

/**
 * Keeps the process and network alive while an AI HTTP request is in flight.
 *
 * The service is reference-counted by [acquire]/[release]. It is started only
 * while an Activity is resumed (Android 12+ rejects background FGS starts);
 * once running, another request may join from the background.
 *
 * The notification intentionally contains no chapter title or body text.
 */
class AiRequestService : Service() {
    private var foregroundStarted = false
    private var wakeLock: PowerManager.WakeLock? = null
    private val handler = Handler(Looper.getMainLooper())
    private var wakeRenewal: Runnable? = null
    private var wakeSessionStartedAt = 0L
    private val wifiLocks = mutableListOf<WifiManager.WifiLock>()
    private var status: AiTaskProgress? = null
    private var lastPosted = 0L
    private val postLatest = Runnable { postStatus() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_ACQUIRE -> startOrJoin(startId)
            ACTION_STOP -> {
                Log.w(TAG, "stopped by notification")
                AiRequestServiceRegistry.onUserStopped()
                stopSelf()
            }
            else -> {
                // Android may restart a foreground service with a null intent
                // while the app is moving between foreground and background.
                // Treat that as a resume, not as a stop request.
                Log.i(TAG, "service restart intent action=${intent?.action}")
                if (AiRequestServiceRegistry.hasLeases()) {
                    startOrJoin(startId)
                } else {
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun startOrJoin(startId: Int) {
        try {
            if (!foregroundStarted) {
                val notification = buildNotification()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    ServiceCompat.startForeground(
                        this,
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
                foregroundStarted = true
            }
            acquireWakeLock()
            scheduleWakeRenewal()
            acquireWifiLock()
            Log.i(
                TAG,
                "foreground ready wake=${wakeLock?.isHeld == true} wifi=${wifiLocks.isNotEmpty()}",
            )
            AiRequestServiceRegistry.onStarted(this)
        } catch (error: Throwable) {
            Log.e(TAG, "startForeground failed", error)
            AiRequestServiceRegistry.onStartFailed(error)
            stopSelf(startId)
        }
    }

    /** Updates the visible status without changing the foreground lease. */
    internal fun updateNotification(update: AiTaskProgress) {
        if (!foregroundStarted || status == update) return
        status = update
        // Cached chapters can complete faster than SystemUI accepts updates.
        handler.removeCallbacks(postLatest)
        val delay = lastPosted + 350L - SystemClock.elapsedRealtime()
        if (delay > 0 && !update.finished) {
            handler.postDelayed(postLatest, delay)
        } else {
            postStatus()
        }
    }

    internal val activeLeaseId: String? get() = status?.leaseId

    /** Re-evaluate notification permissions even when chapter progress has not changed. */
    internal fun refreshNotification() {
        if (status?.finished != false) return
        handler.removeCallbacks(postLatest)
        postStatus()
    }

    private fun postStatus() {
        if (!foregroundStarted) return
        lastPosted = SystemClock.elapsedRealtime()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        try {
            manager.notify(NOTIFICATION_ID, buildNotification())
        } catch (error: RuntimeException) {
            // A vendor may reject a promoted notification even after the
            // permission check. Keep the original foreground service alive.
            Log.w(TAG, "Progress notification unavailable", error)
            runCatching { manager.notify(NOTIFICATION_ID, buildNotification(standardOnly = true)) }
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15 caps dataSync foreground services. Never leave a stuck
        // notification behind; the next app start reconciles the request ledger.
        Log.w(TAG, "dataSync foreground service timed out")
        releaseWakeLock()
        releaseWifiLock()
        AiRequestServiceRegistry.onTimedOut()
        stopSelf()
    }

    override fun onDestroy() {
        val expected = AiRequestServiceRegistry.isStoppingNormally()
        AiRequestServiceRegistry.onDestroyed(this)
        if (!expected) Log.w(TAG, "service destroyed unexpectedly")
        foregroundStarted = false
        handler.removeCallbacks(postLatest)
        releaseWakeLock()
        releaseWifiLock()
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = power.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "fqapp:ai-request",
        ).apply {
            setReferenceCounted(false)
            acquire(WAKE_LOCK_TIMEOUT_MS)
        }
    }

    /** A long task can outlive one timeout; renew only while leases exist. */
    private fun scheduleWakeRenewal() {
        if (wakeRenewal != null) return
        if (wakeSessionStartedAt == 0L) {
            wakeSessionStartedAt = SystemClock.elapsedRealtime()
        }
        val renewal = object : Runnable {
            override fun run() {
                wakeRenewal = null
                if (!AiRequestServiceRegistry.hasLeases()) {
                    releaseWakeLock()
                    return
                }
                val elapsed = SystemClock.elapsedRealtime() - wakeSessionStartedAt
                if (elapsed >= WAKE_SESSION_MAX_MS) {
                    Log.w(TAG, "wake session safety limit reached; not renewing")
                    return
                }
                // Release and reacquire so the timeout starts from now rather
                // than expiring at the original 30-minute mark.
                wakeLock?.let { lock -> if (lock.isHeld) lock.release() }
                wakeLock = null
                acquireWakeLock()
                scheduleWakeRenewal()
            }
        }
        wakeRenewal = renewal
        handler.postDelayed(renewal, WAKE_RENEW_INTERVAL_MS)
    }

    private fun releaseWakeLock() {
        wakeRenewal?.let { handler.removeCallbacks(it) }
        wakeRenewal = null
        wakeSessionStartedAt = 0L
        val lock = wakeLock ?: return
        wakeLock = null
        if (lock.isHeld) lock.release()
    }

    private fun acquireWifiLock() {
        if (wifiLocks.isNotEmpty()) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return
        val modes = buildList {
            add(WifiManager.WIFI_MODE_FULL)
            add(WifiManager.WIFI_MODE_FULL_HIGH_PERF)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                add(WifiManager.WIFI_MODE_FULL_LOW_LATENCY)
            }
        }
        for (mode in modes.distinct()) {
            try {
                val lock = wifi.createWifiLock(mode, "fqapp:ai-request").apply {
                    setReferenceCounted(false)
                    acquire()
                }
                wifiLocks.add(lock)
            } catch (error: Throwable) {
                Log.w(TAG, "wifi lock mode $mode unavailable", error)
            }
        }
        Log.i(TAG, "wifi locks=${wifiLocks.size}")
    }

    private fun releaseWifiLock() {
        val locks = wifiLocks.toList()
        wifiLocks.clear()
        for (lock in locks) {
            try {
                if (lock.isHeld) lock.release()
            } catch (error: Throwable) {
                Log.w(TAG, "wifi lock release failed", error)
            }
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.ai_request_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = getString(R.string.ai_request_channel_name)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(standardOnly: Boolean = false): Notification {
        val task = status
        val open = Intent(this, MainActivity::class.java).apply {
            if (task != null) {
                action = ACTION_OPEN
                putExtra("leaseId", task.leaseId)
            }
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, AiRequestService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val text = when {
            task == null -> getString(R.string.ai_request_notification_text)
            task.total > 0 -> getString(R.string.ai_request_progress, task.completed, task.total, task.text)
            else -> task.text
        }
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_ai_progress)
            .setContentTitle(task?.title ?: getString(R.string.ai_request_notification_title))
            .setContentText(text)
            .setContentIntent(contentIntent)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(task?.finished != true)
            .setSilent(true)
        if (task?.finished == true) return builder.build()
        builder.addAction(0, getString(R.string.ai_request_stop), stopIntent)
        if (!standardOnly && Build.VERSION.SDK_INT >= 36 && task != null && task.total > 0) {
            val style = NotificationCompat.ProgressStyle()
                .addProgressSegment(NotificationCompat.ProgressStyle.Segment(task.total))
                .setProgress(task.completed)
            builder.setStyle(style)
            if (task.live && NotificationManagerCompat.from(this).canPostPromotedNotifications()) {
                builder.setRequestPromotedOngoing(true)
                    .setShortCriticalText("${task.percent}%")
            }
        } else {
            builder.setProgress(task?.total ?: 0, task?.completed ?: 0, task == null || task.total == 0)
        }
        return builder.build()
    }

    companion object {
        private const val TAG = "AiRequestService"
        private const val CHANNEL_ID = "ai_request"
        private const val NOTIFICATION_ID = 0x41A1
        const val ACTION_OPEN = "com.fqapp.fqapp.ai.OPEN"
        private const val ACTION_ACQUIRE = "com.fqapp.fqapp.ai.ACQUIRE"
        private const val ACTION_STOP = "com.fqapp.fqapp.ai.STOP"
        private const val WAKE_LOCK_TIMEOUT_MS = 30 * 60 * 1000L
        private const val WAKE_RENEW_INTERVAL_MS = 10 * 60 * 1000L
        private const val WAKE_SESSION_MAX_MS = 6 * 60 * 60 * 1000L
    }
}
