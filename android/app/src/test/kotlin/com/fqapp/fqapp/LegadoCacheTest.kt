package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LegadoCacheTest {
    private val snapshot = mapOf(
        "session" to "a",
        "running" to 1,
        "paused" to 0,
        "completed" to 29,
        "total" to 30,
        "title" to "山河录",
    )
    private val controls = LegadoCacheControls()
    private val active = LegadoCacheProgress.parse(snapshot)!!

    @Test
    fun countsUseTheSameFloorAsTheCacheSheet() {
        assertEquals(96, active.percent)
        assertEquals(100, LegadoCacheProgress.parse(snapshot + ("completed" to 31))!!.percent)
        assertEquals(0, LegadoCacheProgress.parse(snapshot + ("total" to 0))!!.percent)
        assertEquals(99, active.copy(total = Int.MAX_VALUE, completed = Int.MAX_VALUE - 1).percent)
        assertNull(LegadoCacheProgress.parse(snapshot - "paused"))
        assertNull(LegadoCacheProgress.parse(snapshot + ("session" to "  ")))
        assertNull(LegadoCacheProgress.parse(snapshot + ("running" to 0)))
        assertNull(LegadoCacheProgress.parse(snapshot + ("paused" to -1)))
    }

    @Test
    fun aNewChapterDoesNotInvalidateVisibleButtonsButPauseAndResumeDo() {
        assertTrue(controls.update(active))
        val first = controls.buttonId
        assertFalse(controls.update(active.copy(completed = 30)))
        assertTrue(controls.accepts("pause", first))
        assertTrue(controls.accepts("cancel", first))
        assertFalse(controls.accepts("resume", first))
        assertFalse(controls.accepts("timeout", first))

        assertTrue(controls.update(active.copy(running = 0, paused = 1)))
        val paused = controls.buttonId
        assertNotEquals(first, paused)
        assertFalse(controls.accepts("pause", first))
        assertTrue(controls.accepts("resume", paused))
        assertFalse(controls.accepts("pause", paused))

        assertTrue(controls.update(active))
        assertFalse(controls.accepts("resume", paused))
        assertFalse(controls.accepts("cancel", first))
        assertTrue(controls.accepts("pause", controls.buttonId))
    }

    @Test
    fun staleIntentsCannotControlNewTasksEvenWhenBookCountMatches() {
        controls.update(active)
        val old = controls.buttonId
        controls.update(active.copy(session = "b"))
        assertFalse(controls.accepts("cancel", old))
        val second = controls.buttonId
        controls.update(active.copy(session = "b", paused = 1))
        assertFalse(controls.accepts("pause", second))
        assertEquals("pause", controls.progress?.toggle)
        val last = controls.buttonId
        controls.clear()
        assertFalse(controls.accepts("cancel", last))
        assertFalse(controls.accepts("pause", null))
        controls.update(active)
        assertFalse(controls.accepts("cancel", old))
    }
}

class LegadoCacheLifecycleTest {
    private class Host : LegadoCacheLifecycle.Host {
        val events = mutableListOf<String>()
        override fun start() { events.add("start") }
        override fun stop() { events.add("stop") }
        override fun showPaused() { events.add("paused") }
        override fun removePaused() { events.add("removePaused") }
        override fun render(immediate: Boolean) { events.add("render:$immediate") }
    }

    private val host = Host()
    private val lifecycle = LegadoCacheLifecycle(host)

    @Test
    fun pausingAllWorkStopsTheDataSyncLeaseAndResumeRequestsAFreshOne() {
        lifecycle.update(true, true)
        assertEquals(listOf("removePaused", "start"), host.events)
        assertTrue(lifecycle.started())
        host.events.clear()

        lifecycle.update(false, true)
        assertEquals(listOf("stop", "paused"), host.events)
        host.events.clear()
        lifecycle.update(true, true)
        assertEquals(listOf("removePaused", "start"), host.events)
        assertTrue(lifecycle.started())
    }

    @Test
    fun chapterUpdatesAndPartiallyPausedQueuesKeepTheCurrentLease() {
        lifecycle.update(true, true)
        assertTrue(lifecycle.started())
        host.events.clear()
        lifecycle.update(true, false)
        lifecycle.update(true, true)
        assertEquals(
            listOf("render:false", "render:true"),
            host.events,
        )
    }

    @Test
    fun pauseBeforeAndroidStartDeliveryKeepsOnlyTheNormalNotification() {
        lifecycle.update(true, true)
        host.events.clear()
        lifecycle.update(false, true)
        assertEquals(listOf("stop", "paused"), host.events)
        // The service must first acknowledge the already accepted Android START,
        // then immediately stop rather than retain a paused dataSync lease.
        assertFalse(lifecycle.started())
        host.events.clear()
        lifecycle.update(true, true)
        assertEquals(listOf("removePaused", "start"), host.events)
    }

    @Test
    fun rapidPauseAndResumeReuseTheAcceptedStartWithoutDuplicateLaunches() {
        lifecycle.update(true, true)
        host.events.clear()
        lifecycle.update(false, true)
        lifecycle.update(true, true)
        assertEquals(listOf("stop", "paused", "removePaused"), host.events)
        assertTrue(lifecycle.started())
        host.events.clear()
        lifecycle.update(true, false)
        assertEquals(listOf("render:false"), host.events)
    }

    @Test
    fun cancellationClearsBothSurfacesAndALateStartCannotRetainTheLease() {
        lifecycle.update(true, true)
        host.events.clear()
        lifecycle.clear()
        assertEquals(listOf("stop", "removePaused"), host.events)
        assertFalse(lifecycle.started())
        host.events.clear()
        lifecycle.update(true, true)
        assertEquals(listOf("removePaused", "start"), host.events)
        assertTrue(lifecycle.started())
        host.events.clear()
        lifecycle.update(false, true)
        lifecycle.clear()
        assertEquals(listOf("stop", "paused", "stop", "removePaused"), host.events)
    }

    @Test
    fun replacementWorkBeforeALateStartUsesTheExistingLaunch() {
        lifecycle.update(true, true)
        lifecycle.clear()
        host.events.clear()
        lifecycle.update(true, true)
        assertEquals(listOf("removePaused"), host.events)
        assertTrue(lifecycle.started())
    }

    @Test
    fun startupFailureAllowsAnExplicitRetryToRequestAnotherService() {
        lifecycle.update(true, true)
        lifecycle.startFailed()
        assertFalse(lifecycle.started())
        host.events.clear()
        lifecycle.update(true, true)
        assertEquals(listOf("removePaused", "start"), host.events)
    }
}
