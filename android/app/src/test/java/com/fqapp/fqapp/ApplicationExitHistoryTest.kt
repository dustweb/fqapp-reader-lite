package com.fqapp.fqapp

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.*

class ApplicationExitHistoryTest {
    @Test fun `old Android never touches the unsupported system API`() {
        val context = mock(Context::class.java)
        assertTrue(ApplicationExitHistory.read(context, 29).isEmpty())
        verifyNoInteractions(context)
    }

    @Test fun `reads only own package and preserves system values in KiB`() {
        val context = mock(Context::class.java)
        val manager = mock(ActivityManager::class.java)
        val info = mock(ApplicationExitInfo::class.java)
        `when`(context.packageName).thenReturn("com.fqapp.fqapp.debug")
        `when`(context.getSystemService(Context.ACTIVITY_SERVICE)).thenReturn(manager)
        `when`(manager.getHistoricalProcessExitReasons("com.fqapp.fqapp.debug", 0, 5))
            .thenReturn(List(8) { info })
        `when`(info.timestamp).thenReturn(1797000000123L)
        `when`(info.reason).thenReturn(5)
        `when`(info.status).thenReturn(11)
        `when`(info.importance).thenReturn(100)
        `when`(info.pss).thenReturn(123456L)
        `when`(info.rss).thenReturn(234567L)
        `when`(info.pid).thenReturn(4321)
        `when`(info.processName).thenReturn("com.fqapp.fqapp.debug:worker")
        `when`(info.description).thenReturn("native crash")
        val records = ApplicationExitHistory.read(context, 30)
        assertEquals(5, records.size)
        assertEquals(mapOf(
            "timestamp" to 1797000000123L, "reason" to 5, "status" to 11,
            "importance" to 100, "pssKb" to 123456L, "rssKb" to 234567L,
            "pid" to 4321, "processName" to "com.fqapp.fqapp.debug:worker",
            "description" to "native crash",
        ), records.first())
        verify(manager).getHistoricalProcessExitReasons("com.fqapp.fqapp.debug", 0, 5)
    }

    @Test fun `system service failures degrade to an empty result`() {
        val context = mock(Context::class.java)
        `when`(context.getSystemService(Context.ACTIVITY_SERVICE))
            .thenThrow(SecurityException("OEM restriction"))
        assertTrue(ApplicationExitHistory.read(context, 32).isEmpty())
    }
}
