package com.kajolno.TrafArch.storage

import java.io.IOException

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
