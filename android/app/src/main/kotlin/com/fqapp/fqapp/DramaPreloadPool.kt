package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.exoplayer.DefaultRendererCapabilitiesList
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.source.preload.PreloadMediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultAllocator
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import com.example.shortplay.PlaybackHttpSession

/** One engine, at most two speculative sources. No player, surface or decoder until take(). */
@androidx.annotation.OptIn(UnstableApi::class)
internal class DramaPreloadPool(context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private val bandwidth = DefaultBandwidthMeter.getSingletonInstance(context)
    private val selector = DefaultTrackSelector(context).apply { init({}, bandwidth) }
    private val renderers = DefaultRendererCapabilitiesList.Factory(context).createRendererCapabilitiesList()
    private val factory = DefaultMediaSourceFactory(context)
    private val progressive = ProgressiveMediaSource.Factory(DefaultDataSource.Factory(context))
        .setContinueLoadingCheckIntervalBytes(128 * 1024)
    private val thread = HandlerThread("DramaPreload", Process.THREAD_PRIORITY_AUDIO).apply { start() }
    private val pending = mutableListOf<Entry>()
    private val playing = mutableMapOf<Int, Entry>()

    class Target(
        val owner: Int, val offset: Int, val series: String, val itemId: String,
        val url: String, val key: String, val startMs: Long
    )

    // All ownership changes run on main. Media3 invokes only the control callbacks on
    // the shared playback looper. Keep the allocator with the period across handoff.
    inner class Entry(
        val target: Target,
        media: MediaSource,
        val http: PlaybackHttpSession?,
        done: () -> Unit,
    ) :
        PreloadMediaSource.PreloadControl {
        val allocator = DefaultAllocator(true, C.DEFAULT_BUFFER_SEGMENT_SIZE)
        val looper: Looper = thread.looper
        val source = PreloadMediaSource.Factory(
            factory, this, selector, bandwidth, renderers.rendererCapabilities, allocator, looper
        ).createMediaSource(media)
        private var completion: (() -> Unit)? = done
        val ready get() = completion == null
        @Volatile var offset = target.offset
            private set
        private val timeout = Runnable { drop(this) }
        private val expiry = Runnable { drop(this) }

        fun start() {
            main.postDelayed(timeout, 8_000)
            renew()
            source.preload(target.startMs * 1000)
        }

        fun renew() {
            main.removeCallbacks(expiry)
            main.postDelayed(expiry, 120_000)
        }

        // A track-only item can become next after a swipe. Reuse its MediaPeriod.
        fun promote(done: () -> Unit) {
            detach()
            completion = done
            offset = 1
            start()
        }

        fun complete() {
            main.removeCallbacks(timeout)
            val callback = completion
            completion = null
            callback?.invoke()
        }

        fun detach() {
            main.removeCallbacks(expiry)
            complete()
        }

        private fun reached(): Boolean {
            val stage = offset
            main.post { if (stage == offset) complete() }
            return false
        }

        override fun onSourcePrepared(mediaSource: PreloadMediaSource) = true
        override fun onTracksSelected(mediaSource: PreloadMediaSource) =
            offset == 1 || reached()

        override fun onContinueLoadingRequested(
            mediaSource: PreloadMediaSource, bufferedPositionUs: Long
        ) = (offset == 1 && bufferedPositionUs < (target.startMs + 3000) * 1000) || reached()

        override fun onLoadedToTheEndOfSource(mediaSource: PreloadMediaSource) {
            reached()
        }

        override fun onUsedByPlayer(mediaSource: PreloadMediaSource) = Unit
    }

    fun preload(target: Target, crypto: (PlaybackHttpSession) -> MediaSource, done: () -> Unit) {
        val old = pending.firstOrNull {
            it.target.owner == target.owner && it.target.url == target.url &&
                it.target.key == target.key && it.target.startMs == target.startMs
        }
        pending.filter {
            it !== old && (it.target.owner != target.owner || it.offset == target.offset)
        }.forEach(::drop)
        if (old != null) {
            if (old.offset > target.offset) {
                old.promote(done)
            } else {
                old.renew()
                done()
            }
            return
        }
        val http = if (target.key.isEmpty()) null else PlaybackHttpSession()
        val media = if (http == null) {
            val item = MediaItem.fromUri(target.url)
            if (Util.inferContentType(android.net.Uri.parse(target.url)) == C.CONTENT_TYPE_OTHER) {
                progressive.createMediaSource(item)
            } else {
                factory.createMediaSource(item)
            }
        } else {
            crypto(http)
        }
        val entry = Entry(target, media, http, done)
        pending.add(entry)
        entry.start()
    }

    fun retain(owner: Int, keep: List<String>, readyOnly: Boolean) {
        pending.filter { entry ->
            if (entry.target.owner != owner) return@filter false
            if (readyOnly) return@filter !entry.ready
            entry.target.itemId !in keep && entry.target.series !in keep
        }.forEach(::drop)
    }

    fun take(playerId: Int, owner: Int, url: String, key: String, startMs: Long): Entry? {
        val entry = pending.firstOrNull {
            it.target.owner == owner && it.target.url == url && it.target.key == key &&
                it.target.startMs == startMs
        } ?: return null
        pending.remove(entry)
        playing[playerId] = entry
        entry.detach()
        return entry
    }

    fun httpStatus(playerId: Int): Int? = playing[playerId]?.http?.status

    fun releasePlayer(playerId: Int) {
        val entry = playing.remove(playerId) ?: return
        entry.http?.cancel()
        entry.source.releasePreloadMediaSource()
    }

    private fun drop(entry: Entry) {
        if (!pending.remove(entry)) return
        entry.http?.cancel()
        entry.detach()
        entry.source.releasePreloadMediaSource()
    }

    fun release() {
        pending.toList().forEach(::drop)
        playing.keys.toList().forEach(::releasePlayer)
        Handler(thread.looper).post {
            selector.release()
            renderers.release()
            thread.quitSafely()
        }
    }
}
