package com.kajolno.TrafArch.qr

import java.io.File
import java.io.InterruptedIOException
import java.util.concurrent.CompletableFuture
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
            private set
        @Volatile private var reserved: File? = null

        fun reserve(dir: File): File {
            val path = PickedImageCache.reserve(dir)
            reserved = path
            // Cancellation may have already run before the worker got here.
            if (cancelled) {
                PickedImageCache.discard(path)
                throw InterruptedIOException("图片复制已取消")
            }
            return path
        }

        fun cancel() {
            cancelled = true
            task?.cancel(true)
            // Neither the UI nor a pool blocked inside provider code should
            // perform this cleanup. Each request owns a unique private path.
            reserved?.let { file ->
                CompletableFuture.runAsync { PickedImageCache.discard(file) }
            }
        }
    }

    private var pending: Request<T>? = null
    // One retry can proceed even if a provider ignores interruption in read()
    // or close(). Never queue new copies behind a stuck provider indefinitely.
    private val io = ThreadPoolExecutor(
        0, 2, 30, TimeUnit.SECONDS, SynchronousQueue<Runnable>(),
        { Thread(it, "TrafArch-QR-image") },
    )

    // Match the Dart picker deadline, using a monotonic clock throughout.
    fun remainingMillis(request: Request<T>) =
        (TimeUnit.MINUTES.toMillis(5) - (now() - request.started)).coerceAtLeast(0)

    private fun expired(request: Request<T>) = remainingMillis(request) == 0L

    fun expireCopy() {
        val current = pending ?: return
        if (current.task != null && expired(current)) cancel()?.let(onTimeout)
    }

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
        current.cancel()
        return current.reply
    }

    fun dispose(): T? {
        val reply = cancel()
        io.shutdownNow()
        return reply
    }
}
