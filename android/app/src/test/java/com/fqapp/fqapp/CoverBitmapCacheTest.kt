package com.fqapp.fqapp

import android.net.NetworkCapabilities
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.SocketTimeoutException
import java.net.URL
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CoverBitmapCacheTest {
    @Test fun smallAndMediumCoversAreNotSubsampledOrEnlarged() {
        for ((w, h) in listOf(120 to 160, 300 to 400, 512 to 512)) {
            assertEquals(1, coverSampleSize(w, h))
            assertEquals(w to h, coverSize(w, h))
        }
        assertEquals(1, coverSampleSize(600, 800))
        assertEquals(384 to 512, coverSize(600, 800))
    }

    @Test fun largeAndWideCoversKeepTheirAspectWithinTheMediaBudget() {
        assertEquals(2, coverSampleSize(768, 1024))
        assertEquals(4, coverSampleSize(1800, 2400))
        assertEquals(512 to 288, coverSize(1920, 1080))
        assertEquals(512 to 512, coverSize(3000, 3000))
        assertEquals(1 to 512, coverSize(1, 4096))
    }

    @Test fun rejectsOversizedAndEmptyStreamsWithoutDependingOnHeaders() {
        assertNull(readCoverBytes(byteArrayOf().inputStream()))
        val payload = byteArrayOf(1, 2, 3)
        assertTrue(payload.contentEquals(readCoverBytes(payload.inputStream())))
        assertNull(readCoverBytes(ByteArray(4 * 1024 * 1024 + 1).inputStream()))
    }

    @Test fun fallbackIsOpaqueAndKeepsTheTitleRegionDark() {
        val pixels = defaultArtworkPixels(160)
        assertEquals(160 * 160, pixels.size)
        assertTrue(pixels.all { it ushr 24 == 255 })
        assertTrue(((pixels[0] ushr 16) and 255) < 60)
        assertTrue(((pixels[145 * 160 + 132] ushr 16) and 255) > 230)
    }

    @Test fun sameUrlSharesBothInFlightAndDecodedCover() {
        val cache = CoverBitmapCache<String>()
        val request = cache.select("a.jpg")!!
        assertNull(cache.select("a.jpg"))
        assertTrue(cache.accept(request, "bitmap-a"))
        assertNull(cache.select("a.jpg"))
        assertEquals("bitmap-a", cache.value)
        assertNull(cache.retry(request))
    }

    @Test fun retriesAreBoundedEvenWhenNotificationsKeepUpdating() {
        val cache = CoverBitmapCache<String>()
        val initial = cache.select("a.jpg")!!
        val first = cache.retry(initial)!!
        assertEquals(1_000L, first.delayMs)
        assertNull(cache.retry(initial))
        assertNull(cache.select("a.jpg"))
        val second = cache.retry(first)!!
        assertEquals(4_000L, second.delayMs)
        assertNull(cache.retry(second))
        assertTrue(cache.accept(second, null))
        assertNull(cache.value)
        repeat(100) { assertNull(cache.select("a.jpg")) }
    }

    @Test fun switchAwayAndBackDiscardsStaleCallbacksAndResetsRetryBudget() {
        val cache = CoverBitmapCache<String>()
        val stale = cache.retry(cache.select("a.jpg")!!)!!
        val other = cache.select("b.jpg")!!
        assertTrue(cache.accept(other, "bitmap-b"))
        val fresh = cache.select("a.jpg")!!
        assertNull(cache.value)
        assertFalse(cache.isCurrent(stale))
        assertFalse(cache.accept(stale, "stale"))
        assertNull(cache.retry(stale))
        val retry = cache.retry(fresh)!!
        assertEquals(1_000L, retry.delayMs)
        assertTrue(cache.accept(retry, "bitmap-a"))
        assertEquals("bitmap-a", cache.value)
    }

    @Test fun emptyUrlClearsTheCoverAndInvalidatesQueuedRetries() {
        val cache = CoverBitmapCache<String>()
        cache.accept(cache.select("a.jpg")!!, "bitmap")
        assertNull(cache.select(""))
        assertNull(cache.value)
        val retry = cache.retry(cache.select("b.jpg")!!)!!
        assertNull(cache.select(" "))
        assertFalse(cache.isCurrent(retry))
        assertFalse(cache.accept(retry, "bitmap-b"))
    }

    @Test fun offlineKeepsDecodedCoverButDifferentBookClearsIt() {
        val cache = CoverBitmapCache<String>()
        cache.accept(cache.select("a", CoverNetwork.WIFI)!!, "bitmap-a")
        assertNull(cache.select("a", CoverNetwork.OFFLINE))
        assertEquals("bitmap-a", cache.value)
        assertNull(cache.select("a", CoverNetwork.WIFI))
        assertNull(cache.select("b", CoverNetwork.OFFLINE))
        assertNull(cache.value)
        val fresh = cache.select("b", CoverNetwork.WIFI)!!
        assertEquals("b", fresh.url)
        assertEquals(CoverNetwork.WIFI, fresh.network)
        assertNull(cache.select("b", CoverNetwork.WIFI))
    }

    @Test fun stricterPolicyReplacesRequestsAndOfflineCancelsRetries() {
        val cache = CoverBitmapCache<String>()
        val old = cache.select("a")!!
        val wifi = cache.select("a", CoverNetwork.WIFI)!!
        assertFalse(cache.accept(old, "late"))
        val retry = cache.retry(wifi)!!
        assertEquals(CoverNetwork.WIFI, retry.network)
        assertNull(cache.select("a", CoverNetwork.OFFLINE))
        assertFalse(cache.isCurrent(retry))
        assertNull(cache.retry(retry))
        assertFalse(cache.accept(retry, "late"))
        val resumed = cache.select("a", CoverNetwork.WIFI)!!
        assertEquals(0, resumed.attempt)
        assertTrue(cache.accept(resumed, "bitmap-a"))
    }

    @Test fun permanentFailureDoesNotRestartAfterNetworkChange() {
        val cache = CoverBitmapCache<String>()
        val bad = cache.select("bad")!!
        cache.accept(bad, null, permanent = true)
        assertNull(cache.select("bad", CoverNetwork.OFFLINE))
        assertNull(cache.select("bad", CoverNetwork.WIFI))
        assertEquals("good", cache.select("good", CoverNetwork.WIFI)!!.url)
    }

    @Test fun onlyPureWifiCanStartWifiOnlyRequest() {
        val wifi = NetworkCapabilities.TRANSPORT_WIFI
        assertTrue(isWifiOnlyCoverNetwork { it == wifi })
        assertFalse(isWifiOnlyCoverNetwork { false })
        for (other in listOf(
            NetworkCapabilities.TRANSPORT_CELLULAR, NetworkCapabilities.TRANSPORT_VPN,
            NetworkCapabilities.TRANSPORT_ETHERNET, NetworkCapabilities.TRANSPORT_BLUETOOTH
        )) {
            assertFalse(isWifiOnlyCoverNetwork { it == wifi || it == other })
        }
    }

    private class CoverResponse(
        val status: Int = 200,
        val length: Long = -1,
        val body: ByteArray = byteArrayOf(1, 2)
    ) : HttpURLConnection(URL("https://example.invalid/cover")) {
        var reads = 0
        var closed = false
        override fun connect() = Unit
        override fun disconnect() { closed = true }
        override fun usingProxy() = false
        override fun getResponseCode() = status
        override fun getContentLengthLong() = length
        override fun getInputStream() = body.inputStream().also { reads++ }
    }

    @Test fun onlyTransientHttpAndTransportFailuresRetry() {
        for (status in listOf(403, 404, 408, 429, 500, 503)) {
            val response = CoverResponse(status)
            val result = fetchListenCover({ true }, { response }) { "bitmap" }
            assertEquals(if (status == 403 || status == 404) CoverFetch.Rejected else CoverFetch.Retry, result)
            assertEquals(0, response.reads)
            assertTrue(response.closed)
        }
        fun failure(error: Exception) = fetchListenCover({ true }, { throw error }) { "bitmap" }
        assertEquals(CoverFetch.Retry, failure(SocketTimeoutException()))
        assertEquals(CoverFetch.Rejected, failure(MalformedURLException()))
        assertEquals(CoverFetch.Rejected, failure(SecurityException()))
        assertEquals(CoverFetch.Blocked, fetchListenCover({ true }, { null }) { "bitmap" })
    }

    @Test fun invalidOrOversizedCoverIsNeverRetried() {
        val big = CoverResponse(length = 5L * 1024 * 1024)
        assertEquals(CoverFetch.Rejected, fetchListenCover({ true }, { big }) { "bitmap" })
        assertEquals(0, big.reads)
        val unknown = CoverResponse(body = ByteArray(4 * 1024 * 1024 + 1))
        assertEquals(CoverFetch.Rejected, fetchListenCover({ true }, { unknown }) { "bitmap" })
        assertEquals(1, unknown.reads)
        assertEquals(CoverFetch.Rejected, fetchListenCover({ true }, { CoverResponse() }) { null })
        val result = fetchListenCover({ true }, { CoverResponse() }) { it.size }
        assertEquals(2, (result as CoverFetch.Loaded).value)
    }

    @Test fun cancellationBetweenOpeningAndSendingStopsBeforeReading() {
        val response = CoverResponse()
        var current = true
        val result = fetchListenCover({ current }, { current = false; response }) { "bitmap" }
        assertEquals(CoverFetch.Blocked, result)
        assertEquals(0, response.reads)
        assertTrue(response.closed)
    }
}
