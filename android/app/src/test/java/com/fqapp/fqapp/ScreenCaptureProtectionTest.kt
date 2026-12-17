package com.fqapp.fqapp

import android.content.SharedPreferences
import android.view.Window
import android.view.WindowManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.doThrow
import org.mockito.Mockito.never
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when`

class ScreenCaptureProtectionTest {
    private val window = mock(Window::class.java)
    private val preferences = mock(SharedPreferences::class.java)
    private val editor = mock(SharedPreferences.Editor::class.java)
    private val result = mock(MethodChannel.Result::class.java)

    private fun prepareWrite(enabled: Boolean, saved: Boolean = true) {
        `when`(preferences.edit()).thenReturn(editor)
        `when`(editor.putBoolean(ScreenCaptureProtection.ENABLED_KEY, enabled))
            .thenReturn(editor)
        `when`(editor.commit()).thenReturn(saved)
    }

    @Test
    fun setEnabledPersistsAndAppliesTheSecureWindowFlag() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(false)
        prepareWrite(enabled = true)

        ScreenCaptureProtection.handleCall(
            MethodCall("setEnabled", true),
            result,
            window,
            preferences,
        )

        verify(window).addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        verify(editor).putBoolean(ScreenCaptureProtection.ENABLED_KEY, true)
        verify(editor).commit()
        verify(result).success(true)
    }

    @Test
    fun disablingClearsOnlyTheSecureWindowFlag() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(true)
        prepareWrite(enabled = false)

        ScreenCaptureProtection.handleCall(
            MethodCall("setEnabled", false),
            result,
            window,
            preferences,
        )

        verify(window).clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        verify(result).success(true)
    }

    @Test
    fun activityCreationRestoresThePersistedPolicy() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(true, false)

        ScreenCaptureProtection.applyPersisted(window, preferences)
        ScreenCaptureProtection.applyPersisted(window, preferences)

        verify(window).addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        verify(window).clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Test
    fun missingPreferenceDefaultsToDisabled() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(false)

        ScreenCaptureProtection.applyPersisted(window, preferences)

        verify(window).clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Test
    fun failedPreferenceWriteDoesNotChangeTheWindowPolicy() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(false)
        prepareWrite(enabled = true, saved = false)

        ScreenCaptureProtection.handleCall(
            MethodCall("setEnabled", true),
            result,
            window,
            preferences,
        )

        verify(window, never()).addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        verify(result).error(
            "PERSIST_FAILED",
            "Unable to save capture preference",
            null,
        )
    }

    @Test
    fun getEnabledReturnsTheSavedValueAndInvalidArgumentsAreRejected() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(true)

        ScreenCaptureProtection.handleCall(
            MethodCall("getEnabled", null),
            result,
            window,
            preferences,
        )
        ScreenCaptureProtection.handleCall(
            MethodCall("setEnabled", "true"),
            result,
            window,
            preferences,
        )

        verify(result).success(true)
        verify(result).error("BAD_ARGUMENT", "Expected a boolean", null)
    }

    @Test
    fun failedWindowUpdateRestoresThePreviousPreference() {
        `when`(preferences.getBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(false)
        prepareWrite(enabled = true)
        `when`(editor.putBoolean(ScreenCaptureProtection.ENABLED_KEY, false))
            .thenReturn(editor)
        `when`(editor.commit()).thenReturn(true, true)
        doThrow(IllegalStateException("window unavailable"))
            .`when`(window)
            .addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        ScreenCaptureProtection.handleCall(
            MethodCall("setEnabled", true),
            result,
            window,
            preferences,
        )

        verify(editor).putBoolean(ScreenCaptureProtection.ENABLED_KEY, true)
        verify(editor).putBoolean(ScreenCaptureProtection.ENABLED_KEY, false)
        verify(result).error(
            "APPLY_FAILED",
            "Unable to update window capture policy",
            "window unavailable",
        )
    }
}
