package com.kajolno.TrafArch.storage

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.FutureTask
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class DisplayNameQuery(threadName: String) {
    // A provider can ignore interruption, even across Activity replacements.
    // Each channel shares a single worker. The single queue slot permits handoff as a
    // completed worker returns to idle, not a backlog behind a blocked query.
    private val names = ThreadPoolExecutor(
        0, 1, 30, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(1),
        { Thread(it, threadName).apply { isDaemon = true } },
    )
    @Volatile private var queryingName = false

    /** For optional metadata only, after a file has been published. */
    fun read(query: () -> String?): String? {
        if (queryingName || Thread.currentThread().isInterrupted) return null
        val task = FutureTask<String?> {
            queryingName = true
            try {
                query()
            } finally {
                queryingName = false
            }
        }
        return try {
            names.execute(task)
            task.get(500, TimeUnit.MILLISECONDS)?.takeIf(String::isNotBlank)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            null
        } catch (_: Exception) {
            null
        } finally {
            if (task.cancel(true)) names.remove(task)
        }
    }
}
