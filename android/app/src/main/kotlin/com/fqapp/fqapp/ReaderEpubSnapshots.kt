package com.fqapp.fqapp

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.view.View
import kotlin.math.abs
import kotlin.math.sqrt

/** Mirror the translation a parent supplies when drawing a scrolled child. */
internal fun drawReaderEpubViewport(view: View, canvas: Canvas): Boolean {
    val x = view.scrollX
    val y = view.scrollY
    canvas.translate(-x.toFloat(), -y.toFloat())
    view.draw(canvas)
    return x == view.scrollX && y == view.scrollY
}

// Use a majority colour candidate from the thumbnail for the paper. Night mode,
// transparent paper and image-only pages must all work. A narrow sliver at the
// edge is a clipped page, not a usable frame. Sparse pages can turn instantly.
internal fun readerEpubHasInk(pixels: IntArray, stride: Int): Boolean {
    // A clipped column may cover either pair of corners.
    var paper = 0
    var votes = 0
    for (pixel in pixels) {
        if (votes == 0) paper = pixel
        votes += if (paper == pixel) 1 else -1
    }
    // Count supported columns rather than the bounding box: one speck at
    // the opposite edge must not turn a clipped strip into a valid page.
    if (stride <= 0) return false
    var columns = 0
    val required = maxOf(6, stride / 8)
    for (x in 0 until stride) {
        for (i in x until pixels.size step stride) {
            val pixel = pixels[i]
            if (pixel == paper) continue
            if (abs((pixel ushr 24) - (paper ushr 24)) < 12 &&
                abs((pixel shr 16 and 255) - (paper shr 16 and 255)) < 12 &&
                abs((pixel shr 8 and 255) - (paper shr 8 and 255)) < 12 &&
                abs((pixel and 255) - (paper and 255)) < 12) continue
            if (++columns >= required) return true
            break
        }
    }
    return false
}

// A stale first draw can contain perfectly valid text from the departing
// page. Wait for one more draw, but allow genuinely identical pages.
internal class ReaderEpubSamples(private val stride: Int) {
    val pixels = IntArray(stride * stride)
    private val outgoing = IntArray(pixels.size)

    fun accept(target: Boolean, retryIdentical: Boolean): Boolean {
        if (!readerEpubHasInk(pixels, stride)) return false
        if (!target) pixels.copyInto(outgoing)
        return !target || !retryIdentical || !pixels.contentEquals(outgoing)
    }
}

/** Only one turn can be active. The two slots must stay distinct until its overlay is detached. */
internal class ReaderEpubSnapshots {
    private var before: Bitmap? = null
    private var after: Bitmap? = null
    private val sampleBounds = Rect(0, 0, 96, 96)
    private val samples = ReaderEpubSamples(sampleBounds.width())
    private val filter = Paint(Paint.FILTER_BITMAP_FLAG)
    private var sample: Bitmap? = null

    fun clear() {
        // A hardware display list can still reference these after removeView().
        // Let the framework drop its references instead of recycling under it.
        before = null
        after = null
        sample = null
    }

    fun capture(view: View, target: Boolean, retryIdentical: Boolean = false): Bitmap? {
        val width = view.width
        val height = view.height
        if (width <= 0 || height <= 0 || !view.isAttachedToWindow) return null
        // Limit both ARGB slots together to 32 MiB, scaling only oversized views.
        val scale = minOf(1.0, sqrt(4.0 * 1024 * 1024 / width / height))
        val w = (width * scale).toInt()
        val h = (height * scale).toInt()
        val first = before
        if (first != null && (first.width != w || first.height != h)) clear()
        if (target && before == null) return null
        return try {
            val bitmap = (if (target) after else before)
                ?: Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also {
                    if (target) after = it else before = it
                }
            bitmap.eraseColor(Color.TRANSPARENT)
            val canvas = Canvas(bitmap)
            canvas.scale(w.toFloat() / width, h.toFloat() / height)
            if (!drawReaderEpubViewport(view, canvas)) return null
            sampleContent(bitmap)
            if (samples.accept(target, retryIdentical)) bitmap else null
        } catch (_: OutOfMemoryError) {
            clear()
            null
        } catch (_: RuntimeException) {
            null
        }
    }

    private fun sampleContent(bitmap: Bitmap) {
        val preview = sample ?: Bitmap.createBitmap(
            sampleBounds.width(), sampleBounds.height(), Bitmap.Config.ARGB_8888,
        ).also { sample = it }
        preview.eraseColor(Color.TRANSPARENT)
        Canvas(preview).drawBitmap(bitmap, null, sampleBounds, filter)
        preview.getPixels(samples.pixels, 0, preview.width, 0, 0, preview.width, preview.height)
    }
}
