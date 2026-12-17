package com.fqapp.fqapp

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.verify

class EinkRefreshPluginTest {
    private class FakeEnvironment(
        override val packageName: String = "com.fqapp.fqapp",
        override val deviceSummary: String = "TestVendor/TestBrand/TestModel/qcom sdk=34",
        private val classes: Map<String, Class<*>> = emptyMap(),
        private val services: Map<String, Any> = emptyMap(),
        private val fakeViewClass: Class<*> = StandardViewStub::class.java,
        private val fakeDecorView: Any? = null,
        private val fakeSize: Pair<Int, Int>? = null,
    ) : EpdEnvironment {
        override fun loadClass(name: String): Class<*>? = classes[name]
        override fun getSystemService(name: String): Any? = services[name]
        override fun viewClass(): Class<*> = fakeViewClass
        override fun decorView(): Any? = fakeDecorView
        override fun viewSize() = fakeSize
    }

    class StandardViewStub

    class FakeHisenseEpdManager {
        var clearCount = 0
        var shouldThrow = false

        fun forceClear() {
            if (shouldThrow) throw IllegalStateException("epd busy")
            clearCount++
        }

        fun getEpdMode(): Int = 1
    }

    object FakeOnyxViewUpdateHelper {
        @JvmField val EINK_AUTO_MODE_REGIONAL: Int = 0x1000
        @JvmField val EINK_WAIT_MODE_WAIT: Int = 0x0100
        @JvmField val EINK_WAVEFORM_MODE_GC16: Int = 0x0002
        @JvmField val EINK_UPDATE_MODE_FULL: Int = 0x0020
    }

    class FakeOnyxStaticView {
        companion object {
            var lastRepaintMode: Int? = null
            var fastModeCalls: MutableList<Triple<String, Boolean, Boolean>> = mutableListOf()

            @JvmStatic
            fun repaintEverything(mode: Int) {
                lastRepaintMode = mode
            }

            @JvmStatic
            fun applyApplicationFastMode(app: String, enable: Boolean, clear: Boolean) {
                fastModeCalls.add(Triple(app, enable, clear))
            }

            fun reset() {
                lastRepaintMode = null
                fastModeCalls.clear()
            }
        }
    }

    class FakeOnyxInstanceView {
        var refreshCount = 0
        var a2Enabled = false
        var allowDisable = true

        fun refreshScreen() {
            refreshCount++
        }

        fun enableA2() {
            a2Enabled = true
        }

        fun disableA2(): Boolean {
            if (allowDisable) a2Enabled = false
            return allowDisable
        }
    }

    class FakeOnyxRegionView {
        var request: List<Int>? = null

        fun refreshScreen(x: Int, y: Int, width: Int, height: Int, mode: Int) {
            request = listOf(x, y, width, height, mode)
        }
    }

    class FakeRockchipEinkService {
        var fullFrameCount = 0
        private var currentModeValue = 12

        fun sendOneFullFrame() {
            fullFrameCount++
        }

        fun getMode(): Int = currentModeValue

        fun setMode(next: Int) {
            currentModeValue = next
        }
    }

    class FakeUnmappedEinkService {
        fun getMode(): Int = 12
        fun setMode(@Suppress("UNUSED_PARAMETER") mode: Int) {}
    }

    @Test
    fun plainDeviceFallsBackToNoopDriver() {
        val driver = EpdDriverProber.probe(FakeEnvironment())

        assertEquals("none", driver.capabilities.driver)
        assertFalse(driver.capabilities.canFullRefresh)
        assertFalse(driver.capabilities.canFastMode)
        assertFalse(driver.fullRefresh())
        assertTrue(driver.setMode(EpdRefreshMode.SYSTEM))
        assertFalse(driver.setMode(EpdRefreshMode.FULL))
        assertFalse(driver.setMode(EpdRefreshMode.FAST))
        assertTrue(driver.restore())
    }

