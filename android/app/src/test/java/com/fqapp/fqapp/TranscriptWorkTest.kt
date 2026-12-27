package com.fqapp.fqapp

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files

class TranscriptWorkTest {
    @Test fun preferCurrentWindowAndWrapToUnfinishedGaps() {
        val done = mutableSetOf<Int>()
        val order = List(5) {
            val next = requireNotNull(TranscriptWork.next(65000, 5, done))
            done.add(next)
            next
        }
        assertEquals(listOf(3, 4, 0, 1, 2), order)
        assertNull(TranscriptWork.next(65000, 5, done))
        assertEquals(0, TranscriptWork.next(-1, 4, emptySet()))
        assertEquals(3, TranscriptWork.next(99000, 4, emptySet()))
        assertEquals(1, TranscriptWork.next(22000, 4, setOf(0, 3)))
    }

    @Test fun resumeAfterInterruptionAndReplaceOnlyReplayedInterval() {
        val root = Files.createTempDirectory("speech-work").toFile()
        try {
            val file = File(root, "chapter.work")
            val before = TranscriptWork(file)
            before.completed.add(2)
            before.merge(40000, 60000, JSONArray("""[[40500,"乙"]]"""))
            File(file.path + ".tmp").writeText("interrupted")
            val work = TranscriptWork(file)
            assertEquals(setOf(2), work.completed)
            assertEquals(0, TranscriptWork.next(43000, 3, work.completed))
            work.merge(0, 20000, JSONArray("""[[40,"甲"],[20001,"丢弃"]]"""))
            work.merge(40000, 60000, JSONArray("""[[40550,"丙"]]"""))
            assertEquals("""[[40,"甲"],[40550,"丙"]]""", TranscriptWork(file).snapshot())
            assertEquals("[]", TranscriptWork(File(root,"different.live")).snapshot())
            work.clear()
            assertFalse(file.exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun rendererOffsetsNeverBecomeChapterPositions() {
        val clock = TranscriptClock()
        clock.offsetUs = 1_000_000_000_000L
        assertEquals(5_000_000L, clock.mediaTimeUs(1_000_005_000_000L, 0, 2, 44100))
        // The same buffer retried after consuming 10ms of stereo PCM.
        assertEquals(5_010_000L, clock.mediaTimeUs(1_000_005_000_000L, 1764, 2, 44100))
        clock.offsetUs = 4_000_000L
        assertEquals(0L, clock.mediaTimeUs(4_000_000L, 0, 1, 16000))
        assertEquals(90_000_000L, clock.mediaTimeUs(94_000_000L, 0, 1, 16000))
    }

    @Test(timeout = 3000) fun idleModelExitKeepsTheSameSubscriptionUntilCancelled() {
        val live = LiveSpeech(4)
        val starts = mutableListOf<Long>()
        live.offer(SpeechFrame(0, 16000, shortArrayOf(1)))
        var stopped = false
        try {
            live.consumeSessions({
                if (stopped) throw java.util.concurrent.CancellationException()
            }) { frame ->
                starts.add(frame.startUs)
                // Simulate the model returning on idle, then a frame after buffering.
                if (starts.size == 1) live.offer(SpeechFrame(16_000_000, 16000, shortArrayOf(2)))
                else stopped = true
            }
        } catch (_: java.util.concurrent.CancellationException) {
            assertEquals(listOf(0L, 16_000_000L), starts)
        }
    }

    @Test fun slowRecognizerDropsBacklogInsteadOfBlockingPlayback() {
        val live = LiveSpeech(7)
        repeat(110) { live.offer(SpeechFrame(it.toLong(), 16000, shortArrayOf(1))) }
        assertTrue(live.frames.size <= 96)
        assertTrue(live.frames.first().startUs > 0L)
        assertEquals(109L, live.frames.last().startUs)
    }
}
