package com.fqapp.fqapp

import android.support.v4.media.session.PlaybackStateCompat
import kotlin.math.ceil
import kotlin.math.floor

// Require a separator after the unit so titles like "第一回家" stay intact.
private val chapterNumber = Regex(
    """^第[\s　]*([0-9０-９零〇一二两三四五六七八九十百千万]+)[\s　]*([章回集节话])(?=$|[\s　·：:、,，。—_.-])"""
)

// Preserve the full title when it is the only information. With progress, keep the
// chapter identifier ahead of the percentage even for very long chapter titles.
internal fun compactEpisode(title: String): String {
    val clean = title.trim()
    val (number, unit) = chapterNumber.find(clean)?.destructured ?: return clean
    return "第$number$unit"
}

internal fun listenSubtitle(title: String, episode: String, percent: String, time: String?): String {
    val name = compactEpisode(episode).takeUnless { it.isBlank() || it == title || episode.trim() == title }
    // Long unnumbered titles can otherwise push all progress out of the island.
    val fields = if (name != null && name.length > 8) {
        listOfNotNull(percent, time, name)
    } else {
        listOfNotNull(name, percent, time)
    }
    return fields.joinToString(" · ")
}

/** A playback snapshot anchored to the same monotonic clock as PlaybackState. */
internal class ListenProgress @JvmOverloads constructor(
    positionMs: Long,
    durationMs: Long,
    speed: Float,
    val playing: Boolean,
    val updatedAtMs: Long,
    val playWhenReady: Boolean = playing
) {
    // A stalled decoder still offers Pause, but its position must not advance.
    val playbackState = when {
        !playWhenReady -> PlaybackStateCompat.STATE_PAUSED
        playing -> PlaybackStateCompat.STATE_PLAYING
        else -> PlaybackStateCompat.STATE_BUFFERING
    }
    val advancing = playbackState == PlaybackStateCompat.STATE_PLAYING
    val durationMs = durationMs.coerceAtLeast(0)
    val positionMs = positionMs.coerceIn(0, this.durationMs.takeIf { it > 0 } ?: Long.MAX_VALUE)
    val speed = speed.takeIf { it.isFinite() && it > 0 } ?: 1f

    fun positionAt(nowMs: Long): Long {
        if (!advancing || durationMs == 0L) return positionMs
        val elapsed = (nowMs - updatedAtMs).coerceAtLeast(0)
        val advance = (elapsed * speed.toDouble()).toLong()
        return positionMs + advance.coerceAtMost(durationMs - positionMs)
    }

    fun percentAt(nowMs: Long): Int? {
        if (durationMs == 0L) return null
        return (positionAt(nowMs) * 100.0 / durationMs).toInt()
    }

    // Wake for the next visible change. Short clips need a rate limit and
    // long chapters can cross a minute boundary before their next percent.
    fun nextUpdateDelayMs(nowMs: Long): Long? {
        val position = positionAt(nowMs)
        if (!advancing || position >= durationMs) return null
        // positionAt truncates fractional milliseconds. Target the first
        // integer position with a new label, anchored to the original clock.
        val nextPercent = ceil((percentAt(nowMs)!! + 1) * durationMs.toDouble() / 100)
        // The under-one-minute label starts strictly below 60s, the last label at 10s.
        val remaining = when (val seconds = remainingBucketSecondsAt(nowMs)) {
            60L -> ceil(60_000.0 * speed) - 1
            59L -> floor(10_000.0 * speed)
            10L -> 0.0
            else -> floor((seconds - 60) * 1_000.0 * speed)
        }
        val due = ceil((minOf(nextPercent, durationMs - remaining) - positionMs) / speed).toLong()
        val elapsed = (nowMs - updatedAtMs).coerceAtLeast(0)
        return (due - elapsed).coerceIn(1_000L, 60_000L)
    }

    fun remainingMinutesAt(nowMs: Long): Long =
        ceil((durationMs - positionAt(nowMs)) / (60_000.0 * speed)).toLong()

    // Same thresholds as SystemTtsPlayback._remainingBucketSeconds.
    fun remainingBucketSecondsAt(nowMs: Long): Long {
        val remaining = durationMs - positionAt(nowMs)
        return when {
            remaining <= 0L -> 0L
            remaining <= 10_000.0 * speed -> 10L
            remaining < 60_000.0 * speed -> 59L
            else -> remainingMinutesAt(nowMs) * 60
        }
    }
}
