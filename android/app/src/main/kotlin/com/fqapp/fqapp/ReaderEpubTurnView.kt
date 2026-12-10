package com.fqapp.fqapp

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.view.View
import android.view.animation.AccelerateDecelerateInterpolator
import kotlin.math.PI
import kotlin.math.hypot
import kotlin.math.sin

/** Snapshot equivalent of reader_page_curl.dart; the live WebView owns source positions. */
internal class ReaderEpubTurnView(
    context: Context,
    private var before: Bitmap?,
    private val direction: Int,
    private val style: String,
    private val background: Int,
) : View(context) {
    private var after: Bitmap? = null
    private var progress = 0f
    private var animator: ValueAnimator? = null
    private var completion: (() -> Unit)? = null
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

    init { isClickable = true; importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    fun showTarget(bitmap: Bitmap, duration: Long, complete: () -> Unit) {
        after = bitmap
        completion = complete
        animator = ValueAnimator.ofFloat(0f, 1f).apply {
            this.duration = duration.coerceIn(0L, 2000L)
            interpolator = AccelerateDecelerateInterpolator()
            addUpdateListener { progress = it.animatedValue as Float; invalidate() }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    val callback = completion
                    completion = null
                    callback?.invoke()
                }
            })
            start()
        }
    }

    fun close() {
        completion = null
        animator?.cancel()
        animator = null
        before?.recycle(); before = null
        after?.recycle(); after = null
    }

    private fun drawPage(canvas: Canvas, bitmap: Bitmap?, x: Float = 0f, y: Float = 0f) {
        if (bitmap == null || bitmap.isRecycled) return
        canvas.drawBitmap(bitmap, null, RectF(x, y, x + width, y + height), brush)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        canvas.drawColor(background)
        val target = after
        if (target == null || progress <= .001f) { drawPage(canvas, before); return }
        if (progress >= .999f) { drawPage(canvas, target); return }
        val w = width.toFloat(); val h = height.toFloat(); val sign = if (direction >= 0) 1 else -1
        when (style) {
            "curl" -> drawCurl(canvas, w, h)
            "cover" -> {
                if (sign > 0) { drawPage(canvas, target); drawPage(canvas, before, -w * progress) }
                else { drawPage(canvas, before); drawPage(canvas, target, -w * (1 - progress)) }
            }
            "scroll" -> {
                drawPage(canvas, before, 0f, -sign * h * progress)
                drawPage(canvas, target, 0f, sign * h * (1 - progress))
            }
            else -> {
                drawPage(canvas, before, -sign * w * progress)
                drawPage(canvas, target, sign * w * (1 - progress))
            }
        }
    }

    private fun polygon(vararg coordinates: Float): Path = Path().apply {
        moveTo(coordinates[0], coordinates[1])
        var i = 2
        while (i < coordinates.size) { lineTo(coordinates[i], coordinates[i + 1]); i += 2 }
        close()
    }

    private fun drawCurl(canvas: Canvas, w: Float, h: Float) {
        val tilt = h * .18f * sin(PI * progress).toFloat()
        val topX = if (direction >= 0) w * (1 - progress) + tilt else w * progress
        val bottomX = if (direction >= 0) w * (1 - progress) else w * progress - tilt
        val visible = if (direction >= 0) polygon(0f, 0f, topX, 0f, bottomX, h, 0f, h)
            else polygon(topX, 0f, w, 0f, w, h, bottomX, h)
        val flap = if (direction >= 0) polygon(topX, 0f, w, 0f, w, h, bottomX, h)
            else polygon(0f, 0f, topX, 0f, bottomX, h, 0f, h)
        drawPage(canvas, after)
        canvas.save(); canvas.clipPath(visible); drawPage(canvas, before); canvas.restore()
        val dx = topX - bottomX; val dy = -h
        val length = hypot(dx, dy).coerceAtLeast(.001f)
        val nx = -dy / length; val ny = dx / length; val dot = nx * bottomX + ny * h
        val reflection = Matrix().apply { setValues(floatArrayOf(
            1 - 2 * nx * nx, -2 * nx * ny, 2 * dot * nx,
            -2 * nx * ny, 1 - 2 * ny * ny, 2 * dot * ny,
            0f, 0f, 1f,
        )) }
        canvas.save(); canvas.concat(reflection); canvas.clipPath(flap)
        drawPage(canvas, before); canvas.drawColor(0x1f000000); canvas.restore()
        var normalX = -h / length; var normalY = (bottomX - topX) / length
        val sideX = if (direction >= 0) w else 0f
        if ((sideX - (topX + bottomX) / 2) * normalX < 0) { normalX = -normalX; normalY = -normalY }
        shadow(canvas, topX, bottomX, h, normalX * 30 * resources.displayMetrics.density, normalY * 30 * resources.displayMetrics.density, .32f)
        shadow(canvas, topX, bottomX, h, -normalX * 30 * resources.displayMetrics.density, -normalY * 30 * resources.displayMetrics.density, .28f)
    }

    private fun shadow(canvas: Canvas, top: Float, bottom: Float, h: Float, dx: Float, dy: Float, alpha: Float) {
        val middleX = (top + bottom) / 2
        brush.shader = LinearGradient(middleX, h / 2, middleX + dx, h / 2 + dy,
            Color.argb((255 * alpha).toInt(), 0, 0, 0), Color.TRANSPARENT, Shader.TileMode.CLAMP)
        canvas.drawPath(polygon(top, 0f, bottom, h, bottom + dx, h + dy, top + dx, dy), brush)
        brush.shader = null
    }
}
