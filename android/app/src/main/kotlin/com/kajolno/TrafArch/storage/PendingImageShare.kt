package com.kajolno.TrafArch.storage

import java.io.File
import java.util.concurrent.CompletableFuture

/** Each request owns its private PNG until the system chooser opens. */
internal class PendingImageShare {
    private val opened = CompletableFuture<Boolean>()

    // The worker may finish writing after disposal. Cleanup also has to run
    // when the UI callback never runs and the document executor has shut down.
    fun prepared(file: File) {
        opened.thenAcceptAsync { delivered -> if (!delivered) file.delete() }
    }

    // Launch and disposal are serialized on the main thread.
    fun launch(start: () -> Unit) {
        if (opened.isDone) return
        var success = false
        try {
            start()
            success = true
        } finally {
            opened.complete(success)
        }
    }

    fun cancel() {
        opened.complete(false)
    }
}
