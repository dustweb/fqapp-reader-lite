package com.fqapp.fqapp

import java.util.UUID

internal data class LegadoCacheProgress(
    val session: String,
    val title: String,
    val running: Int,
    val paused: Int,
    val completed: Int,
    val total: Int,
) {
    val books get() = running + paused
    val percent get() = if (total == 0) 0 else (completed * 100L / total).toInt()
    val toggle get() = if (running > 0) "pause" else "resume"

    companion object {
        fun parse(arguments: Any?): LegadoCacheProgress? {
            val data = arguments as? Map<*, *> ?: return null
            val session = (data["session"] as? String)?.takeIf { it.isNotBlank() } ?: return null
            val title = (data["title"] as? String).orEmpty().trim().take(128)
            val running = data["running"] as? Int ?: return null
            val paused = data["paused"] as? Int ?: return null
            val total = data["total"] as? Int ?: return null
            val completed = data["completed"] as? Int ?: return null
            if (running < 0 || paused < 0 || running + paused <= 0 || total < 0) return null
            return LegadoCacheProgress(session, title, running, paused, completed.coerceIn(0, total), total)
        }
    }
}

/**
 * PendingIntents may outlive the notification. Invalidate old buttons when
 * tasks change or the user pauses/resumes, but not on every chapter update.
 */
internal class LegadoCacheControls {
    var progress: LegadoCacheProgress? = null
        private set
    var buttonId: String = ""
        private set

    fun update(next: LegadoCacheProgress): Boolean {
        val previous = progress
        val changed = previous == null || previous.session != next.session ||
            previous.toggle != next.toggle || previous.books != next.books
        progress = next
        if (changed) buttonId = UUID.randomUUID().toString()
        return changed
    }

    fun accepts(action: String?, id: String?): Boolean {
        val current = progress ?: return false
        return buttonId == id && (action == current.toggle || action == "cancel")
    }

    fun clear() {
        progress = null
        buttonId = ""
    }
}
