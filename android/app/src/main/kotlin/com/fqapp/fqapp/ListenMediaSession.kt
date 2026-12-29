package com.fqapp.fqapp

import java.util.UUID

/** Main-thread lifetime of the system controls for one uninterrupted owner. */
internal class ListenMediaSession<T : Any>(
    private val create: (owner: String, isCurrent: () -> Boolean) -> T,
    private val release: (T) -> Unit
) {
    var current: T? = null
        private set
    var owner = ""
        private set
    var buttonId = ""
        private set

    fun update(nextOwner: String): T {
        current?.let { if (owner == nextOwner) return it }
        clear()
        owner = nextOwner
        // A controller can reclaim playback (A -> B -> A). PendingIntents can
        // also outlive the service that created them.
        val id = UUID.randomUUID().toString()
        buttonId = id
        return create(nextOwner) { accepts(id) }.also { current = it }
    }

    fun accepts(id: String?): Boolean = owner.isNotBlank() && buttonId == id

    fun clear() {
        val previous = current
        current = null
        owner = ""
        buttonId = ""
        previous?.let(release)
    }
}
