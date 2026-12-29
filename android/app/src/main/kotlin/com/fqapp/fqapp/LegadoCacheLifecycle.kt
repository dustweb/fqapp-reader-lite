package com.fqapp.fqapp

/** Coordinates the real service lease separately from the paused notification. */
internal class LegadoCacheLifecycle(private val host: Host) {
    interface Host {
        fun start()
        fun stop()
        fun showPaused()
        fun removePaused()
        fun render(immediate: Boolean)
    }

    private var running = false
    private var foreground = false
    var starting = false
        private set

    fun update(hasRunningWork: Boolean, changed: Boolean) {
        if (hasRunningWork && !running) host.removePaused()
        running = hasRunningWork
        if (!running) {
            foreground = false
            host.stop()
            host.showPaused()
        } else {
            if (foreground) {
                host.render(changed)
            } else if (!starting) {
                // Keep this flag through pause/clear: an accepted Android START
                // still needs its startForeground acknowledgement when delivered.
                starting = true
                host.start()
            }
        }
    }

    /** Called after satisfying Android's startForeground contract, even if stale. */
    fun started(): Boolean {
        starting = false
        foreground = running
        return running
    }

    fun clear() {
        running = false
        foreground = false
        host.stop()
        host.removePaused()
    }

    fun startFailed() {
        starting = false
        clear()
    }
}
