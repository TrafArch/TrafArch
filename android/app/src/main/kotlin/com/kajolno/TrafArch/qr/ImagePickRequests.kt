package com.kajolno.TrafArch.qr

import java.util.concurrent.Future
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** All ownership changes run on the main thread, copying runs on the worker. */
internal class ImagePickRequests<T : Any>(
    private val now: () -> Long,
    private val onTimeout: (T) -> Unit,
) {
    class Request<T>(val reply: T, val limit: Long?, val started: Long) {
        var task: Future<*>? = null
        @Volatile var cancelled = false
    }

    private var pending: Request<T>? = null
    // One retry can proceed even if a provider ignores interruption in read()
    // or close(). Never queue new copies behind a stuck provider indefinitely.
    private val io = ThreadPoolExecutor(
        0, 2, 30, TimeUnit.SECONDS, SynchronousQueue<Runnable>(),
        { Thread(it, "TrafArch-QR-image") },
    )

    // Match the Dart picker deadline, using a monotonic clock throughout.
    private fun expired(request: Request<T>) =
        now() - request.started >= TimeUnit.MINUTES.toMillis(5)

    fun begin(reply: T, limit: Long?): Request<T>? {
        pending?.let { previous ->
            // Until Android returns the fixed request code, a late selection
            // cannot be distinguished from a new one. Never reassign it.
            if (previous.task == null || !expired(previous)) return null
            cancel()?.let(onTimeout)
        }
        return Request(reply, limit, now()).also { pending = it }
    }

    fun selection(): Request<T>? {
        val current = pending ?: return null
        if (current.task != null) return null
        if (expired(current)) {
            cancel()?.let(onTimeout)
            return null
        }
        return current
    }

    fun copy(request: Request<T>, operation: () -> Unit) {
        check(request === pending && request.task == null)
        request.task = io.submit { operation() }
    }

    fun finish(request: Request<T>): Boolean {
        if (request !== pending) return false
        pending = null
        return true
    }

    private fun cancel(): T? {
        val current = pending ?: return null
        pending = null
        current.cancelled = true
        current.task?.cancel(true)
        return current.reply
    }

    fun dispose(): T? {
        val reply = cancel()
        io.shutdownNow()
        return reply
    }
}
