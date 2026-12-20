package com.kajolno.TrafArch.storage

import java.io.IOException
import java.io.InterruptedIOException

// MediaStore may rename a duplicate. Once published, a metadata error cannot
// undo the export and the requested name need not be the actual name.
internal inline fun publishedDownloadPath(readName: () -> String?): String {
    val name = try {
        readName()?.takeIf { it.isNotBlank() }
    } catch (_: Exception) {
        null
    }
    return "Download/${name.orEmpty()}"
}

internal inline fun ensureExportActive(cancelled: () -> Boolean) {
    if (cancelled() || Thread.currentThread().isInterrupted) {
        throw InterruptedIOException("页面已关闭，导出已取消")
    }
}

internal inline fun commitPendingDownload(
    write: () -> Unit = {},
    cancelled: () -> Boolean = { false },
    publish: () -> Int,
    discard: () -> Unit
) {
    try {
        ensureExportActive(cancelled)
        write()
        // Stream I/O can complete normally even after shutdownNow(), or
        // clear the interrupt itself. Check the owner again before visibility.
        ensureExportActive(cancelled)
        if (publish() <= 0) {
            throw IOException("下载文件未能发布，请重试")
        }
    } catch (error: Exception) {
        try {
            discard()
        } catch (cleanup: Exception) {
            error.addSuppressed(cleanup)
        }
        throw error
    }
}
