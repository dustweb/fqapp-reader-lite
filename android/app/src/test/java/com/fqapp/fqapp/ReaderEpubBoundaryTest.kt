package com.fqapp.fqapp

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Boundary overlay must only survive when another chapter can be prepared. */
class ReaderEpubBoundaryTest {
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
