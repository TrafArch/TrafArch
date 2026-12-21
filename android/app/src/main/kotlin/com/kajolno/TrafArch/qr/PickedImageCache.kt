package com.kajolno.TrafArch.qr

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException

internal object PickedImageCache {
    class TooLarge : IOException("所选图片超过大小限制")

    private val privateCopy = Regex("""picked_\d+\.img""")
    private val prepared = mutableSetOf<File>()
    private var nextId = 0L

    @Synchronized
    fun reserve(dir: File): File {
        if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
            throw IOException("无法创建选图缓存目录")
        }
        // Both consumers release their own copy. Only sweep previous-process
        // leftovers before issuing the first path, even across Activity changes.
        if (prepared.add(dir)) {
            dir.listFiles()?.forEach { file ->
                if (privateCopy.matches(file.name) && file.isFile) discard(file)
            }
        }
        nextId = maxOf(nextId, System.currentTimeMillis())
        while (true) {
            val file = File(dir, "picked_${nextId++}.img")
            if (file.createNewFile()) return file
        }
    }

    inline fun createCopy(file: File, copy: () -> Unit): File {
        // The provider can fail on close after all output bytes were written.
        // Only hand off the path once both input handles have closed.
        try {
            copy()
            return file
        } catch (failure: Exception) {
            discard(file)
            throw failure
        }
    }

    fun discard(file: File) {
        try {
            file.delete()
        } catch (_: SecurityException) {
            // Cleanup must not mask the original error or crash the UI.
        }
    }

    inline fun deliver(file: File, current: Boolean, reply: (String) -> Unit) {
        if (current) {
            reply(file.absolutePath)
        } else {
            // Disposal already cancelled the reply, so Dart cannot own this copy.
            discard(file)
        }
    }

    fun write(
        file: File,
        input: InputStream,
        size: Long,
        limit: Long?,
        cancelled: () -> Boolean = { false },
    ) {
        if (limit != null && size > limit) throw TooLarge()
        fun checkActive() {
            if (cancelled() || Thread.currentThread().isInterrupted) {
                throw InterruptedIOException("图片复制已取消")
            }
        }
        var completed = false
        try {
            checkActive()
            file.outputStream().use { output ->
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                var remaining = limit ?: Long.MAX_VALUE
                while (true) {
                    checkActive()
                    // One extra byte distinguishes an exact fit from an oversized stream.
                    val length = if (remaining < buffer.size) remaining.toInt() + 1 else buffer.size
                    val count = input.read(buffer, 0, length)
                    checkActive()
                    if (count < 0) break
                    if (count > remaining) throw TooLarge()
                    output.write(buffer, 0, count)
                    remaining -= count
                }
            }
            completed = true
        } finally {
            if (!completed) discard(file)
        }
    }
}
