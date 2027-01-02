package com.kajolno.TrafArch.storage

import java.io.ByteArrayOutputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CodingErrorAction
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.FutureTask
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class ArchiveDocumentTooLarge : IOException("文件合计不得大于 32 MiB，请分次操作。")

/** Bounded, strict UTF-8 transfer; never silently repairs malformed evidence. */
internal object ArchiveDocumentIo {
    const val MAX_BYTES = 32 * 1024 * 1024

    private const val UNKNOWN_NAME = "所选文件（系统未提供文件名）"
    // A provider can ignore interruption, even across Activity replacements.
    // Share one worker process-wide. The single queue slot permits handoff as a
    // completed worker returns to idle, not a backlog behind a blocked query.
    private val names = ThreadPoolExecutor(
        0, 1, 30, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(1),
        { Thread(it, "TrafArch-archive-name").apply { isDaemon = true } },
    )
    @Volatile private var queryingName = false

    /** Called on the document worker only after the transfer has succeeded. */
    fun displayName(query: () -> String?): String {
        if (queryingName || Thread.currentThread().isInterrupted) return UNKNOWN_NAME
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
            task.get(500, TimeUnit.MILLISECONDS)?.takeIf(String::isNotBlank) ?: UNKNOWN_NAME
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            UNKNOWN_NAME
        } catch (_: Exception) {
            UNKNOWN_NAME
        } finally {
            if (task.cancel(true)) names.remove(task)
        }
    }

    fun validateFileName(name: String) = validateName(name, "JSON")

    fun validatePngFileName(name: String) = validateName(name, "PNG")

    private fun validateName(name: String, format: String): String {
        require(name.length <= 240 && name.endsWith(".$format", ignoreCase = true) &&
            name.none { it.code < 32 || it in "\\/:*?\"<>|" }) { "需要有效的 $format 文件名" }
        return name
    }

    fun readUtf8(input: InputStream, maxBytes: Int = MAX_BYTES, cancelled: () -> Boolean = { false }): String {
        val bytes = readBytes(input, maxBytes, cancelled)
        return Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes)).toString()
    }

    fun readBytes(input: InputStream, maxBytes: Int, cancelled: () -> Boolean): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (true) {
            checkCancelled(cancelled)
            val count = input.read(buffer)
            if (count < 0) break
            if (count > maxBytes - output.size()) throw ArchiveDocumentTooLarge()
            output.write(buffer, 0, count)
        }
        checkCancelled(cancelled)
        return output.toByteArray()
    }

    fun encodeUtf8(content: String): ByteArray {
        if (content.length > MAX_BYTES) throw ArchiveDocumentTooLarge()
        val buffer = Charsets.UTF_8.newEncoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .encode(CharBuffer.wrap(content))
        if (buffer.remaining() > MAX_BYTES) throw ArchiveDocumentTooLarge()
        return ByteArray(buffer.remaining()).also { buffer.get(it) }
    }

    fun writeNewDocument(output: OutputStream, size: Long, content: ByteArray, cancelled: () -> Boolean) {
        if (size != 0L) throw IOException("请使用新文件名，或选择可确认文件为空的保存位置。")
        try {
            writeUtf8(output, content, cancelled)
        } catch (failure: Exception) {
            if (output is FileOutputStream) rollbackPartialWrite(output, content.size, failure)
            throw failure
        }
    }

    // SAF's AutoCloseOutputStream is a FileOutputStream. Only use the descriptor
    // verified empty above. Reopening a URI could truncate a different document.
    private fun rollbackPartialWrite(output: FileOutputStream, limit: Int, failure: Exception) {
        // An interrupted FileChannel operation would close the descriptor before
        // we can truncate it. Preserve shutdownNow's interrupt for the caller.
        val interrupted = Thread.interrupted()
        try {
            val channel = output.channel
            val written = channel.position()
            if (written in 1L..limit.toLong() && channel.size() == written) {
                channel.truncate(0L)
            }
        } catch (cleanup: Exception) {
            // Some providers cannot seek. Keep the original write failure.
            if (cleanup !== failure) failure.addSuppressed(cleanup)
        } finally {
            if (interrupted) Thread.currentThread().interrupt()
        }
    }

    fun writeUtf8(output: OutputStream, content: ByteArray, cancelled: () -> Boolean) {
        var offset = 0
        while (offset < content.size) {
            checkCancelled(cancelled)
            val count = minOf(16 * 1024, content.size - offset)
            output.write(content, offset, count)
            offset += count
        }
        checkCancelled(cancelled)
        output.flush()
    }

    private fun checkCancelled(cancelled: () -> Boolean) {
        if (cancelled() || Thread.currentThread().isInterrupted) throw InterruptedIOException("文件操作已取消")
    }
}
