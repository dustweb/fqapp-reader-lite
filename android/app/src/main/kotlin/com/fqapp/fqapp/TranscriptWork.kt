package com.fqapp.fqapp

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.TreeMap

/** Progress is committed only after a whole window has been decoded. */
internal class TranscriptWork(private val file: File) {
    private val words = TreeMap<Long, String>()
    val completed = mutableSetOf<Int>()

    init {
        if (file.isFile) runCatching {
            val data = JSONObject(file.readText())
            val rows = data.getJSONArray("words")
            for (i in 0 until rows.length()) {
                val row = rows.getJSONArray(i)
                words[row.getLong(0)] = row.getString(1)
            }
            val done = data.getJSONArray("done")
            for (i in 0 until done.length()) completed.add(done.getInt(i))
        }.onFailure {
            words.clear()
            completed.clear()
        }
    }

    fun merge(start: Long, end: Long, segment: JSONArray): String {
        // Replaying an interval replaces that interval, never another chapter.
        if (end > start && segment.length() > 0) words.subMap(start, end).clear()
        for (i in 0 until segment.length()) {
            val row = segment.getJSONArray(i)
            val t = row.getLong(0)
            if (t in start until end) words[t] = row.getString(1)
        }
        val rows = rows()
        val tmp = File(file.path + ".tmp")
        try {
            tmp.writeText(JSONObject().put("done", JSONArray(completed.toList())).put("words", rows).toString())
            check(tmp.renameTo(file))
        } finally {
            tmp.delete()
        }
        return rows.toString()
    }

    private fun rows() = JSONArray().apply {
        for ((time, word) in words) put(JSONArray().put(time).put(word))
    }
    fun snapshot() = rows().toString()
    fun clear() = file.delete()

    companion object {
        const val WINDOW_MS = 20000L
        fun next(anchorMs: Long, count: Int, done: Set<Int>): Int? {
            val first = (anchorMs.coerceAtLeast(0) / WINDOW_MS).coerceAtMost((count - 1).toLong()).toInt()
            return (0 until count).asSequence().map { (it + first) % count }.firstOrNull { it !in done }
        }
    }
}
