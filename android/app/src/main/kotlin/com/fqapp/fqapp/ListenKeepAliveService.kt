package com.fqapp.fqapp

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.media.app.NotificationCompat.MediaStyle
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference

// androidx.media:media 1.7.0 把这三个类只发在 android.support.v4.media 下
// （androidx/media/session/ 里只有 MediaButtonReceiver）。写成 androidx.media.session
// 会直接编译不过——别照直觉"修正"回 androidx。
// 它们留在 import 块里会被 ktlint 的 import-ordering 判违规（注释阻住自动修复），
// 所以把说明放在导入之后，导入本身按字典序排：android.* → androidx.* → java.*。

/**
 * 听书 / 听视频（listen mode）的前台保活服务：
 * 1. 提高进程优先级，防 MIUI / HyperOS / ColorOS 等厂商系统冻结后台进程导致音频中断。
 * 2. 常驻媒体通知卡片：展示当前书名/剧名与章节名，提供「上一章/集」、「播放/暂停」、
 *    「下一章/集」、「关闭」控制。
 * 3. 点击通知主体或系统媒体卡片快速拉起应用回到播放页。
 *
 * Note: 通知走 MediaStyle + MediaSessionCompat，不是普通通知——普通通知在 Android 12+
 * 折叠态不显示动作按钮，也不会进系统媒体卡片 / 锁屏媒体控制 / 耳机按键路由。
 *
 * 通知与媒体会话共用清晰书封。小米设备在
 * 无图时使用品牌渐变，其他设备仍由系统回退到应用图标。
 */
class ListenKeepAliveService : Service() {

    private var currentTitle: String = ""

    /** 通知大图的缓存（同一张封面只下载 + 解码一次）。 */
    private val coverCache = CoverBitmapCache<Bitmap>()
    private val fallbackArtwork by lazy {
        val size = 160
        Bitmap.createBitmap(defaultArtworkPixels(size), size, size, Bitmap.Config.ARGB_8888)
    }

