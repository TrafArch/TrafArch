package com.kajolno.TrafArch.storage

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

internal fun writeLegacyDownload(
    dir: File,
    fileName: String,
    content: String,
    cancelled: () -> Boolean = { false }
): File {
    ensureExportActive(cancelled)
    if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
        throw IOException("无法创建下载目录")
    }
    val base = fileName.substringBeforeLast('.')
    val suffix = fileName.removePrefix(base)
    val staged = File.createTempFile(".trafarch-", ".part", dir)
    try {
        staged.writeText(content, Charsets.UTF_8)
        ensureExportActive(cancelled)
        var candidate = File(dir, fileName)
        var copy = 1
        // Reserve only after the complete stream is closed. Replace our own
        // empty reservation in the same directory, never a previous export.
        while (!candidate.createNewFile()) {
            ensureExportActive(cancelled)
            candidate = File(dir, "$base (${copy++})$suffix")
        }
        try {
            ensureExportActive(cancelled)
            Files.move(staged.toPath(), candidate.toPath(), StandardCopyOption.REPLACE_EXISTING)
            return candidate
        } catch (failure: Exception) {
            candidate.delete()
            throw failure
        }
    } catch (failure: Exception) {
        staged.delete()
        throw failure
    }
}
