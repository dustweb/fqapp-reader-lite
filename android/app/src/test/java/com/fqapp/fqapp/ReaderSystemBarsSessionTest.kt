package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Test

class ReaderSystemBarsSessionTest {
    private class Window(var state: ReaderSystemBarsSession.State = ReaderSystemBarsSession.State(3, 1, 0)) :
        ReaderSystemBarsSession.Window {
        var restores = 0
        var hides = 0
        override fun snapshot() = state
        override fun apply(policy: ReaderSystemBarsSession.Policy) {
            hides++
            val visible = (if (policy.showStatusBar) 1 else 0) or (if (policy.showNavigationBar) 2 else 0)
            state = ReaderSystemBarsSession.State(visible, 2, state.cutoutMode?.let { if (policy.avoidCutout) 2 else 3 })
        }
        override fun restore(state: ReaderSystemBarsSession.State) {
            this.state = state
            restores++
        }
    }

    @Test fun applyAndRestoreNeverChangeTheCaptionOrSystemOverlays() {
        val status = 1
        val navigation = 2
        val otherTypes = 4 or 0x200
        for (visible in 0..3) {
            val hidden = mutableListOf<Int>()
            val shown = mutableListOf<Int>()
            updateReaderBars(status, navigation, visible or otherTypes, { hidden.add(it) }, { shown.add(it) })
            assertEquals(if (visible == 3) emptyList() else listOf(3 xor visible), hidden)
            assertEquals(if (visible == 0) emptyList() else listOf(visible), shown)
        }
    }

    @Test fun repeatedEntryAndFocusRestoreTheOriginalBarsAndCutoutMode() {
        val session = ReaderSystemBarsSession()
        val window = Window()
        val original = window.state
        session.attach(window)
        session.open("reader")
        session.open("reader")
        assertEquals(1, window.hides)
        assertEquals(2, window.state.visibleTypes)
        window.state = original.copy(visibleTypes = 0) // Lost navigation while unfocused.
        session.reapply()
        assertEquals(2, window.hides)
        assertEquals(2, window.state.visibleTypes)
        assertEquals(3, window.state.cutoutMode)
        session.close("reader")
        assertEquals(original, window.state)
        assertEquals(1, window.restores)
        session.reapply()
        assertEquals(original, window.state)
    }

    @Test fun statusBarToggleKeepsNavigationHiddenAndRestoresOriginalState() {
        val session = ReaderSystemBarsSession()
        val window = Window()
        val original = window.state
        session.attach(window)
        session.open("reader", true, showNavigationBar = false)
        assertEquals(1, window.state.visibleTypes)
        session.open("reader", false, showNavigationBar = false)
        assertEquals(0, window.state.visibleTypes)
        session.open("reader", true, showNavigationBar = false)
        window.state = original
        session.reapply()
        assertEquals(1, window.state.visibleTypes)
        session.close("reader")
        assertEquals(original, window.state)
        assertEquals(1, window.restores)
    }

    @Test fun immersiveAndFocusRetainCutoutChoiceAndRestoreOriginalWindow() {
        val session = ReaderSystemBarsSession()
        val window = Window()
        val original = window.state
        session.attach(window)
        session.open("reader", showStatusBar = true, showNavigationBar = true)
        session.open("reader", showStatusBar = true, showNavigationBar = true, avoidCutout = true)
        assertEquals(ReaderSystemBarsSession.State(3, 2, 2), window.state)
        session.open("reader", showNavigationBar = false, avoidCutout = true)
        assertEquals(ReaderSystemBarsSession.State(0, 2, 2), window.state)
        window.state = original
        session.reapply()
        assertEquals(ReaderSystemBarsSession.State(0, 2, 2), window.state)
        session.open("reader", showNavigationBar = true, avoidCutout = true)
        assertEquals(ReaderSystemBarsSession.State(2, 2, 2), window.state)
        session.close("reader")
        assertEquals(original, window.state)
    }

