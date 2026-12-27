package com.fqapp.fqapp

internal enum class CoverNetwork { ANY, WIFI, OFFLINE }

/** Only the selected book may publish a bitmap. All mutations run on the
 * main thread. The worker checks the generation before starting queued I/O.
 */
internal class CoverBitmapCache<T> {
    class Request(val url: String, val network: CoverNetwork, val attempt: Int = 0) {
        val delayMs: Long get() = when (attempt) {
            1 -> 1_000L
            2 -> 4_000L
            else -> 0L
        }
    }

    private var url: String? = null
    private var network = CoverNetwork.ANY
    private var permanentFailure = false
    @Volatile var pending: Request? = null
        private set
    var value: T? = null
        private set

    // A policy change can invalidate a request, but never an already decoded
    // cover. Progress updates alone must not restart exhausted retries.
    fun select(candidate: String, policy: CoverNetwork = CoverNetwork.ANY): Request? {
        if (candidate == url && policy == network) return null
        if (candidate != url) {
            url = candidate
            value = null
            permanentFailure = false
        }
        network = policy
        pending = if (candidate.isBlank() || policy == CoverNetwork.OFFLINE ||
            value != null || permanentFailure
        ) null else Request(candidate, policy)
        return pending
    }

    fun isCurrent(request: Request) = request === pending

    fun retry(request: Request): Request? {
        if (!isCurrent(request) || request.attempt >= 2) return null
        val next = Request(request.url, request.network, request.attempt + 1)
        pending = next
        return next
    }

    fun accept(request: Request, bitmap: T?, permanent: Boolean = false): Boolean {
        if (!isCurrent(request)) return false
        pending = null
        value = bitmap
        permanentFailure = permanent && bitmap == null
        return true
    }
}
