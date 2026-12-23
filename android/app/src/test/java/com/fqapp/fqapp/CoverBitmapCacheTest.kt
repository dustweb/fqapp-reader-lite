package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 媒体通知大图的缓存规则（issue #123）。
 *
 * 对应官方 `dn2/i.java`（`PlayNotificationImpl`）的两个静态字段：URL 没变就复用
 * 已解码的 Bitmap，切书则清空重下，迟到的旧结果按 URL 丢弃。
 */
class CoverBitmapCacheTest {
    @Test fun midToneAndTransparentArtStayUnchanged() {
        for (color in intArrayOf(0xff808080.toInt(), 0x00112233)) {
            val pixels = IntArray(6) { color }
            assertFalse(adjustArtwork(pixels, 2, 3))
            assertTrue(pixels.all { it == color })
        }
    }

    @Test fun brightArtworkIsShadedMoreBehindTheTitle() {
        val paper = 0xfff5eed0.toInt()
        val pixels = IntArray(48) { paper }
        assertTrue(adjustArtwork(pixels, 6, 8))
        assertTrue((pixels.first() and 255) < (pixels.last() and 255))
        assertTrue((pixels.last() and 255) < (paper and 255))
        assertTrue(pixels.all { it ushr 24 == 255 })
    }

    @Test fun sharpStripesAreSoftenedWithoutBrightBorders() {
        val width = 30
        val pixels = IntArray(width * 20) { if (it % 2 == 0) 0xff202020.toInt() else 0xffe0e0e0.toInt() }
        assertTrue(adjustArtwork(pixels, width, 20))
        assertTrue(pixels.all { (it and 255) in 96..160 && it ushr 24 == 255 })
        for (x in 0 until width) assertEquals(pixels[x], pixels[19 * width + x])
    }

    @Test fun fallbackIsOpaqueAndKeepsTheTitleRegionDark() {
        val pixels = defaultArtworkPixels(160)
        assertEquals(160 * 160, pixels.size)
        assertTrue(pixels.all { it ushr 24 == 255 })
        assertTrue(((pixels[0] ushr 16) and 255) < 60)
        assertTrue(((pixels[145 * 160 + 132] ushr 16) and 255) > 230)
    }

    @Test fun darkArtworkUsesItsOwnHueAndKeepsHighlightsAndAlpha() {
        val night = 0xff192230.toInt()
        val pixels = IntArray(25) { night }
        pixels[1] = 0xffffffff.toInt()
        pixels[2] = 0x40192230
        assertTrue(adjustArtwork(pixels, 5, 5))
        val glow = pixels[18]
        assertTrue((glow and 255) > (pixels[0] and 255))
        assertTrue((pixels[0] and 255) > (night and 255))
        assertTrue((glow and 255) > ((glow ushr 16) and 255))
        assertEquals(0xffffffff.toInt(), pixels[1])
        assertEquals(0x40, pixels[2] ushr 24)

        val warm = intArrayOf(0xff402512.toInt())
        assertTrue(adjustArtwork(warm, 1, 1))
        assertTrue(((warm[0] ushr 16) and 255) > (warm[0] and 255))
    }

    @Test fun silhouettesKeepTheirContrastAgainstTheSky() {
        val sky = 0xff202a38.toInt()
        val tree = 0xff10161d.toInt()
        val pixels = IntArray(100) { sky }
        pixels[76] = tree
        assertTrue(adjustArtwork(pixels, 10, 10))
        val before = (sky and 255) - (tree and 255)
        val after = (pixels[77] and 255) - (pixels[76] and 255)
        assertTrue(after >= before)
    }

    @Test fun sameUrlReusesTheDecodedBitmap() {
        val cache = CoverBitmapCache<String>()
        assertTrue("首次选封面应当被判为需要加载", cache.select("a.jpg"))
        assertTrue(cache.accept("a.jpg", "bitmap-a"))
        assertEquals("bitmap-a", cache.value)

        // 同一个 URL 再选一次：不重下、不清空。
        assertFalse(cache.select("a.jpg"))
        assertEquals("bitmap-a", cache.value)
    }

    @Test fun switchingBooksDropsTheOldBitmap() {
        val cache = CoverBitmapCache<String>()
        cache.select("a.jpg")
        cache.accept("a.jpg", "bitmap-a")

        assertTrue("换书应当被判为需要重新加载", cache.select("b.jpg"))
        assertNull("换书后旧封面必须立刻失效", cache.value)
    }

    @Test fun aLateResultForThePreviousBookIsDiscarded() {
        val cache = CoverBitmapCache<String>()
        cache.select("a.jpg")
        // 用户在下载途中切到了另一本。
        cache.select("b.jpg")

        assertFalse("旧书的结果必须被丢弃", cache.accept("a.jpg", "bitmap-a"))
        assertNull(cache.value)

        assertTrue(cache.accept("b.jpg", "bitmap-b"))
        assertEquals("bitmap-b", cache.value)
    }

    @Test fun aFailedDownloadLeavesNoCover() {
        val cache = CoverBitmapCache<String>()
        cache.select("a.jpg")
        assertTrue("失败也要收下这份结果，否则会一直重试", cache.accept("a.jpg", null))
        assertNull(cache.value)
    }

    @Test fun emptyUrlClearsTheCover() {
        val cache = CoverBitmapCache<String>()
        cache.select("a.jpg")
        cache.accept("a.jpg", "bitmap-a")

        // 切到没有封面的一集：清空，通知回退成应用图标。
        assertTrue(cache.select(""))
        assertNull(cache.value)
        // 空 URL 之后再选空 URL 不做任何事。
        assertFalse(cache.select(""))
    }
}
