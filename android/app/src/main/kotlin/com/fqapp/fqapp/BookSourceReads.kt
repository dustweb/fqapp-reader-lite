package com.fqapp.fqapp

import android.os.CancellationSignal
import android.os.Handler
import android.util.Log
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Future
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

private typealias Payload = Map<String, Any?>
private typealias Reply = (Result<Payload?>) -> Unit

/**
 * Pending requests and timeouts live on the platform thread. Never wait for a
 * provider there, even to close a pipe or send a remote cancellation.
 */
internal class BookSourceReads(
    private val main: Handler,
    private val newSignal: () -> CancellationSignal = { CancellationSignal() },
) {
    internal inner class Read(
        private val previousHash: String?,
        private val cached: Payload?,
    ) {
        val signal = newSignal()
        @Volatile private var stream: InputStream? = null

        fun fromProvider(authority: String, load: () -> Payload?): Payload? {
            // Leave a lane for a different provider. Keep a slot for local SAF
            // storage even when two different cloud providers are offline.
            synchronized(active) {
                if (active.count { it == authority } >= 2) return null
                if (authority !in LOCAL && active.count { it !in LOCAL } >= 2) return null
                active.add(authority)
            }
            try {
                signal.throwIfCanceled()
                return load()
            } finally {
                synchronized(active) { active.remove(authority) }
            }
        }

        fun <T> reading(input: InputStream, block: (InputStream) -> T): T {
            stream = input
            try {
                signal.throwIfCanceled()
                return block(input)
            } finally {
                stream = null
            }
        }

        fun cancel() {
            // Mark canceled before checking the stream so a concurrent open
            // either sees the signal or is closed here. A blocked pipe may
            // ignore Thread.interrupt() after open completed.
            runCatching { signal.cancel() }.onFailure { Log.w(TAG, "Could not cancel source", it) }
            runCatching { stream?.close() }.onFailure { Log.w(TAG, "Could not close source", it) }
        }

        fun verifiedPayload(hash: ByteArray, load: () -> Payload): Payload? {
            if (hash.joinToString("") { "%02x".format(it) } == previousHash) return null
            val digest = MessageDigest.getInstance("SHA-256")
            // The late result only saves the second provider read. The first
            // pass always hashes the source as it exists on this open.
            if (cached != null && hash.contentEquals(digest.digest(cached["bytes"] as ByteArray))) {
                return cached
            }
            val payload = load()
            check(hash.contentEquals(digest.digest(payload["bytes"] as ByteArray)))
            return payload
        }
    }

    private inner class Pending(
        val token: String,
        val read: Read,
        val timeout: Long,
        var reply: Reply?,
    ) : Runnable {
        var job: Future<*>? = null

        override fun run() {
            if (pending[token] !== this) return
            if (reply == null) return forget(token)
            main.removeCallbacks(this)
            main.postDelayed(this, 30_000 - timeout)
            finish(Result.success(null))
        }

        fun cancel() {
            main.removeCallbacks(this)
            if (job?.cancel(true) == true) {
                // A cancelled waiter must not keep the handoff slot occupied.
                workers.purge()
                try {
                    cancellations.execute(read::cancel)
                } catch (error: RejectedExecutionException) {
                    // A stalled remote cancellation must not block the main thread.
                    Log.w(TAG, "Source cancellation workers busy", error)
                }
            }
        }

        fun finish(value: Result<Payload?>) {
            val callback = reply
            reply = null
            callback?.invoke(value)
        }
    }

    private val active = mutableListOf<String>()
    // The main thread can open the next book while the last available worker
    // is still returning from post(). Allow one request to wait for that handoff.
    private val workers = ThreadPoolExecutor(3, 3, 30, TimeUnit.SECONDS, ArrayBlockingQueue(1)).apply {
        allowCoreThreadTimeOut(true)
    }
    private val cancellations = ThreadPoolExecutor(0, 3, 30, TimeUnit.SECONDS, SynchronousQueue())
    private val pending = mutableMapOf<String, Pending>()
    // One verified snapshot at most (32 MiB), consumed once on reopening.
    private class Snapshot(val token: String, val hash: String?, val payload: Payload)
    private var late: Snapshot? = null

    fun read(token: String, hash: String?, load: (Read) -> Payload?, reply: Reply) {
        if (token in pending) return reply(Result.success(null))
        val cached = late?.takeIf { it.token == token && it.hash == hash }?.payload
        if (late?.token == token) late = null
        // A previously slow source gets one longer pass to verify the bytes.
        // Both waits fit inside Dart's 16-second deadline.
        val request = Pending(token, Read(hash, cached), if (cached == null) 4500 else 15_000, reply)
        pending[token] = request
        main.postDelayed(request, request.timeout)
        try {
            request.job = workers.submit {
                val value = runCatching { load(request.read) }
                main.post {
                    if (pending[token] !== request) return@post
                    pending.remove(token)
                    main.removeCallbacks(request)
                    if (request.reply != null) {
                        request.finish(value)
                    } else {
                        value.getOrNull()?.let { late = Snapshot(token, hash, it) }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            forget(token)
        }
    }

    fun forget(token: String) {
        if (late?.token == token) late = null
        pending.remove(token)?.let {
            it.cancel()
            it.finish(Result.success(null))
        }
    }

    fun close() {
        pending.values.forEach { it.cancel() }
        pending.clear()
        late = null
        workers.shutdownNow()
        cancellations.shutdown()
    }

    private companion object {
        const val TAG = "BookSourceReads"
        val LOCAL = setOf(
            "com.android.externalstorage.documents",
            "com.android.providers.downloads.documents",
            "com.android.providers.media.documents",
        )
    }
}
