package com.fqapp.fqapp

/** Main-thread bookkeeping for utterances still owned by the Android engine. */
internal class TtsUtteranceQueue {
    private val live = linkedSetOf<String>()

    // Some engines skip onStart. Never report a completed sentence on timeout.
    val currentId: String? get() = live.firstOrNull()

    fun enqueue(id: String, append: Boolean) {
        if (!append) clear()
        live.add(id)
    }

    fun accept(id: String, type: String): Boolean {
        if (id !in live) return false
        // onDone may be missing. Once a later sentence plays, a delayed
        // callback or watchdog must never point back at the previous one.
        if (type == "start" || type == "done") {
            while (live.first() != id) live.remove(live.first())
        }
        when (type) {
            "done", "error", "engine_stopped", "interrupted" -> live.remove(id)
        }
        return true
    }

    fun clear() {
        live.clear()
    }
}
