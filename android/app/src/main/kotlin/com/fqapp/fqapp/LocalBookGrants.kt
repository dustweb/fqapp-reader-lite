package com.fqapp.fqapp

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.util.JsonReader
import android.util.Log
import java.io.File

/**
 * SAF permissions belong to the whole app. A tree may be held by a picker,
 * several imported books and the export directory at the same time.
 * All mutations run on the plugins' I/O threads.
 */
internal class LocalBookGrants(private val context: Context, sdk: Int = Build.VERSION.SDK_INT) {
    private val sources = context.getSharedPreferences("local_book_sources", 0)
    private val resolver = context.contentResolver
    private val picking = mutableMapOf<String, Int>()
    // UriGrantsManagerService silently prunes old grants above the per-package
    // limit. Leave two slots for the current and next export directory.
    private val bookGrantLimit = (if (sdk >= Build.VERSION_CODES.R) 512 else 128) - 2

    fun document(token: String): String? = sources.getString("document:$token", null)

    // The picker proxy is still alive until Outcome.release(). Record new
    // grants BEFORE taking them so a kill during selection/confirmation is safe.
    @Synchronized
    fun beginBatch(uris: Collection<Uri>, onLimit: (Uri) -> Unit = {}): Set<Uri> {
        val candidates = uris.filter { it.scheme == "content" }.toSet()
        val persisted = runCatching { resolver.persistedUriPermissions }.getOrNull() ?: return emptySet()
        val existing = persisted.filter { it.isReadPermission }.map { it.uri }.toSet()
        var remaining = bookGrantLimit - persisted.size
        val fresh = candidates - existing
        val recorded = fresh.isEmpty() || sources.edit().apply {
            fresh.forEach { putBoolean("owned:$it", true) }
        }.commit()
        val batch = candidates.filterTo(mutableSetOf()) { uri ->
            when {
                uri in existing -> true
                remaining <= 0 -> {
                    onLimit(uri)
                    false
                }
                recorded && runCatching { resolver.takePersistableUriPermission(uri, READ) }.isSuccess -> {
                    remaining--
                    true
                }
                else -> false
            }
        }
        for (uri in batch) {
            val key = uri.toString()
            picking[key] = (picking[key] ?: 0) + 1
        }
        // GET_CONTENT and some providers only support this import.
        val failed = fresh - batch
        if (recorded && failed.isNotEmpty()) {
            sources.edit().apply { failed.forEach { remove("owned:$it") } }.apply()
        }
        return batch
    }

    @Synchronized
    fun endBatch(uris: Set<Uri>) {
        if (uris.isEmpty()) return
        for (uri in uris) {
            val key = uri.toString()
            val count = picking[key] ?: continue
            if (count == 1) picking.remove(key) else picking[key] = count - 1
        }
        releaseUnused(uris.map { it.toString() })
    }

    @Synchronized
    fun retain(token: String, uri: Uri, grant: Uri, bookId: String, previousToken: String?): Boolean {
        if (!BOOK_ID.matches(bookId) || grant.toString() !in picking) return false
        return sources.edit()
            .putString("document:$token", uri.toString())
            .putString("grant:$token", grant.toString())
            .putString("book:$token", bookId)
            .putString("install:$token", previousToken.orEmpty())
            .commit()
    }

    @Synchronized
    fun confirm(token: String): Boolean {
        val previous = sources.getString("install:$token", null) ?: return true
        val id = sources.getString("book:$token", null) ?: return false
        if (previous.isNotEmpty() && previous != token && sources.getString("book:$previous", null) == id) {
            if (!release(previous)) return false
        }
        return sources.edit().remove("install:$token").commit()
    }

    @Synchronized
    fun release(token: String): Boolean {
        val grant = sources.getString("grant:$token", null) ?: return false
        val saved = sources.edit()
            .remove("document:$token").remove("grant:$token")
            .remove("book:$token").remove("install:$token")
            .commit()
        if (!saved) return false
        releaseUnused(listOf(grant))
        return true
    }

    @Synchronized
    fun releaseExport(uri: Uri) {
        val key = uri.toString()
        val keepRead = key in picking || sources.all.any { (k, v) -> k.startsWith("grant:") && v == key }
        // Transfer the read grant when export was the first owner.
        if (keepRead && !sources.edit().putBoolean("owned:$key", true).commit()) return
        resolver.releasePersistableUriPermission(uri, if (keepRead) WRITE else READ or WRITE)
    }

    private fun releaseUnused(grants: Collection<String>) {
        if (grants.isEmpty()) return
        val retained = sources.all.filterKeys { it.startsWith("grant:") }.values.toSet()
        val unused = grants.filter { it !in picking && it !in retained && sources.getBoolean("owned:$it", false) }
        if (unused.isEmpty()) return
        val edit = sources.edit()
        // Serialize with an export picker taking WRITE on the same tree. Fetch
        // persisted grants once for the whole batch, leaving failures for retry.
        synchronized(DocumentPickerBridge) {
            val persisted = runCatching {
                resolver.persistedUriPermissions.associateBy { it.uri.toString() }
            }.getOrNull() ?: return
            for (key in unused) {
                runCatching {
                    val grant = persisted[key]
                    if (grant != null && grant.isReadPermission && !grant.isWritePermission) {
                        resolver.releasePersistableUriPermission(grant.uri, READ)
                    }
                    edit.remove("owned:$key")
                }.onFailure { Log.w(TAG, "Could not release unused book permission", it) }
            }
        }
        edit.apply()
    }

    // Only unconfirmed installations need a file lookup, never the whole shelf.
    // The backup is the live copy if Dart was killed between the two renames.
    @Synchronized
    fun recover() {
        val keys = sources.all.keys
        for (key in keys.filter { it.startsWith("install:") }) {
            val token = key.removePrefix("install:")
            val id = sources.getString("book:$token", null) ?: continue
            if (!BOOK_ID.matches(id)) continue
            runCatching {
                val root = File(context.filesDir, "imported_books")
                val live = File(root, id)
                val directory = if (live.exists()) live else File(root, ".$id.bak")
                if (directory.exists() && manifestToken(File(directory, "book.json")) == token) {
                    confirm(token)
                } else {
                    release(token)
                }
            }.onFailure { Log.w(TAG, "Could not check pending book installation", it) }
        }
        releaseUnused(keys.filter { it.startsWith("owned:") }.map { it.removePrefix("owned:") })
    }

    private fun manifestToken(file: File): String? =
        JsonReader(file.bufferedReader()).use { json ->
            json.beginObject()
            while (json.hasNext()) {
                if (json.nextName() == "sourceToken") return json.nextString()
                json.skipValue()
            }
            json.endObject()
            null
        }

    companion object {
        private const val TAG = "LocalBookGrants"
        private const val READ = Intent.FLAG_GRANT_READ_URI_PERMISSION
        private const val WRITE = Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        private val BOOK_ID = Regex("local_[0-9]+_[a-f0-9]+")
        private var instance: LocalBookGrants? = null

        @Synchronized
        fun get(context: Context): LocalBookGrants =
            instance ?: LocalBookGrants(context.applicationContext).also {
                it.recover()
                instance = it
            }
    }
}
