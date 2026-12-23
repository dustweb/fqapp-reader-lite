package com.fqapp.fqapp

import android.graphics.Bitmap
import android.os.Build
import kotlin.math.roundToInt

internal val useListenArtwork: Boolean
    get() = Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true)

/** 在封面加载线程做一次，限制额外的媒体图尺寸，避免随进度刷新重复处理。 */
internal fun listenArtwork(cover: Bitmap): Bitmap {
    if (!useListenArtwork) return cover
    val scale = minOf(1f, 512f / maxOf(cover.width, cover.height))
    val width = (cover.width * scale).roundToInt().coerceAtLeast(1)
    val height = (cover.height * scale).roundToInt().coerceAtLeast(1)
    val pixels = IntArray(width * height)
    Bitmap.createScaledBitmap(cover, width, height, true)
        .getPixels(pixels, 0, width, 0, 0, width, height)
    if (!adjustArtwork(pixels, width, height)) return cover
    return Bitmap.createBitmap(pixels, width, height, Bitmap.Config.ARGB_8888)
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

private fun luma(pixel: Int) =
    (((pixel ushr 16) and 255) + 2 * ((pixel ushr 8) and 255) + (pixel and 255)) / 4

/** 按亮度和高对比边缘密度处理媒体图。普通封面直接复用原图。 */
internal fun adjustArtwork(pixels: IntArray, width: Int, height: Int): Boolean {
    var red = 0
    var green = 0
    var blue = 0
    var count = 0
    var edges = 0
    for ((index, pixel) in pixels.withIndex()) {
        if (pixel ushr 24 < 128) continue
        if ((index % width > 0 && kotlin.math.abs(luma(pixel) - luma(pixels[index - 1])) > 42) ||
            (index >= width && kotlin.math.abs(luma(pixel) - luma(pixels[index - width])) > 42)
        ) edges++
        red += (pixel ushr 16) and 255
        green += (pixel ushr 8) and 255
        blue += pixel and 255
        count++
    }
    if (count == 0) return false
    // Do not blend transparent borders into the artwork.
    val busy = count == pixels.size && count >= 256 && edges * 40 > count
    if (busy) {
        val buffer = IntArray(pixels.size)
        val radius = (minOf(width, height) / 20).coerceIn(2, 24)
        repeat(2) {
            blurRows(pixels, buffer, width, height, radius)
            blurRows(buffer, pixels, height, width, radius)
        }
    }
    val mean = (0.213f * red + 0.715f * green + 0.072f * blue) / count
    val strength = ((100f - mean) / 60f).coerceIn(0f, 1f)
    val shade = ((mean - 145f) / 70f).coerceIn(0f, 1f)
    if (strength == 0f && shade == 0f) return busy

    // 强调原有色相，给近黑封面留一点中性色。按剩余亮度混合，避免高光截断。
    val peak = maxOf(red, green, blue, count * 12).toFloat()
    fun tint(sum: Int): Float {
        val ratio = sum / peak
        return 0.06f + 0.94f * ratio * ratio * ratio
    }
    val r = tint(red)
    val g = tint(green)
    val b = tint(blue)
    // 压暗浅色图时多保留主色，避免浅蓝、浅黄等封面都变成灰色。
    fun gain(tint: Float) = 1f - shade * (1f - tint) * 0.76f
    val redGain = gain(r)
    val greenGain = gain(g)
    val blueGain = gain(b)

    for (y in 0 until height) {
        val dy = (y + 0.5f) / height - 0.78f
        val level = 1f - shade * (0.56f - 0.40f * (y + 0.5f) / height)
        for (x in 0 until width) {
            val dx = (x + 0.5f) / width - 0.70f
            val glow = (1f - dx * dx * 1.5f - dy * dy * 2f).coerceAtLeast(0f)
            val index = y * width + x
            val pixel = pixels[index]
            val redIn = (pixel ushr 16) and 255
            val greenIn = (pixel ushr 8) and 255
            val blueIn = pixel and 255
            // 近黑色的剪影少提亮，保留它与周围景物的明暗差异。
            val detail = (redIn + 2 * greenIn + blueIn) / 4f
            val light = strength * (0.12f + 0.76f * glow * glow) *
                (0.20f + 0.80f * minOf(1f, detail / 44f))
            fun channel(value: Int, tint: Float, gain: Float) =
                ((value + (255 - value) * light * tint) * gain * level).roundToInt()
            pixels[index] = (pixel and 0xff000000.toInt()) or
                (channel(redIn, r, redGain) shl 16) or
                (channel(greenIn, g, greenGain) shl 8) or
                channel(blueIn, b, blueGain)
        }
    }
    return true
}

/** Each pass transposes the result so the same sliding average covers both axes. */
private fun blurRows(src: IntArray, dst: IntArray, width: Int, height: Int, radius: Int) {
    for (y in 0 until height) {
        var red = 0
        var green = 0
        var blue = 0
        val row = y * width
        for (x in -radius until width) {
            val add = if (x + radius < width) src[row + x + radius] else 0
            val remove = if (x > radius) src[row + x - radius - 1] else 0
            red += ((add ushr 16) and 255) - ((remove ushr 16) and 255)
            green += ((add ushr 8) and 255) - ((remove ushr 8) and 255)
            blue += (add and 255) - (remove and 255)
            if (x < 0) continue
            val n = minOf(width - 1, x + radius) - maxOf(0, x - radius) + 1
            dst[x * height + y] = (src[row + x] and 0xff000000.toInt()) or
                ((red / n) shl 16) or ((green / n) shl 8) or (blue / n)
        }
    }
}