    /** 只是取封面，不阻塞 `onStartCommand`：网络请求不能跑在主线程。 */
    private val coverLoader = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "fqapp-listen-cover").apply { isDaemon = true }
    }

    // A blocked socket must be disconnected outside both the main thread
    // and the single worker currently waiting for its response.
    private val coverConnection = AtomicReference<HttpURLConnection?>()
    private val coverCloser = Executors.newSingleThreadExecutor()

    private var currentEpisode: String = ""
    private val mediaSession = ListenMediaSession(::createMediaSession) { session ->
        session.setCallback(null)
        session.isActive = false
        session.release()
    }
    private var chapterId: String = ""
    private var hasPrev = false
    private var hasNext = false
    private var seekSupported = false
    private val canSeek: Boolean
        get() = seekSupported && mediaSession.owner.isNotBlank() && chapterId.isNotBlank() && progress.durationMs > 0
    private var progress = ListenProgress(0, 0, 1f, false, 0)
    private var textPercent: Int? = null
    private data class NotificationContent(
        val owner: String,
        val chapterId: String,
        val title: String,
        val subtitle: String,
        val cover: Bitmap?,
        val durationMs: Long,
        val showPause: Boolean,
        val hasPrev: Boolean,
        val hasNext: Boolean
    )
    private var published: NotificationContent? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val updateProgress = object : Runnable {
        override fun run() {
            val now = SystemClock.elapsedRealtime()
            refreshNotification(now)
            scheduleProgress(now)
        }
    }

    private fun scheduleProgress(now: Long) {
        mainHandler.removeCallbacks(updateProgress)
        // Speech progress follows engine callbacks even if the estimated clock drifts.
        if (textPercent != null) return
        val delay = progress.nextUpdateDelayMs(now) ?: return
        mainHandler.postDelayed(updateProgress, delay)
    }

    private fun progressText(now: Long, percent: Int?): String {
        if (percent == null) return currentEpisode.ifBlank { getString(R.string.listen_notification_text) }
        val estimated = textPercent != null
        val seconds = progress.remainingBucketSecondsAt(if (estimated) progress.updatedAtMs else now)
        return listenSubtitle(
            currentTitle, currentEpisode, getString(R.string.listen_percent, percent),
            remainingText(seconds, estimated)
        )
    }

    private fun remainingText(seconds: Long, estimated: Boolean): String? {
        when (seconds) {
            0L -> return null
            10L -> return getString(if (estimated) R.string.listen_estimated_ending else R.string.listen_ending)
            59L -> return getString(
                if (estimated) R.string.listen_estimated_under_minute else R.string.listen_under_minute
            )
        }
        val minutes = seconds / 60
        val duration = when {
            minutes < 60 -> getString(R.string.listen_minutes, minutes)
            minutes % 60 == 0L -> getString(R.string.listen_hours, minutes / 60)
            else -> getString(R.string.listen_hours_minutes, minutes / 60, minutes % 60)
        }
        return getString(if (estimated) R.string.listen_estimated_remaining else R.string.listen_remaining, duration)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            stopForeground(true)
        }
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
            .cancel(NOTIFICATION_ID)
        mediaSession.clear()
        ensureCover("", CoverNetwork.OFFLINE)
        coverLoader.shutdownNow()
        coverCloser.shutdown()
        super.onDestroy()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    getString(R.string.listen_channel_name),
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = getString(R.string.listen_channel_name)
                    setShowBadge(false)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                manager.createNotificationChannel(channel)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        if (action != null) {
            // A delayed button must not stop the replacement session's service.
            val id = intent.data?.schemeSpecificPart
            if (!mediaSession.accepts(id)) {
                if (mediaSession.owner.isBlank()) stopSelf(startId)
                return START_NOT_STICKY
            }
            fun dispatchTransport(command: String) {
                NativePlayerPlugin.dispatchNotificationAction(command, mapOf(EXTRA_OWNER to mediaSession.owner)) {
                    mediaSession.accepts(id)
                }
            }
            when (action) {
                ACTION_PLAY, ACTION_PAUSE -> {
                    dispatchTransport(
                        if (action == ACTION_PLAY) ACTION_NAME_PLAY else ACTION_NAME_PAUSE
                    )
                    return START_NOT_STICKY
                }

                ACTION_PREV -> {
                    if (hasPrev) dispatchTransport(ACTION_NAME_PREV)
                    return START_NOT_STICKY
                }

                ACTION_NEXT -> {
                    if (hasNext) dispatchTransport(ACTION_NAME_NEXT)
                    return START_NOT_STICKY
                }

                ACTION_STOP -> {
                    dispatchTransport(ACTION_NAME_STOP)
                    stopSelf()
                    return START_NOT_STICKY
                }
            }
        }

        val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: currentTitle.takeIf { it.isNotBlank() }
            ?: getString(R.string.listen_notification_title)
        val episode = intent?.getStringExtra(EXTRA_EPISODE)
            ?: currentEpisode
        val playing = intent?.getBooleanExtra(EXTRA_PLAYING, false) == true
        val now = SystemClock.elapsedRealtime()
        progress = ListenProgress(
            intent?.getLongExtra(EXTRA_POSITION_MS, 0) ?: 0,
            intent?.getLongExtra(EXTRA_DURATION_MS, 0) ?: 0,
            intent?.getFloatExtra(EXTRA_SPEED, 1f) ?: 1f,
            playing,
            now,
            intent?.getBooleanExtra(EXTRA_PLAY_WHEN_READY, playing) ?: playing
        )
        textPercent = intent?.getIntExtra(EXTRA_TEXT_PERCENT, -1)?.takeIf { it in 0..100 }

        currentTitle = title
        currentEpisode = episode
        val session = mediaSession.update(intent?.getStringExtra(EXTRA_OWNER).orEmpty())
        chapterId = intent?.getStringExtra(EXTRA_CHAPTER_ID).orEmpty()
        hasPrev = intent?.getBooleanExtra(EXTRA_HAS_PREV, true) == true
        hasNext = intent?.getBooleanExtra(EXTRA_HAS_NEXT, true) == true
        seekSupported = intent?.getBooleanExtra(EXTRA_SEEK_SUPPORTED, false) == true
        if (intent != null) {
            val policy = when {
                intent.getBooleanExtra(EXTRA_COVER_OFFLINE_ONLY, false) -> CoverNetwork.OFFLINE
                intent.getBooleanExtra(EXTRA_COVER_WIFI_ONLY, false) -> CoverNetwork.WIFI
                else -> CoverNetwork.ANY
            }
            ensureCover(intent.getStringExtra(EXTRA_COVER_URL).orEmpty(), policy)
        }
        // Position corrections still reach the system clock even when none
        // of the visible notification fields have changed.
        refreshNotification(now)
        syncPlaybackState(session)
        scheduleProgress(now)
        return START_NOT_STICKY
    }

    private fun buildNotification(session: MediaSessionCompat, subtitle: String, percent: Int?): Notification {
        val showPause = progress.playWhenReady

        val contentPendingIntent = contentIntent()

        // Extras alone do not distinguish PendingIntents. Keep button identities
        // stable within a session and separate across owners.
        fun button(request: Int, action: String) = PendingIntent.getService(
            this,
            request,
            Intent(this, ListenKeepAliveService::class.java)
                .setAction(action)
                .setData(Uri.fromParts("fqapp-listen", mediaSession.buttonId, null)),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val compactActions = 1 + (if (hasPrev) 1 else 0) + (if (hasNext) 1 else 0)
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(currentTitle)
            .setContentText(subtitle)
            .setContentIntent(contentPendingIntent)
            .setOngoing(showPause)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            // 媒体通知样式：折叠态直接露出控制，并进系统媒体卡片/锁屏媒体控制。
            // 普通通知在 Android 12+ 会把动作按钮藏在展开态里，且不进媒体区。
            .setStyle(
                MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(*IntArray(compactActions) { it })
            )

        // ROMs that read standard notification extras instead of extrapolating
        // the media clock can still display the same chapter percentage.
        percent?.let {
            builder.setProgress(100, it, false)
        }

        // 大图 = 当前作品封面。没封面（或还没下载完）时不设，系统会用应用
        // 图标补位——这正是 issue #123 里「一大一小两个应用图标」的现状。
        coverCache.value?.let { builder.setLargeIcon(it) }

        // 上一章 / 上一集
        val prevIntent = button(REQUEST_PREV, ACTION_PREV)
        if (hasPrev) builder.addAction(
            NotificationCompat.Action.Builder(
                android.R.drawable.ic_media_previous,
                getString(R.string.listen_prev),
                prevIntent
            ).build()
        )

        // 播放 / 暂停
        val playPauseIcon = if (showPause) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val playPauseText = if (showPause) getString(R.string.listen_pause) else getString(R.string.listen_play)
        val playPauseIntent = button(REQUEST_PLAY_PAUSE, if (showPause) ACTION_PAUSE else ACTION_PLAY)
        builder.addAction(
            NotificationCompat.Action.Builder(
                playPauseIcon,
                playPauseText,
                playPauseIntent
            ).build()
        )

        // 下一章 / 下一集
        val nextIntent = button(REQUEST_NEXT, ACTION_NEXT)
        if (hasNext) builder.addAction(
            NotificationCompat.Action.Builder(
                android.R.drawable.ic_media_next,
                getString(R.string.listen_next),
                nextIntent
            ).build()
        )

        // 关闭：暂停并撤掉常驻通知。播放中通知是 ongoing，没有这个按钮用户划不掉它。
        val stopIntent = button(REQUEST_STOP, ACTION_STOP)
        builder.addAction(
            NotificationCompat.Action.Builder(
                android.R.drawable.ic_menu_close_clear_cancel,
                getString(R.string.listen_stop),
                stopIntent
            ).build()
        )

        return builder.build()
    }

    private fun ensureCover(url: String, policy: CoverNetwork) {
        val previous = coverCache.pending
        val next = coverCache.select(url, policy)
        if (previous != null && !coverCache.isCurrent(previous)) {
            coverConnection.getAndSet(null)?.let { stale ->
                coverCloser.execute { runCatching { stale.disconnect() } }
            }
        }
        if (next != null) loadCover(next)
    }

    private fun loadCover(request: CoverBitmapCache.Request) {
        if (!coverCache.isCurrent(request) || coverLoader.isShutdown) return
        coverLoader.execute {
            val result = try {
                fetchListenCover(
                    current = { coverCache.isCurrent(request) },
                    open = { openCover(request)?.also { coverConnection.set(it) } },
                    decode = ::decodeListenCover
                )
            } finally {
                coverConnection.set(null)
            }
            mainHandler.post {
                if (mediaSession.current == null || !coverCache.isCurrent(request)) return@post
                when (result) {
                    is CoverFetch.Loaded -> {
                        if (coverCache.accept(request, result.value)) refreshNotification()
                    }
                    CoverFetch.Retry -> {
                        val next = coverCache.retry(request)
                        if (next == null) {
                            coverCache.accept(request, null)
                        } else {
                            mainHandler.postDelayed({ loadCover(next) }, next.delayMs)
                        }
                    }
                    CoverFetch.Blocked -> coverCache.select(request.url, CoverNetwork.OFFLINE)
                    CoverFetch.Rejected -> coverCache.accept(request, null, permanent = true)
                }
            }
        }
    }

    /** 封面和文案刷新不应重置媒体会话的播放时钟。 */
    private fun refreshNotification(now: Long = SystemClock.elapsedRealtime()) {
        val session = mediaSession.current ?: return
        // Cover callbacks may arrive between clock ticks. Publish one sample
        // for SystemUI's progress extras, subtitle and media metadata.
        val percent = textPercent ?: progress.percentAt(now)
        val subtitle = progressText(now, percent)
        val content = NotificationContent(
            mediaSession.owner, chapterId, currentTitle, subtitle, coverCache.value,
            progress.durationMs, progress.playWhenReady, hasPrev, hasNext
        )
        if (published == content) return
        val notification = buildNotification(session, subtitle, percent)
        syncMetadata(session, subtitle)
        if (published != null) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, notification)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        published = content
    }

    private fun openCover(request: CoverBitmapCache.Request): HttpURLConnection? {
        val source = URL(request.url)
        if (source.protocol != "https" && source.protocol != "http") throw MalformedURLException()
        // Check each attempt and pin it to that network. The device can
        // switch transports while a retry waits for its backoff timer.
        val connection = when (request.network) {
            CoverNetwork.OFFLINE -> return null
            CoverNetwork.WIFI -> {
                val manager = getSystemService(ConnectivityManager::class.java) ?: return null
                val network = manager.activeNetwork ?: return null
                val caps = manager.getNetworkCapabilities(network) ?: return null
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ||
                    !isWifiOnlyCoverNetwork(caps::hasTransport)
                ) return null
                network.openConnection(source)
            }
            CoverNetwork.ANY -> source.openConnection()
        } as? HttpURLConnection ?: throw MalformedURLException()
        connection.connectTimeout = COVER_TIMEOUT_MS
        connection.readTimeout = COVER_TIMEOUT_MS
        connection.instanceFollowRedirects = true
        connection.setRequestProperty("User-Agent", "fqapp")
        return connection
    }

    /** 点击通知卡片 / 系统媒体卡片都拉起主界面。 */
    private fun contentIntent(): PendingIntent? {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        } ?: return null
        return PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    /**
     * 通知用的媒体会话：系统媒体卡片、锁屏控制与耳机/蓝牙按键都靠它路由。
     * 回调与通知按钮共用 [NativePlayerPlugin.dispatchNotificationAction] 这一条通路，
     * 不另起一套控制逻辑。
     */
    private fun createMediaSession(owner: String, isCurrent: () -> Boolean): MediaSessionCompat {
        val session = MediaSessionCompat(this, MEDIA_SESSION_TAG)
        session.setCallback(object : MediaSessionCompat.Callback() {
            private fun dispatchTransport(action: String) {
                if (!isCurrent()) return
                NativePlayerPlugin.dispatchNotificationAction(action, mapOf(EXTRA_OWNER to owner), isCurrent)
            }

            override fun onPlay() = dispatchTransport(ACTION_NAME_PLAY)

            override fun onPause() = dispatchTransport(ACTION_NAME_PAUSE)

            override fun onSkipToPrevious() {
                if (hasPrev) dispatchTransport(ACTION_NAME_PREV)
            }

            override fun onSkipToNext() {
                if (hasNext) dispatchTransport(ACTION_NAME_NEXT)
            }

            override fun onSeekTo(pos: Long) {
                if (!isCurrent() || !canSeek) return
                NativePlayerPlugin.dispatchNotificationAction(
                    "seekTo",
                    mapOf(
                        EXTRA_OWNER to owner,
                        EXTRA_CHAPTER_ID to chapterId,
                        EXTRA_POSITION_MS to pos.coerceIn(0L, progress.durationMs)
                    ),
                    isCurrent
                )
            }

            override fun onStop() = dispatchTransport(ACTION_NAME_STOP)
        })
        session.setSessionActivity(contentIntent())
        session.isActive = true
        return session
    }

    private fun syncMetadata(session: MediaSessionCompat, subtitle: String) {
        val metadata = MediaMetadataCompat.Builder()
            .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_TITLE, currentTitle)
            .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, subtitle)
            .putString(MediaMetadataCompat.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, subtitle)
        if (progress.durationMs > 0) {
            metadata.putLong(MediaMetadataCompat.METADATA_KEY_DURATION, progress.durationMs)
        }
        val artwork = coverCache.value ?: if (useFallbackArtwork) fallbackArtwork else null
        artwork?.let { metadata.putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, it) }
        session.setMetadata(metadata.build())
    }

    private fun syncPlaybackState(session: MediaSessionCompat) {
        var actions = PlaybackStateCompat.ACTION_PLAY or
            PlaybackStateCompat.ACTION_PAUSE or
            PlaybackStateCompat.ACTION_PLAY_PAUSE or
            PlaybackStateCompat.ACTION_STOP
        if (hasPrev) actions = actions or PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS
        if (hasNext) actions = actions or PlaybackStateCompat.ACTION_SKIP_TO_NEXT
        if (canSeek) actions = actions or PlaybackStateCompat.ACTION_SEEK_TO
        session.setPlaybackState(
            PlaybackStateCompat.Builder()
                .setActions(actions)
                .setState(
                    progress.playbackState,
                    if (textPercent != null && progress.durationMs == 0L) {
                        PlaybackStateCompat.PLAYBACK_POSITION_UNKNOWN
                    } else {
                        progress.positionMs
                    },
                    if (progress.advancing) progress.speed else 0f,
                    progress.updatedAtMs
                )
                .build()
        )
    }

    companion object {
        const val CHANNEL_ID = "listen_playback"
        const val NOTIFICATION_ID = 47

        const val EXTRA_TITLE = "title"
        const val EXTRA_EPISODE = "episode"
        const val EXTRA_OWNER = "owner"
        const val EXTRA_CHAPTER_ID = "chapterId"
        const val EXTRA_SEEK_SUPPORTED = "seekSupported"
        const val EXTRA_TEXT_PERCENT = "textProgressPercent"
        const val EXTRA_PLAYING = "playing"
        const val EXTRA_PLAY_WHEN_READY = "playWhenReady"
        const val EXTRA_HAS_PREV = "hasPrev"
        const val EXTRA_HAS_NEXT = "hasNext"
        const val EXTRA_POSITION_MS = "positionMs"
        const val EXTRA_DURATION_MS = "durationMs"
        const val EXTRA_SPEED = "speed"
        const val EXTRA_COVER_URL = "coverUrl"
        const val EXTRA_COVER_WIFI_ONLY = "coverWifiOnly"
        const val EXTRA_COVER_OFFLINE_ONLY = "coverOfflineOnly"

        private const val ACTION_PLAY = "com.fqapp.fqapp.ACTION_PLAY"
        private const val ACTION_PAUSE = "com.fqapp.fqapp.ACTION_PAUSE"
        const val ACTION_PREV = "com.fqapp.fqapp.ACTION_PREV"
        const val ACTION_NEXT = "com.fqapp.fqapp.ACTION_NEXT"
        const val ACTION_STOP = "com.fqapp.fqapp.ACTION_STOP"

        private const val REQUEST_PREV = 101
        private const val REQUEST_PLAY_PAUSE = 102
        private const val REQUEST_NEXT = 103

        private const val REQUEST_STOP = 104

        private const val MEDIA_SESSION_TAG = "fqapp-listen"

        /** 封面下载的建连 / 读超时：后台服务里不能挂住太久。 */
        private const val COVER_TIMEOUT_MS = 8_000

        /** Dart 侧 `_handleRemoteAction` 认识的动作名；通知按钮与媒体会话共用一份。 */
        private const val ACTION_NAME_PLAY = "play"
        private const val ACTION_NAME_PAUSE = "pause"
        private const val ACTION_NAME_PREV = "prev"
        private const val ACTION_NAME_NEXT = "next"
        private const val ACTION_NAME_STOP = "stop"
    }
}
