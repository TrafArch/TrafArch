package com.kajolno.TrafArch.storage

import java.io.File
import java.io.IOException

internal fun writeLegacyDownload(dir: File, fileName: String, content: String): File {
    if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
        throw IOException("无法创建下载目录")
    }
    val base = fileName.substringBeforeLast('.')
    val suffix = fileName.removePrefix(base)
    var candidate = File(dir, fileName)
    var copy = 1
    // Reserve the name before writing, including against other download writers.
    while (!candidate.createNewFile()) {
        candidate = File(dir, "$base (${copy++})$suffix")
    }
    try {
        candidate.writeText(content, Charsets.UTF_8)
    } catch (failure: IOException) {
        candidate.delete()
        throw failure
    }
    return candidate
}
