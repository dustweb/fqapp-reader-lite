package com.fqapp.fqapp

class ReaderOrientationSession {
    interface Window {
        var requestedOrientation: Int
    }

    private var window: Window? = null
    private var owner: String? = null
    private var original: Int? = null
    private var requested: Int? = null

    fun attach(window: Window) {
        detach()
        this.window = window
        apply()
    }

    fun detach() {
        restore()
        window = null
    }

    fun open(session: String, orientation: Int) {
        if (owner == session && requested == orientation) return
        owner = session
        requested = orientation
        apply()
    }

    fun close(session: String) {
        if (owner == session) clear()
    }

    fun clear() {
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
