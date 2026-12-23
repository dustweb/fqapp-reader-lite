package com.fqapp.fqapp

import android.content.pm.ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
import android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT

class ReaderOrientationSession {
    interface Window {
        var requestedOrientation: Int
        val inverted: Boolean get() = false
        fun watchPortrait(apply: (Int) -> Unit): () -> Unit = {}
    }

    private var window: Window? = null
    private var owner: String? = null
    private var original: Int? = null
    private var requested: Int? = null

    private var automatic = false
    private var focused = true
    private var stopWatching: (() -> Unit)? = null
    private var generation = 0

    fun attach(window: Window, focused: Boolean = true) {
        detach()
        this.window = window
        this.focused = focused
        apply()
        startSensor()
    }

    fun detach() {
        stopSensor()
        restore()
        window = null
    }

    fun onFocusChanged(hasFocus: Boolean) {
        focused = hasFocus
        if (focused) startSensor() else stopSensor()
    }

    fun openAutoPortrait(session: String) {
        if (owner == session && automatic) return
        stopSensor()
        owner = session
        automatic = true
        requested = when (requested) {
            SCREEN_ORIENTATION_PORTRAIT, SCREEN_ORIENTATION_REVERSE_PORTRAIT -> requested
            else -> if (window?.inverted == true) SCREEN_ORIENTATION_REVERSE_PORTRAIT else SCREEN_ORIENTATION_PORTRAIT
        }
        apply()
        startSensor()
    }

    private fun startSensor() {
        val target = window ?: return
        if (!automatic || !focused || stopWatching != null) return
        val token = generation
        stopWatching = target.watchPortrait { orientation ->
            if (token == generation && requested != orientation) {
                requested = orientation
                apply()
            }
        }
    }

    private fun stopSensor() {
        generation++
        stopWatching?.invoke()
        stopWatching = null
    }

    fun open(session: String, orientation: Int) {
        if (!automatic && owner == session && requested == orientation) return
        stopSensor()
        automatic = false
        owner = session
        requested = orientation
        apply()
    }

    fun close(session: String) {
        if (owner == session) clear()
    }

    fun clear() {
        stopSensor()
        automatic = false
        restore()
        owner = null
        requested = null
    }

    private fun apply() {
        val target = window ?: return
        val orientation = requested ?: return
        val current = target.requestedOrientation
        if (original == null) original = current
        if (current != orientation) target.requestedOrientation = orientation
    }

    private fun restore() {
        val saved = original ?: return
        val target = window ?: return
        if (saved != requested && target.requestedOrientation == requested) {
            target.requestedOrientation = saved
        }
        original = null
    }
}
