package com.kajolno.TrafArch.storage

import java.io.File
import java.io.InterruptedIOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Each request owns its private PNG until the system chooser opens. */
internal class PendingImageShare(private val id: String? = null, bytes: ByteArray? = null) {
    private val source = AtomicReference(bytes)
    private val claimed = AtomicBoolean()
    private val opened = CompletableFuture<Boolean>()

    // Drop the PNG before asking the provider for a URI, which may block.
    fun takeBytes(): ByteArray =
        source.getAndSet(null) ?: throw InterruptedIOException("分享已取消")

    // The worker may finish writing after disposal. Cleanup also has to run
    // when the UI callback never runs and the document executor has shut down.
    fun prepared(file: File) {
        opened.thenAcceptAsync { delivered -> if (!delivered) file.delete() }
    }

    // Once startActivity begins, even a reentrant cancellation is too late.
    fun launch(start: () -> Unit) {
        if (!claimed.compareAndSet(false, true)) return
        var success = false
        try {
            start()
            success = true
        } finally {
            opened.complete(success)
        }
    }

    fun cancelIfPending(shareId: String?): Boolean =
        !shareId.isNullOrBlank() && shareId == id && cancel()

    fun cancel(): Boolean {
        if (!claimed.compareAndSet(false, true)) return false
        source.set(null)
        opened.complete(false)
        return true
    }
}
