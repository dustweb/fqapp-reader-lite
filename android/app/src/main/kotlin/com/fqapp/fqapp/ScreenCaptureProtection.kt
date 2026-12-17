package com.fqapp.fqapp

import android.content.SharedPreferences
import android.view.Window
import android.view.WindowManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Owns the Android window capture flag and its persisted user preference. */
internal object ScreenCaptureProtection {
    const val CHANNEL_NAME = "fqapp/screen_capture"
    const val PREFERENCES_NAME = "fqapp_screen_capture"
    const val ENABLED_KEY = "enabled"

    fun applyPersisted(window: Window, preferences: SharedPreferences) {
        val enabled = runCatching { preferences.getBoolean(ENABLED_KEY, false) }
            .getOrDefault(false)
        apply(window, enabled)
    }

    private fun apply(window: Window, enabled: Boolean) {
        if (enabled) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    fun handleCall(
        call: MethodCall,
        result: MethodChannel.Result,
        window: Window,
        preferences: SharedPreferences,
    ) {
        when (call.method) {
            "getEnabled" -> {
                val enabled = runCatching {
                    preferences.getBoolean(ENABLED_KEY, false)
                }.getOrElse {
                    result.error("PREFERENCE_READ_FAILED", "Unable to read capture preference", it.message)
                    return
                }
                result.success(enabled)
            }
            "setEnabled" -> {
                val enabled = call.arguments as? Boolean
                if (enabled == null) {
                    result.error("BAD_ARGUMENT", "Expected a boolean", null)
                    return
                }

                val previous = runCatching {
                    preferences.getBoolean(ENABLED_KEY, false)
                }.getOrElse {
                    result.error("PREFERENCE_READ_FAILED", "Unable to read capture preference", it.message)
                    return
                }
                val persisted = runCatching {
                    preferences.edit().putBoolean(ENABLED_KEY, enabled).commit()
                }.getOrDefault(false)
                if (!persisted) {
                    result.error("PERSIST_FAILED", "Unable to save capture preference", null)
                    return
                }

                try {
                    apply(window, enabled)
                    result.success(true)
                } catch (error: RuntimeException) {
                    runCatching {
                        preferences.edit().putBoolean(ENABLED_KEY, previous).commit()
                    }
                    result.error("APPLY_FAILED", "Unable to update window capture policy", error.message)
                }
            }
            else -> result.notImplemented()
        }
    }
}
