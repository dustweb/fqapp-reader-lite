package com.fqapp.fqapp

import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RuntimeDecoderRecoveryTest {
    @Test fun `strict software selection never falls back to hardware`() {
        val hardware = requireNotNull(
            MediaCodecInfo.newInstance(
                "OMX.qcom.video.decoder.avc",
                "video/avc",
                "video/avc",
                null,
                false,
                false,
                false,
                false,
                false,
            )
        )
        val delegate = object : MediaCodecSelector {
            override fun getDecoderInfos(
                mimeType: String,
                requiresSecureDecoder: Boolean,
                requiresTunnelingDecoder: Boolean,
            ): List<MediaCodecInfo> = listOf(hardware)
        }
        val selectionState = SoftwareDecoderSelectionState()

        val strict = SoftwareOnlyCodecSelector(
            strict = true,
            delegate = delegate,
            selectionState = selectionState,
        )
        val relaxed = SoftwareOnlyCodecSelector(strict = false, delegate = delegate)

        assertTrue(strict.getDecoderInfos("video/avc", false, false).isEmpty())
        assertEquals("video/avc", selectionState.pendingEmptyVideoMime())
        assertTrue(selectionState.consumeEmpty("video/avc"))
        assertFalse(selectionState.consumeEmpty("video/avc"))
        assertEquals(
            listOf(hardware),
            relaxed.getDecoderInfos("video/avc", false, false)
        )
        assertTrue(PlayerBuildOptions(strictSoftwareDecoder = true).strictSoftwareDecoder)
        assertFalse(PlayerBuildOptions().strictSoftwareDecoder)
    }

    @Test fun `decoder diagnostic text is bounded and URL free`() {
        val safe = safeNativeDiagnosticInfo(
            "codec failed at https://cdn.invalid/video?sign=secret " + "x".repeat(600)
        )

        assertTrue(safe!!.contains("<redacted-url>"))
        assertFalse(safe.contains("cdn.invalid"))
        assertFalse(safe.contains("sign=secret"))
        assertEquals(512, safe.length)
        assertNull(safeNativeDiagnosticInfo(null))
    }

    @Test fun `strict video selector preserves ordinary audio selection`() {
        val hardwareVideo = requireNotNull(
            MediaCodecInfo.newInstance(
                "OMX.qcom.video.decoder.avc",
                "video/avc",
                "video/avc",
                null,
                false,
                false,
                false,
                false,
                false,
            )
        )
        val audio = requireNotNull(
            MediaCodecInfo.newInstance(
                "OMX.google.aac.decoder",
                "audio/mp4a-latm",
                "audio/mp4a-latm",
                null,
                false,
                false,
                false,
                false,
                false,
            )
        )
        val delegate = object : MediaCodecSelector {
            override fun getDecoderInfos(
                mimeType: String,
                requiresSecureDecoder: Boolean,
                requiresTunnelingDecoder: Boolean,
            ): List<MediaCodecInfo> =
                if (mimeType.startsWith("video/")) listOf(hardwareVideo) else listOf(audio)
        }
        val selector = SoftwareOnlyCodecSelector(
            strict = true,
            delegate = delegate,
            selectionState = SoftwareDecoderSelectionState(),
        )

        assertTrue(selector.getDecoderInfos("video/avc", false, false).isEmpty())
        assertEquals(
            listOf(audio),
            selector.getDecoderInfos("audio/mp4a-latm", false, false),
        )
    }
}
