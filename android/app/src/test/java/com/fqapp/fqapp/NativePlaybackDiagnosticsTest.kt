package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativePlaybackDiagnosticsTest {
    @Test fun `preserves runtime check and cause frames without signed media URLs`() {
        val cause = IllegalStateException("SpeechTempo nativeProcess failed")
        cause.stackTrace = arrayOf(
            StackTraceElement(
                "com.fqapp.fqapp.SpeechTempoProcessor", "drain", "SpeechTempoProcessor.kt", 180,
            ),
        )
        val error = RuntimeException("Playback failed https://cdn.invalid/book?sign=secret", cause)
        val chain = nativePlaybackExceptionChain(error)
        assertEquals("java.lang.RuntimeException", chain[0]["type"])
        assertEquals("java.lang.IllegalStateException", chain[1]["type"])
        assertEquals("SpeechTempo nativeProcess failed", chain[1]["message"])
        assertTrue(chain[1].getValue("stackTrace")
            .contains("SpeechTempoProcessor.drain(SpeechTempoProcessor.kt:180)"))
        assertFalse(chain.toString().contains("cdn.invalid"))
        assertFalse(chain.toString().contains("sign=secret"))
    }

    @Test fun `large wrapper messages do not hide the underlying cause`() {
        val chain = nativePlaybackExceptionChain(
            RuntimeException("x".repeat(100000), IllegalStateException("EOS")),
        )
        assertEquals(2048, chain[0].getValue("message").length)
        assertEquals("EOS", chain[1]["message"])
    }
}
