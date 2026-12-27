package com.fqapp.fqapp

import android.os.Handler
import android.view.View
import org.json.JSONObject
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.times
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when`

/** Boundary overlay must only survive when another chapter can be prepared. */
class ReaderEpubBoundaryTest {
    private fun command(name: String, key: String = "book:8") = mock(JSONObject::class.java).also {
        `when`(it.optString("docKey")).thenReturn(key)
        `when`(it.optString("name")).thenReturn(name)
    }

    @Test fun queuedTurnsFollowTheNeighbourEvenAcrossSkippedOrReversedFiles() {
        for (key in listOf("book:11", "book:5")) {
            val handoff = ReaderEpubBoundary("book:8", key)
            assertTrue(handoff.accepts(key))
            for (name in listOf("next", "previous")) {
                val pending = command(name)
                assertTrue(handoff.carry(pending, key, 12))
                verify(pending).put("docKey", key)
                verify(pending).put("contentRevision", 12 as Any)
                verify(pending).remove("section")
            }
        }
    }

    @Test fun chapterJumpOrStaleDocumentNeverInheritsQueuedTurns() {
        val handoff = ReaderEpubBoundary("book:8", "book:11")
        assertFalse(handoff.accepts("book:12"))
        assertFalse(handoff.carry(command("next"), "book:12", 9))
        assertFalse(handoff.carry(command("previous", "book:4"), "book:11", 9))
        for (name in listOf("goTo", "page", "fraction", "scrollAdvance")) {
            assertFalse(handoff.carry(command(name), "book:11", 9))
        }
        assertFalse(ReaderEpubBoundary("book:8", null).carry(command("next"), "book:9", 9))
    }

    @Test fun hiddenWebViewDoesNotExpireNavigationWhileFramesArePaused() {
        val handler = mock(Handler::class.java)
        val web = mock(View::class.java)
        `when`(web.windowVisibility).thenReturn(View.GONE, View.VISIBLE)
        `when`(web.isShown).thenReturn(false, true)
        var expired = false
        val timeout = readerEpubTimeout(handler, web, 12000) { expired = true }
        timeout.run()
        timeout.run()
        verify(handler, times(3)).postDelayed(timeout, 12000)
        assertFalse(expired)
        timeout.run()
        assertTrue(expired)
    }

    @Test fun singleDocumentUsesSectionNeighbours() {
        assertFalse(readerEpubHasContinuation(-1, false, false, false, 0, 3))
        assertTrue(readerEpubHasContinuation(1, false, false, false, 0, 3))
        assertTrue(readerEpubHasContinuation(-1, false, false, false, 1, 3))
        assertTrue(readerEpubHasContinuation(1, false, false, false, 1, 3))
        assertTrue(readerEpubHasContinuation(-1, false, false, false, 2, 3))
        assertFalse(readerEpubHasContinuation(1, false, false, false, 2, 3))
    }

    @Test fun singleChapterBookNeverKeepsBoundaryOverlay() {
        assertFalse(readerEpubHasContinuation(-1, false, false, false, 0, 1))
        assertFalse(readerEpubHasContinuation(1, false, false, false, 0, 1))
    }

    @Test fun joinedWindowUsesPreparedWindowEdges() {
        assertFalse(readerEpubHasContinuation(-1, true, false, true, 1, 3))
        assertTrue(readerEpubHasContinuation(1, true, false, true, 1, 3))
        assertTrue(readerEpubHasContinuation(-1, true, true, false, 1, 3))
        assertFalse(readerEpubHasContinuation(1, true, true, false, 1, 3))
    }

    @Test fun missingDirectionNeverKeepsOverlay() {
        assertFalse(readerEpubHasContinuation(0, false, false, false, 1, 3))
        assertFalse(readerEpubHasContinuation(0, true, true, true, 1, 3))
    }
}
