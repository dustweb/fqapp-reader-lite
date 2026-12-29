package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TtsUtteranceQueueTest {
    @Test
    fun timeoutTargetsNextSentenceEvenIfItNeverStarts() {
        val queue = TtsUtteranceQueue()
        queue.enqueue("a", append = false)
        queue.enqueue("b", append = true)
        assertEquals("a", queue.currentId)
        assertTrue(queue.accept("a", "start"))
        assertTrue(queue.accept("a", "done"))
        assertEquals("b", queue.currentId)
        assertFalse(queue.accept("a", "start"))
        assertEquals("b", queue.currentId)
        assertTrue(queue.accept("b", "done"))
        assertNull(queue.currentId)
    }

    @Test
    fun appendingOrFinishingAnotherSentenceDoesNotReplaceTheStartedOne() {
        val queue = TtsUtteranceQueue()
        queue.enqueue("a", append = false)
        queue.accept("a", "start")
        queue.enqueue("b", append = true)
        assertEquals("a", queue.currentId)
        queue.accept("b", "start")
        assertEquals("b", queue.currentId)
        queue.accept("a", "done")
        assertEquals("b", queue.currentId)
    }

    @Test
    fun missingCompletionDoesNotLeaveAnOrphanOrAcceptLateErrors() {
        for (started in listOf(true, false)) {
            val queue = TtsUtteranceQueue()
            queue.enqueue("a", append = false)
            queue.enqueue("b", append = true)
            queue.accept("a", "start")
            queue.accept("b", "range")
            assertEquals("a", queue.currentId)
            if (started) {
                assertTrue(queue.accept("b", "start"))
                assertEquals("b", queue.currentId)
            }
            assertTrue(queue.accept("b", "done"))
            assertNull(queue.currentId)
            assertFalse(queue.accept("a", "error"))
            assertFalse(queue.accept("a", "done"))
        }
    }

    @Test
    fun flushAndStopInvalidateOldCallbacks() {
        val queue = TtsUtteranceQueue()
        queue.enqueue("old", append = false)
        queue.accept("old", "start")
        queue.enqueue("new", append = false)
        assertFalse(queue.accept("old", "engine_stopped"))
        assertEquals("new", queue.currentId)
        queue.accept("new", "start")
        queue.clear()
        assertFalse(queue.accept("new", "error"))
        assertNull(queue.currentId)
    }
}
