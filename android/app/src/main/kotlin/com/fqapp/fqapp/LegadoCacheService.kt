package com.fqapp.fqapp

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel

/** Keeps the Flutter worker runnable during an explicit Legado cache batch. */
class LegadoCacheService : Service() {
    // All plugin, service and notification action callbacks run on the main thread.
    companion object {
        private const val TAG = "LegadoCacheService"
        private const val CHANNEL_ID = "legado_cache"
        private const val NOTICE = 0x41A2
        private const val PAUSED_NOTICE = 0x41A3
        private const val START = "com.fqapp.fqapp.cache.START"
        private val handler = Handler(Looper.getMainLooper())
        private val controls = LegadoCacheControls()
        private var owner: MethodChannel? = null
        private var active: LegadoCacheService? = null
        private var interruptedSession: String? = null
        private val waiting = mutableListOf<MethodChannel.Result>()
        private var context: Context? = null
        private val lifecycle: LegadoCacheLifecycle = LegadoCacheLifecycle(object : LegadoCacheLifecycle.Host {
            override fun start() {
                try {
                    val app = context ?: return
                    val intent = Intent(app, LegadoCacheService::class.java).setAction(START)
                    ContextCompat.startForegroundService(app, intent)
                    handler.postDelayed(startDeadline, 5_000L)
                } catch (error: RuntimeException) {
                    Log.w(TAG, "Cannot start cache service", error)
                    clear("无法启动后台缓存服务")
                }
            }

            override fun stop() {
                val service = active
                active = null
                service?.finish()
            }

            override fun showPaused() = postPausedNotification()

            override fun removePaused() {
                context?.let { notificationManager(it).cancel(PAUSED_NOTICE) }
            }

            override fun render(immediate: Boolean) {
                active?.render(immediate)
            }
        })
        private val startDeadline = Runnable {
            clear("书源缓存服务启动超时")
        }

        internal fun initialize(context: Context) {
            if (owner != null) return
            this.context = context.applicationContext
            // A normal paused notification can survive process death. The cold
            // queue remains silent until the user resumes from the app.
            notificationManager(context).cancel(PAUSED_NOTICE)
        }

        internal fun update(
            context: Context,
            channel: MethodChannel,
            progress: LegadoCacheProgress,
            result: MethodChannel.Result,
        ) {
            // Progress already queued in Flutter can cross the timeout message.
            // Do not restart a timed-out dataSync job before its explicit stop.
            if (interruptedSession == progress.session) {
                result.error("FOREGROUND_UNAVAILABLE", "后台缓存服务已停止", null)
                return
            }
            if (owner !== channel && owner != null) clear()
            if (owner == null && progress.running == 0) {
                // Restoring a paused queue must not start a background service.
                result.success(null)
                return
            }
            this.context = context.applicationContext
            owner = channel
            val changed = controls.update(progress)
            // Pausing may race with an accepted START. Keep its original result
            // pending until Android delivers START and its contract is fulfilled.
            val awaitingForeground = progress.running > 0 && active == null
            if (awaitingForeground) waiting.add(result)
            lifecycle.update(progress.running > 0, changed)
            if (!awaitingForeground) result.success(null)
        }

        internal fun stop(channel: MethodChannel) {
            if (owner == null || channel === owner) {
                interruptedSession = null
                clear()
            }
        }

        internal fun refresh(channel: MethodChannel) {
            if (channel !== owner) return
            if (controls.progress?.running == 0) postPausedNotification()
            else active?.render(immediate = true)
        }

        internal fun action(context: Context, action: String?, buttonId: String?) {
            if (owner == null || action == null || !controls.accepts(action, buttonId)) {
                // A process restart has no live Dart owner for this notification.
                if (owner == null) notificationManager(context).cancel(PAUSED_NOTICE)
                return
            }
            sendAction(action)
        }

        private fun sendAction(action: String) {
            val session = controls.progress?.session ?: return
            owner?.invokeMethod("action", mapOf("session" to session, "action" to action))
        }

        private fun notificationManager(context: Context) =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        private fun createChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= 26) {
                notificationManager(context).createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        context.getString(R.string.legado_cache_channel),
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply { setShowBadge(false) },
                )
            }
        }

        private fun postPausedNotification() {
            val app = context ?: return
            if (owner == null || controls.progress?.running != 0) return
            try {
                createChannel(app)
                notificationManager(app).notify(PAUSED_NOTICE, notification(app))
            } catch (error: RuntimeException) {
                Log.w(TAG, "Cannot post paused cache notification", error)
            }
        }

        private fun reply(error: String? = null) {
            // Cancelling while START is in flight must not disable its watchdog.
            if (!lifecycle.starting) handler.removeCallbacks(startDeadline)
            for (result in waiting) {
                if (error == null) result.success(null)
                else result.error("FOREGROUND_UNAVAILABLE", error, null)
            }
            waiting.clear()
        }

        private fun clear(error: String? = null) {
            owner = null
            controls.clear()
            if (error == null) lifecycle.clear() else lifecycle.startFailed()
            reply(error)
        }

        private fun notification(context: Context): Notification {
            val open = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val genericTitle = context.getString(R.string.legado_cache_channel)
            val builder = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentIntent(PendingIntent.getActivity(context, NOTICE, open, PendingIntent.FLAG_IMMUTABLE))
                .setContentTitle(genericTitle)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setOngoing(true)
                .setSilent(true)
            val status = controls.progress ?: return builder.build()
            val multiple = status.books > 1
            val title = if (multiple) {
                context.getString(R.string.legado_cache_multi, status.books)
            } else {
                status.title.ifBlank { genericTitle }
            }
            val running = status.running > 0
            val text = if (running) R.string.legado_cache_running else R.string.legado_cache_paused
            val toggle = when {
                multiple && running -> R.string.legado_cache_pause_all
                multiple -> R.string.legado_cache_resume_all
                running -> R.string.legado_cache_pause
                else -> R.string.legado_cache_resume
            }
            val cancel = if (multiple) R.string.legado_cache_cancel_all else R.string.legado_cache_cancel
            return builder.setContentTitle(title)
                .setContentText(context.getString(text, status.completed, status.total))
                .setProgress(100, status.percent, status.total == 0)
                .addAction(0, context.getString(toggle), actionIntent(context, status.toggle))
                .addAction(0, context.getString(cancel), actionIntent(context, "cancel"))
                .build()
        }

        private fun actionIntent(context: Context, action: String): PendingIntent {
            // Intent extras do not participate in PendingIntent identity. Put an
            // opaque generation in the URI, never a book name or source address.
            val intent = Intent(context, LegadoCacheActionReceiver::class.java)
                .setAction(action)
                .setData(Uri.fromParts("fqcache", controls.buttonId, null))
            return PendingIntent.getBroadcast(context, NOTICE, intent, PendingIntent.FLAG_IMMUTABLE)
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var lastPost = 0L
    private val postLatest = Runnable { postNotification() }
    private val manager get() = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        if (action == START) {
            if (active !== this) startBatch()
        } else if (active !== this) {
            // A stale action may arrive after the isolate or its task has gone.
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun startBatch() {
        try {
            createChannel(this)
            // Even a tiny batch can finish before Android delivers START.
            // Fulfil the foreground contract before stopping in that case.
            val type = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
            ServiceCompat.startForeground(this, NOTICE, notification(this), type)
        } catch (error: RuntimeException) {
            Log.w(TAG, "Cannot enter foreground", error)
            clear("无法开启前台缓存")
            stopSelf()
            return
        }
        if (!lifecycle.started() || owner == null) {
            finish()
            reply()
            return
        }
        active = this
        lastPost = SystemClock.elapsedRealtime()
        updateWakeLock()
        reply()
    }

    private fun render(immediate: Boolean) {
        updateWakeLock()
        handler.removeCallbacks(postLatest)
        val delay = lastPost + 500L - SystemClock.elapsedRealtime()
        if (immediate || delay <= 0) postNotification() else handler.postDelayed(postLatest, delay)
    }

    private fun postNotification() {
        if (active !== this) return
        lastPost = SystemClock.elapsedRealtime()
        try {
            manager.notify(NOTICE, notification(this))
        } catch (error: RuntimeException) {
            Log.w(TAG, "Cannot refresh cache notification", error)
        }
    }

    private fun updateWakeLock() {
        if (controls.progress?.running == 0) {
            releaseWakeLock()
            return
        }
        if (wakeLock?.isHeld == true) return
        try {
            val power = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "fqapp:legado-cache").apply {
                setReferenceCounted(false)
                acquire(30 * 60_000L)
            }
        } catch (error: RuntimeException) {
            Log.w(TAG, "Cannot keep cache worker awake", error)
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    private fun finish() {
        handler.removeCallbacks(postLatest)
        releaseWakeLock()
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun interrupted() {
        interruptedSession = controls.progress?.session
        try {
            sendAction("timeout")
        } finally {
            clear()
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        if (active === this) interrupted() else finish()
    }

    override fun onDestroy() {
        handler.removeCallbacks(postLatest)
        releaseWakeLock()
        if (active === this) {
            // Unexpected destruction cannot leave Dart holding a live lease.
            active = null
            interrupted()
        }
        super.onDestroy()
    }
}
