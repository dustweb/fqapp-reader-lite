package com.fqapp.fqapp

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.NetworkCapabilities
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.ProtocolException
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.math.roundToInt

// Match the Flutter Wi-Fi-only preference, including mixed/VPN networks.
internal fun isWifiOnlyCoverNetwork(hasTransport: (Int) -> Boolean) =
    hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
        !hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
        !hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
        !hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) &&
        !hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH)

internal val useFallbackArtwork: Boolean
    get() = Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true)

// Android may use ALBUM_ART both for the background and for a small
// foreground thumbnail. Supply a single sharp, aspect-preserving bitmap.
private const val MAX_EDGE = 512
private const val MAX_COVER_BYTES = 4 * 1024 * 1024

internal fun coverSampleSize(width: Int, height: Int): Int {
    val edge = maxOf(width, height)
    var sample = 1
    while (edge / sample >= MAX_EDGE * 2) sample *= 2
    return sample
}

internal fun coverSize(width: Int, height: Int): Pair<Int, Int> {
    val scale = minOf(1f, MAX_EDGE.toFloat() / maxOf(width, height))
    return (width * scale).roundToInt().coerceAtLeast(1) to
        (height * scale).roundToInt().coerceAtLeast(1)
}

/** Read once for bounds and decoding, including responses without Content-Length. */
internal fun readCoverBytes(input: InputStream, current: () -> Boolean = { true }): ByteArray? {
    val output = ByteArrayOutputStream()
    val chunk = ByteArray(DEFAULT_BUFFER_SIZE)
    while (current()) {
        val read = input.read(chunk)
        if (read < 0) break
        if (output.size() + read > MAX_COVER_BYTES) return null
        output.write(chunk, 0, read)
    }
    return if (output.size() == 0 || !current()) null else output.toByteArray()
}

internal sealed class CoverFetch<out T> {
    class Loaded<T>(val value: T) : CoverFetch<T>()
    object Retry : CoverFetch<Nothing>()
    object Blocked : CoverFetch<Nothing>()
    object Rejected : CoverFetch<Nothing>()
}

/** Retry transport failures, never permanent HTTP errors or an undecodable image. */
internal fun <T : Any> fetchListenCover(
    current: () -> Boolean,
    open: () -> HttpURLConnection?,
    decode: (ByteArray) -> T?
): CoverFetch<T> {
    try {
        if (!current()) return CoverFetch.Blocked
        val connection = open() ?: return CoverFetch.Blocked
        try {
            if (!current()) return CoverFetch.Blocked
            val status = connection.responseCode
            if (status == 408 || status == 429 || status in 500..599) return CoverFetch.Retry
            if (status !in 200..299 || connection.contentLengthLong > MAX_COVER_BYTES) {
                return CoverFetch.Rejected
            }
            if (!current()) return CoverFetch.Blocked
            val data = connection.inputStream.use { readCoverBytes(it, current) }
                ?: return CoverFetch.Rejected
            return CoverFetch.Loaded(decode(data) ?: return CoverFetch.Rejected)
        } finally {
            connection.disconnect()
        }
    } catch (error: IOException) {
        return when (error) {
            is MalformedURLException, is ProtocolException,
            is SSLHandshakeException, is SSLPeerUnverifiedException -> CoverFetch.Rejected
            else -> CoverFetch.Retry
        }
    } catch (_: RuntimeException) {
        // Access denied, a disconnected network or a rejected platform bitmap
        // must not bring down playback. Never print an exception containing a URL.
        return CoverFetch.Rejected
    }
}

internal fun decodeListenCover(data: ByteArray): Bitmap? {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data, 0, data.size, options)
    if (options.outWidth <= 0 || options.outHeight <= 0) return null
    options.inSampleSize = coverSampleSize(options.outWidth, options.outHeight)
    options.inJustDecodeBounds = false
    val image = BitmapFactory.decodeByteArray(data, 0, data.size, options) ?: return null
    val (width, height) = coverSize(image.width, image.height)
    if (width == image.width && height == image.height) return image
    return Bitmap.createScaledBitmap(image, width, height, true)
}

/** 取 AppTheme.accent 的朱红色做柔光，左上留深色给书名。 */
internal fun defaultArtworkPixels(size: Int) = IntArray(size * size) { index ->
    val x = (index % size + 0.5f) / size
    val y = (index / size + 0.5f) / size
    val dx = x - 0.83f
    val dy = y - 0.91f
    val glow = (1f - dx * dx - dy * dy).coerceAtLeast(0f)
    val amount = glow * glow
    val r = (36 + (239 - 36) * amount).roundToInt()
    val g = (41 + (80 - 41) * amount).roundToInt()
    val b = (65 + 35 * y - (65 + 35 * y - 56) * amount).roundToInt()
    0xff000000.toInt() or (r shl 16) or (g shl 8) or b
}
