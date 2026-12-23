package com.fqapp.fqapp

import android.content.pm.ActivityInfo.SCREEN_ORIENTATION_PORTRAIT as UP
import android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT as DOWN
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DramaPortraitSensorTest {
    private class Clock(upright: Int = 0) {
        val requests = mutableListOf<Int>()
        var timer: Runnable? = null
        val flip = PortraitFlip(
            upright,
            { task, delay ->
                assertEquals(200L, delay)
                assertNull(timer)
                timer = task
            },
            { task -> if (timer === task) timer = null },
            { requests.add(it) },
        )

        fun settle(degrees: Int) {
            flip.sample(degrees)
            val task = timer
            timer = null
            task?.run()
        }
    }

    @Test fun flipsOnlyBetweenPortraitDirections() {
        val clock = Clock()
        for (angle in listOf(0, 2, 90, 180, 179, 270, 359)) clock.settle(angle)
        assertEquals(listOf(UP, DOWN, UP), clock.requests)
    }

    @Test fun naturalLandscapeUsesThePortraitAxis() {
        val clock = Clock(90)
        for (angle in listOf(0, 90, 180, 270, 359, 90)) clock.settle(angle)
        assertEquals(listOf(UP, DOWN, UP), clock.requests)
    }

    @Test fun flatSidewaysAndCancelledSamplesCannotFlipTheScreen() {
        val clock = Clock()
        for (angle in listOf(-1, 36, 90, 144, 216, 270, 324)) {
            clock.flip.sample(180)
            clock.settle(angle)
        }
        clock.flip.sample(180)
        val pending = checkNotNull(clock.timer)
        clock.flip.reset()
        assertNull(clock.timer)
        pending.run()
        assertEquals(emptyList<Int>(), clock.requests)
    }

    private class Window(override val inverted: Boolean = false) : ReaderOrientationSession.Window {
        override var requestedOrientation = -1
        var active: ((Int) -> Unit)? = null

        override fun watchPortrait(apply: (Int) -> Unit): () -> Unit {
            assertNull(active)
            active = apply
            return { active = null }
        }
    }

    @Test fun focusAndActivityChangesStopOldCallbacksAndPreserveTheLastDirection() {
        val session = ReaderOrientationSession()
        val first = Window(inverted = true)
        session.attach(first, focused = false)
        session.openAutoPortrait("feed")
        assertNull(first.active)
        assertEquals(DOWN, first.requestedOrientation)
        session.onFocusChanged(true)
        val old = checkNotNull(first.active)
        old(UP)
        assertEquals(UP, first.requestedOrientation)
        session.onFocusChanged(false)
        assertNull(first.active)
        session.onFocusChanged(true)
        old(DOWN)
        assertEquals(UP, first.requestedOrientation)
        session.detach()
        assertNull(first.active)
        assertEquals(-1, first.requestedOrientation)
        val second = Window()
        session.attach(second)
        assertEquals(UP, second.requestedOrientation)
        checkNotNull(second.active)(DOWN)
        assertEquals(DOWN, second.requestedOrientation)
        session.clear()
        assertNull(second.active)
        assertEquals(-1, second.requestedOrientation)
    }

    @Test fun feedHandoffAndFixedModesRevokeEarlierSensors() {
        val session = ReaderOrientationSession()
        val window = Window()
        session.attach(window)
        session.openAutoPortrait("feed")
        val feed = checkNotNull(window.active)
        feed(DOWN)
        session.openAutoPortrait("player")
        session.close("feed")
        feed(UP)
        assertEquals(DOWN, window.requestedOrientation)
        val player = checkNotNull(window.active)
        session.open("player", DOWN)
        assertNull(window.active)
        player(UP)
        assertEquals(DOWN, window.requestedOrientation)
        session.open("reader", UP)
        session.close("player")
        player(DOWN)
        assertEquals(UP, window.requestedOrientation)
        session.close("reader")
        assertEquals(-1, window.requestedOrientation)
    }
}
