package com.kajolno.TrafArch.storage

import java.io.IOException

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

internal inline fun commitPendingDownload(writeAndPublish: () -> Int, discard: () -> Unit) {
    try {
        if (writeAndPublish() <= 0) {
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
