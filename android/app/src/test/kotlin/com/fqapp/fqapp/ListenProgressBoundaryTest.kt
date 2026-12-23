package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Test

class ListenProgressBoundaryTest {
    @Test
    fun compactOnlyRecognisedChapterNumbers() {
        assertEquals("第128章", compactEpisode(" 第 128 章 山谷初遇 "))
        assertEquals("第十二回", compactEpisode("第十二回：长安"))
        assertEquals("第３集", compactEpisode("第３集·回家"))
        assertEquals("序幕 · 第一天", compactEpisode("序幕 · 第一天"))
        assertEquals("第一回家", compactEpisode("第一回家"))
        assertEquals("第2章（下）", compactEpisode("第2章（下）"))
        assertEquals("第三回", compactEpisode("第　三　回 归来"))
    }

    @Test
    fun progressStaysVisibleWithoutDuplicatingTheTitle() {
        assertEquals("第2章 · 71% · 约剩1分钟", listenSubtitle("山间一日", "第2章 晨雾", "71%", "约剩1分钟"))
        assertEquals("71% · 约剩1分钟 · 穿过山谷后的第一场雨", listenSubtitle(
            "山间一日", "穿过山谷后的第一场雨", "71%", "约剩1分钟"
        ))
        assertEquals("100%", listenSubtitle("第2章 晨雾", "第2章 晨雾", "100%", null))
        assertEquals("9%", listenSubtitle("晨雾", " ", "9%", null))
    }

    @Test
    fun labelsRespectSpeedAndFreezeWhilePaused() {
        val chapter = ListenProgress(0, 120_000, 2f, true, 0)
        assertEquals(60L, chapter.remainingBucketSecondsAt(0))
        assertEquals(59L, chapter.remainingBucketSecondsAt(1))
        assertEquals(59L, chapter.remainingBucketSecondsAt(49_999))
        assertEquals(10L, chapter.remainingBucketSecondsAt(50_000))
        assertEquals(0L, chapter.remainingBucketSecondsAt(60_000))
        assertEquals(0L, ListenProgress(0, 0, 1f, true, 0).remainingBucketSecondsAt(0))
        assertEquals(59L, ListenProgress(0, 29_999, 0.5f, false, 0).remainingBucketSecondsAt(90_000))
        assertEquals(4_980L, ListenProgress(0, 4_980_000, 1f, false, 0).remainingBucketSecondsAt(0))
    }

    @Test
    fun longChaptersWakeForTheLastTenSecondsEvenWithinOnePercent() {
        val chapter = ListenProgress(3_585_000, 3_600_000, 1f, true, 0)
        assertEquals(5_000L, chapter.nextUpdateDelayMs(0))
        assertEquals(10_000L, chapter.nextUpdateDelayMs(5_000))
        assertEquals(null, chapter.nextUpdateDelayMs(15_000))
    }

    @Test
    fun fractionalRateWakesWhenThePercentActuallyIncreases() {
        val chapter = ListenProgress(0, 631_101, 1.25f, true, 0)
        assertEquals(0, chapter.percentAt(5_049))
        assertEquals(1, chapter.percentAt(5_050))
        val delay = requireNotNull(chapter.nextUpdateDelayMs(0))
        assertEquals(5_050L, delay)
    }

    @Test
    fun minuteBoundaryUsesTheSameIntegerPositionAsTheLabel() {
        val chapter = ListenProgress(0, 1_566_501, 1.3f, true, 0)
        assertEquals(21L, chapter.remainingMinutesAt(5_001))
        assertEquals(20L, chapter.remainingMinutesAt(5_002))
        assertEquals(5_002L, chapter.nextUpdateDelayMs(0))
    }

    @Test
    fun schedulingMidTickKeepsTheOriginalClockAnchor() {
        val chapter = ListenProgress(0, 631_101, 1.25f, true, 100)
        assertEquals(4_047L, chapter.nextUpdateDelayMs(1_103))
        assertEquals(1_000L, chapter.nextUpdateDelayMs(5_149))
    }
}
