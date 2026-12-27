package com.fqapp.fqapp

import android.graphics.Canvas
import android.view.View
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.inOrder
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`

class ReaderEpubSnapshotsTest {
    @Test fun retriesAStaleFirstDrawAndOnlyAcceptsValidSecondDraws() {
        val samples = ReaderEpubSamples(96)
        for (i in 16..34) samples.pixels[i] = -1
        assertTrue(samples.accept(target = false, retryIdentical = false))
        assertFalse(samples.accept(target = true, retryIdentical = true))
        assertTrue(samples.accept(target = true, retryIdentical = false))
        samples.pixels[32] = 0
        assertTrue(samples.accept(target = true, retryIdentical = true))
        samples.pixels.fill(0)
        assertFalse(samples.accept(target = true, retryIdentical = false))
    }

    @Test fun drawnFramesAdvanceWithoutSkippingOrReversingUnderLoad() {
        for (queued in listOf(false, true)) {
            val clock = ReaderEpubTurnClock()
            clock.expedited = queued
            val frames = listOf(500L, 516L, 535L, 901L, 985L, 1300L, 1540L, 1900L)
                .map { clock.advance(it, 300) }
            assertTrue(frames.first() == 0f && frames.last() == 1f)
            assertTrue(frames.count { it > 0f && it < 1f } >= 3)
            assertTrue(frames.zipWithNext().all { (a, b) -> b >= a && b - a <= .331f })
        }
    }

    @Test fun queuedTurnSpeedsUpWithoutEndingOrRewindingTheCurrentTurn() {
        val clock = ReaderEpubTurnClock()
        clock.advance(0, 300)
        val before = clock.advance(60, 300)
        clock.expedited = true
        val next = clock.advance(78, 300)
        assertTrue(next > before + .15f && next < 1f)
        assertTrue(ReaderEpubTurnClock().advance(0, 0) == 1f)
    }

    @Test fun bothSnapshotsUseTheCurrentScrollInViewPixels() {
        val view = mock(View::class.java)
        val canvas = mock(Canvas::class.java)
        `when`(view.scrollX).thenReturn(1080, 1080, 2160, 2160)
        `when`(view.scrollY).thenReturn(34)
        assertTrue(drawReaderEpubViewport(view, canvas))
        assertTrue(drawReaderEpubViewport(view, canvas))
        val order = inOrder(canvas, view)
        order.verify(canvas).translate(-1080f, -34f)
        order.verify(view).draw(canvas)
        order.verify(canvas).translate(-2160f, -34f)
        order.verify(view).draw(canvas)
    }

    @Test fun aScrollDuringDrawInvalidatesTheFrame() {
        val view = mock(View::class.java)
        `when`(view.scrollX).thenReturn(1080, 2160)
        assertFalse(drawReaderEpubViewport(view, mock(Canvas::class.java)))
    }

    @Test fun rejectsEmptyPagesInBothThemesAndTransparentOverlays() {
        for (paper in listOf(0, 0xff161616.toInt(), 0xffffffff.toInt())) {
            assertFalse(readerEpubHasInk(IntArray(96 * 96) { paper }, 96))
        }
    }

    @Test fun rejectsASliverEvenWhenItSpansThePageHeight() {
        for (left in listOf(0, 42, 88)) {
            val pixels = IntArray(96 * 96) { if (it % 96 in left until left + 8) -1 else 0xff161616.toInt() }
            assertFalse(readerEpubHasInk(pixels, 96))
        }
    }

    @Test fun aStripWithAnOppositeSpeckOrScatteredNoiseIsNotAPage() {
        for (paper in listOf(0, 0xff161616.toInt(), -1)) {
            val ink = if (paper == -1) 0xff333333.toInt() else -1
            val strip = IntArray(96 * 96) { if (it % 96 < 8) ink else paper }
            strip[95] = ink
            assertFalse(readerEpubHasInk(strip, 96))
            val noise = IntArray(96 * 96) { paper }
            for (i in 0 until 6) noise[i * 16 * 97] = ink
            assertFalse(readerEpubHasInk(noise, 96))
        }
    }

    @Test fun acceptsShortChapterEndsOnNightLightAndTransparentPaper() {
        for (paper in listOf(0, 0xff161616.toInt(), -1)) {
            val pixels = IntArray(96 * 96) { paper }
            for (x in 8..32 step 2) pixels[96 * 8 + x] = if (paper == -1) 0xff333333.toInt() else -1
            assertTrue(readerEpubHasInk(pixels, 96))
        }
    }
}