    @Test fun visibleStatusBarSurvivesActivityRecreation() {
        val session = ReaderSystemBarsSession()
        val first = Window()
        session.attach(first)
        session.open("reader", true, showNavigationBar = false)
        session.detach()
        assertEquals(ReaderSystemBarsSession.State(3, 1, 0), first.state)
        val second = Window(ReaderSystemBarsSession.State(2, 0, 2))
        session.attach(second)
        assertEquals(1, second.state.visibleTypes)
        session.close("reader")
        assertEquals(ReaderSystemBarsSession.State(2, 0, 2), second.state)
    }

    @Test fun aDepartingReaderCannotRestoreOverTheNextReader() {
        val session = ReaderSystemBarsSession()
        val window = Window()
        val original = window.state
        session.attach(window)
        session.open("old", showNavigationBar = false)
        session.open("new")
        session.close("old")
        assertEquals(2, window.state.visibleTypes)
        assertEquals(0, window.restores)
        session.close("new")
        assertEquals(original, window.state)
    }

    @Test fun activityRecreationRestoresEachWindowsOwnState() {
        val session = ReaderSystemBarsSession()
        val first = Window()
        session.attach(first)
        session.open("reader")
        session.detach()
        assertEquals(ReaderSystemBarsSession.State(3, 1, 0), first.state)
        val second = Window(ReaderSystemBarsSession.State(2, 0, 2))
        session.attach(second)
        assertEquals(2, second.state.visibleTypes)
        session.clear()
        assertEquals(ReaderSystemBarsSession.State(2, 0, 2), second.state)
    }

    @Test fun closingWhileDetachedDoesNotHideBarsOnReattach() {
        val session = ReaderSystemBarsSession()
        session.attach(Window())
        session.open("reader")
        session.detach()
        session.close("reader")
        val next = Window()
        session.attach(next)
        assertEquals(ReaderSystemBarsSession.State(3, 1, 0), next.state)
    }

    private class OrientationWindow(orientation: Int = -1) : ReaderOrientationSession.Window {
        var writes = 0
        override var requestedOrientation = orientation
            set(value) {
                writes++
                field = value
            }
    }

    @Test fun readerOrientationRestoresTheOriginalRequestWithoutRedundantWrites() {
        val session = ReaderOrientationSession()
        val window = OrientationWindow(8)
        session.attach(window)
        session.open("reader", 8)
        assertEquals(0, window.writes)
        session.open("reader", 1)
        session.open("reader", 1)
        assertEquals(1, window.requestedOrientation)
        assertEquals(1, window.writes)
        session.open("reader", -1)
        assertEquals(-1, window.requestedOrientation)
        session.close("reader")
        assertEquals(8, window.requestedOrientation)
        assertEquals(3, window.writes)
    }

    @Test fun aDepartingReaderCannotReleaseTheComicOrientation() {
        val session = ReaderOrientationSession()
        val window = OrientationWindow()
        session.attach(window)
        session.open("reader", 1)
        session.open("comic", 0)
        session.close("reader")
        assertEquals(0, window.requestedOrientation)
        session.close("comic")
        assertEquals(-1, window.requestedOrientation)
    }

    @Test fun closingDoesNotOverrideAnotherPageOrientation() {
        val session = ReaderOrientationSession()
        val window = OrientationWindow()
        session.attach(window)
        session.open("reader", 1)
        window.requestedOrientation = 0
        session.close("reader")
        assertEquals(0, window.requestedOrientation)
    }

    @Test fun reattachingReplaysReaderOrientationAndRestoresEachWindow() {
        val session = ReaderOrientationSession()
        val first = OrientationWindow()
        session.attach(first)
        session.open("comic", 1)
        session.detach()
        assertEquals(-1, first.requestedOrientation)
        val second = OrientationWindow(4)
        session.attach(second)
        assertEquals(1, second.requestedOrientation)
        session.clear()
        assertEquals(4, second.requestedOrientation)
        session.attach(first)
        assertEquals(-1, first.requestedOrientation)
    }
}
