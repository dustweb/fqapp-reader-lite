package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class ListenMediaSessionTest {
    private class Controller(val owner: String, val isCurrent: () -> Boolean)

    private val released = mutableListOf<Controller>()
    private val sessions = ListenMediaSession(::Controller) { controller ->
        // Android may deliver one last callback while the old session is being released.
        assertFalse(controller.isCurrent())
        released.add(controller)
    }

    @Test
    fun progressAndChapterUpdatesKeepTheControllerAndItsButtons() {
        val active = sessions.update("a")
        val button = sessions.buttonId
        assertSame(active, sessions.update("a"))
        assertSame(active, sessions.current)
        assertTrue(active.isCurrent())
        assertTrue(sessions.accepts(button))
        assertFalse(sessions.accepts(null))
        assertTrue(released.isEmpty())
    }

    @Test
    fun reclaimingAnOwnerCannotReviveItsOldCallbacksOrButtons() {
        val first = sessions.update("a")
        val firstButton = sessions.buttonId
        val pendingSeek = first.isCurrent
        val second = sessions.update("b")
        val secondButton = sessions.buttonId
        assertFalse(first.isCurrent())
        assertFalse(sessions.accepts(firstButton))
        assertTrue(second.isCurrent())

        val replacement = sessions.update("a")
        assertNotSame(first, replacement)
        assertEquals(first.owner, replacement.owner)
        assertFalse(pendingSeek())
        assertFalse(second.isCurrent())
        assertFalse(sessions.accepts(firstButton))
        assertFalse(sessions.accepts(secondButton))
        assertTrue(replacement.isCurrent())
        assertTrue(sessions.accepts(sessions.buttonId))
        assertEquals(listOf(first, second), released)
    }

    @Test
    fun shutdownRetiresCallbacksAndRecreatedServiceRejectsEarlierButtons() {
        val active = sessions.update("a")
        val button = sessions.buttonId
        sessions.clear()
        sessions.clear()
        assertFalse(active.isCurrent())
        assertNull(sessions.current)
        assertFalse(sessions.accepts(button))
        assertEquals(listOf(active), released)

        val restarted = ListenMediaSession(::Controller) {}
        restarted.update("a")
        assertNotEquals(button, restarted.buttonId)
        assertFalse(restarted.accepts(button))
    }
}