    @Test
    fun hisenseDriverRequiresBothClassAndEpdService() {
        val classOnly = EpdDriverProber.probe(
            FakeEnvironment(
                classes = mapOf("com.hmct.epd.EpdManager" to FakeHisenseEpdManager::class.java),
            ),
        )
        assertEquals("none", classOnly.capabilities.driver)
        assertFalse(classOnly.capabilities.canFullRefresh)

        val service = FakeHisenseEpdManager()
        val driver = EpdDriverProber.probe(
            FakeEnvironment(
                classes = mapOf("com.hmct.epd.EpdManager" to FakeHisenseEpdManager::class.java),
                services = mapOf("epd" to service),
            ),
        )
        assertEquals("hisense", driver.capabilities.driver)
        assertTrue(driver.capabilities.canFullRefresh)
        assertFalse(driver.capabilities.canFastMode)
        assertTrue(driver.fullRefresh())
        assertEquals(1, service.clearCount)
        assertFalse(driver.setMode(EpdRefreshMode.FAST))

        service.shouldThrow = true
        assertFalse(driver.fullRefresh())
    }

    @Test
    fun onyxStaticViewDriverSupportsFullRefreshFastModeAndRestore() {
        FakeOnyxStaticView.reset()
        val driver = EpdDriverProber.probe(
            FakeEnvironment(
                classes = mapOf(
                    "android.onyx.ViewUpdateHelper" to FakeOnyxViewUpdateHelper::class.java,
                ),
                fakeViewClass = FakeOnyxStaticView::class.java,
            ),
        )

        assertEquals("onyx", driver.capabilities.driver)
        assertTrue(driver.capabilities.canFullRefresh)
        assertTrue(driver.capabilities.canFastMode)

        assertTrue(driver.fullRefresh())
        assertEquals(0x1122, FakeOnyxStaticView.lastRepaintMode)

        assertTrue(driver.setMode(EpdRefreshMode.FAST))
        assertEquals(
            listOf(Triple("com.fqapp.fqapp", true, true)),
            FakeOnyxStaticView.fastModeCalls,
        )

        assertTrue(driver.restore())
        assertEquals(
            listOf(
                Triple("com.fqapp.fqapp", true, true),
                Triple("com.fqapp.fqapp", false, true),
            ),
            FakeOnyxStaticView.fastModeCalls,
        )

        // Calling restore twice must be a safe no-op.
        assertTrue(driver.restore())
        assertEquals(2, FakeOnyxStaticView.fastModeCalls.size)
    }

    @Test
    fun onyxInstanceViewDriverUsesDecorViewAndDegradesWhenViewMissing() {
        val decorView = FakeOnyxInstanceView()
        var activeView: Any? = decorView
        val env = object : EpdEnvironment {
            override val packageName = "com.fqapp.fqapp"
            override val deviceSummary = "ONYX/ONYX/Leaf3/qcom sdk=30"
            override fun loadClass(name: String): Class<*>? = null
            override fun getSystemService(name: String): Any? = null
            override fun viewClass(): Class<*> = FakeOnyxInstanceView::class.java
            override fun decorView(): Any? = activeView
        }

        val driver = EpdDriverProber.probe(env)
        assertEquals("onyx", driver.capabilities.driver)
        assertTrue(driver.capabilities.canFullRefresh)
        assertTrue(driver.capabilities.canFastMode)

        assertTrue(driver.fullRefresh())
        assertEquals(1, decorView.refreshCount)

        assertTrue(driver.setMode(EpdRefreshMode.FAST))
        assertTrue(decorView.a2Enabled)
        decorView.allowDisable = false
        assertFalse(driver.setMode(EpdRefreshMode.FULL))
        assertTrue(decorView.a2Enabled)
        decorView.allowDisable = true
        assertTrue(driver.setMode(EpdRefreshMode.SYSTEM))
        assertFalse(decorView.a2Enabled)

        activeView = null
        assertFalse(driver.fullRefresh())
        assertFalse(driver.setMode(EpdRefreshMode.FAST))
    }

