package com.kajolno.TrafArch.qr

import java.io.File
import java.io.IOException
import java.io.InputStream

internal object PickedImageCache {
    class TooLarge : IOException("所选图片超过大小限制")

    inline fun deliver(file: File, current: Boolean, reply: (String) -> Unit) {
        if (current) {
            reply(file.absolutePath)
        } else {
            // Disposal already cancelled the reply, so Dart cannot own this copy.
            try {
                file.delete()
            } catch (_: SecurityException) {
                // Cleanup must not deliver a second result or crash the UI.
            }
        }
    }

    fun write(file: File, input: InputStream, size: Long, limit: Long?) {
        if (limit != null && size > limit) throw TooLarge()
        var completed = false
        try {
            file.outputStream().use { output ->
                if (limit == null) {
                    input.copyTo(output)
                } else {
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    var remaining: Long = limit
                    while (true) {
                        // One extra byte distinguishes an exact fit from an oversized stream.
                        val length = if (remaining < buffer.size) remaining.toInt() + 1 else buffer.size
                        val count = input.read(buffer, 0, length)
                        if (count < 0) break
                        if (count > remaining) throw TooLarge()
                        output.write(buffer, 0, count)
                        remaining -= count
                    }
                }
            }
            completed = true
        } finally {
            if (!completed) file.delete()
        }
    }
}
