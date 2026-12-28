package com.kajolno.TrafArch.memory

import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

/** Separate from every SQLite file and manifest. noBackupFilesDir is supplied by Application. */
internal class RecoveryFile(directory: () -> File) {
    constructor(directory: File) : this({ directory })

    // Only the serial storage executor accesses the file, including directory lookup.
    private val file by lazy(LazyThreadSafetyMode.NONE) {
        AtomicFile(File(directory(), "memory_recovery.json"))
    }

    fun read(): String? {
        if (!file.baseFile.exists() && !File(file.baseFile.path + ".bak").exists()) return null
        return file.openRead().use {
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = it.read(buffer)
                if (count < 0) break
                require(output.size() + count <= MAX_BYTES) { "Recovery file too large" }
                output.write(buffer, 0, count)
            }
            output.toString("UTF-8")
        }
    }

    fun write(content: String) {
        // Reject oversized input before making another large UTF-8 allocation.
        require(content.length <= MAX_BYTES) { "Recovery state too large" }
        val bytes = content.toByteArray(Charsets.UTF_8)
        require(bytes.size <= MAX_BYTES) { "Recovery state too large" }
        writeRecoveryFile(file.baseFile, bytes.size) {
            val stream = file.startWrite()
            try {
                stream.write(bytes)
                file.finishWrite(stream)
            } catch (error: Exception) {
                file.failWrite(stream)
                throw error
            }
        }
    }

    fun clear() = clearRecoveryFiles(file.baseFile, file::delete)

    companion object { const val MAX_BYTES = 8 * 1024 * 1024 }
}

internal fun writeRecoveryFile(base: File, size: Int, write: () -> Unit) {
    write()
    // finishWrite() may only log a failed rename. The old and new payloads
    // can be the same size. Never call failWrite() on a finished stream.
    if (!base.isFile || base.length() != size.toLong() || hasRecoverySidecar(base)) {
        throw IOException("Recovery file replacement incomplete")
    }
}

internal fun clearRecoveryFiles(base: File, delete: () -> Unit) {
    delete()
    // AtomicFile.delete() discards the result of each underlying deletion.
    if (base.exists() || hasRecoverySidecar(base)) {
        throw IOException("Recovery file cleanup incomplete")
    }
}

private fun hasRecoverySidecar(base: File): Boolean =
    File(base.path + ".bak").exists() || File(base.path + ".new").exists()