    @Test
    fun onyxRegionRefreshUsesDecorSizeAndVendorWaveform() {
        val view = FakeOnyxRegionView()
        val env = FakeEnvironment(
            classes = mapOf("android.onyx.ViewUpdateHelper" to FakeOnyxViewUpdateHelper::class.java),
            fakeViewClass = view.javaClass,
            fakeDecorView = view,
            fakeSize = 1080 to 1440,
        )
        val driver = EpdDriverProber.probe(env)
        assertTrue(driver.fullRefresh())
        assertEquals(listOf(0, 0, 1080, 1440, 0x1122), view.request)
        assertFalse(driver.capabilities.canFastMode)
    }

    @Test
    fun genericEinkServiceUsesSendOneFullFrameAndLogsCurrentMode() {
        val service = FakeRockchipEinkService()
        val driver = EpdDriverProber.probe(
            FakeEnvironment(services = mapOf("eink" to service)),
        )

        assertEquals("eink-service", driver.capabilities.driver)
        assertTrue(driver.capabilities.canFullRefresh)
        assertFalse(driver.capabilities.canFastMode)
        assertTrue(driver.capabilities.diagnostics.contains("currentMode=12"))
        assertTrue(driver.capabilities.diagnostics.contains("setMode(1)"))

        assertTrue(driver.fullRefresh())
        assertEquals(1, service.fullFrameCount)
        assertEquals(12, service.getMode())
        assertFalse(driver.setMode(EpdRefreshMode.FAST))
    }

    @Test
    fun unmappedEinkServiceStillCapturesDiagnosticsWithoutEnablingUnsupportedModes() {
        val service = FakeUnmappedEinkService()
        val driver = EpdDriverProber.probe(
            FakeEnvironment(services = mapOf("eink" to service)),
        )

        assertEquals("none", driver.capabilities.driver)
        assertFalse(driver.capabilities.canFullRefresh)
        assertFalse(driver.capabilities.canFastMode)
        assertTrue(driver.capabilities.diagnostics.contains("currentMode=12"))
        assertTrue(driver.capabilities.diagnostics.contains("setMode(1)"))
    }

    @Test
    fun methodChannelContractHandlesAllCallsAndRejectsBadMode() {
        val service = FakeRockchipEinkService()
        val driver = EpdDriverProber.probe(
            FakeEnvironment(services = mapOf("eink" to service)),
        )

        val capsResult = mock(MethodChannel.Result::class.java)
        EinkRefreshPlugin.handleCall(MethodCall("getCapabilities", null), capsResult, driver)
        verify(capsResult).success(driver.capabilities.toChannelMap())

        val supportedResult = mock(MethodChannel.Result::class.java)
        EinkRefreshPlugin.handleCall(MethodCall("isSupported", null), supportedResult, driver)
        verify(supportedResult).success(true)

        val refreshResult = mock(MethodChannel.Result::class.java)
        EinkRefreshPlugin.handleCall(MethodCall("fullRefresh", null), refreshResult, driver)
        verify(refreshResult).success(true)
        assertEquals(1, service.fullFrameCount)

        val badModeResult = mock(MethodChannel.Result::class.java)
        EinkRefreshPlugin.handleCall(MethodCall("setMode", "turbo"), badModeResult, driver)
        verify(badModeResult).error("BAD_ARGUMENT", "Expected mode in [system, full, fast]", null)

        val restoreResult = mock(MethodChannel.Result::class.java)
        EinkRefreshPlugin.handleCall(MethodCall("restore", null), restoreResult, driver)
        verify(restoreResult).success(true)

        val unknownResult = mock(MethodChannel.Result::class.java)
        EinkRefreshPlugin.handleCall(MethodCall("unknown", null), unknownResult, driver)
        verify(unknownResult).notImplemented()
    }
}
