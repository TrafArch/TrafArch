package com.kajolno.TrafArch.storage

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InterruptedIOException
import java.io.OutputStream
import java.nio.charset.CharacterCodingException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ArchiveDocumentIoTest {
    @Test fun usesActualDocumentNameAndNeverGuessesTheExtensionIfUnavailable() {
        for (name in listOf("备份 (1).json", "行旅录.db", "  备份  ")) {
            assertEquals(name, ArchiveDocumentIo.displayName { name })
        }
        val unknown = "所选文件（系统未提供文件名）"
        assertEquals(unknown, ArchiveDocumentIo.displayName { null })
        assertEquals(unknown, ArchiveDocumentIo.displayName { " \t " })
        assertEquals(unknown, ArchiveDocumentIo.displayName { throw IOException("unavailable") })
    }

    @Test fun blockedNameQueryCannotHoldTheDocumentWorkerOrQueueRetries() {
        val documents = Executors.newSingleThreadExecutor()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val exited = CountDownLatch(1)
        val unknown = "所选文件（系统未提供文件名）"
        try {
            val first = documents.submit<String> {
                ArchiveDocumentIo.displayName {
                    entered.countDown()
                    // A provider may stay blocked even after cancellation.
                    while (release.count > 0) {
                        try {
                            release.await()
                        } catch (_: InterruptedException) {
                            continue
                        }
                    }
                    exited.countDown()
                    "旧备份.json"
                }
            }
            assertTrue(entered.await(3, TimeUnit.SECONDS))
            assertEquals(unknown, first.get(3, TimeUnit.SECONDS))
            val retry = documents.submit {
                repeat(8) {
                    assertEquals(unknown, ArchiveDocumentIo.displayName { "不应并发查询.json" })
                }
            }
            retry.get(2, TimeUnit.SECONDS)
            assertEquals(1L, exited.count)
        } finally {
            release.countDown()
            documents.shutdownNow()
            assertTrue(exited.await(3, TimeUnit.SECONDS))
        }
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        var next = ArchiveDocumentIo.displayName { "新备份.json" }
        while (next == unknown && System.nanoTime() < deadline) {
            Thread.yield()
            next = ArchiveDocumentIo.displayName { "新备份.json" }
        }
        assertEquals("新备份.json", next)
    }

    @Test fun disposedWorkerSkipsMetadataAndPreservesItsInterrupt() {
        try {
            Thread.currentThread().interrupt()
            assertEquals("所选文件（系统未提供文件名）", ArchiveDocumentIo.displayName { "迟到.json" })
            assertTrue(Thread.currentThread().isInterrupted)
        } finally {
            Thread.interrupted()
        }
    }

    @Test fun readsUtf8WithoutChangingLeadingZerosOrChinese() {
        val content = "{\"卡号\":\"00123\"}"
        assertEquals(content, ArchiveDocumentIo.readUtf8(ByteArrayInputStream(content.toByteArray(Charsets.UTF_8))))
    }

    @Test fun sizeLimitCountsBytesAndRejectsOneByteOver() {
        assertEquals("1234", ArchiveDocumentIo.readUtf8(ByteArrayInputStream("1234".toByteArray()), maxBytes = 4))
        assertThrows(ArchiveDocumentTooLarge::class.java) {
            ArchiveDocumentIo.readUtf8(ByteArrayInputStream("一二".toByteArray(Charsets.UTF_8)), maxBytes = 5)
        }
    }

    @Test fun malformedUtf8IsNotSilentlyReplaced() {
        assertThrows(CharacterCodingException::class.java) {
            ArchiveDocumentIo.readUtf8(ByteArrayInputStream(byteArrayOf(0xC3.toByte(), 0x28)))
        }
    }

    @Test fun cancelledReadDoesNotReturnPartialContent() {
        assertThrows(InterruptedIOException::class.java) {
            ArchiveDocumentIo.readUtf8(ByteArrayInputStream("{}".toByteArray()), cancelled = { true })
        }
    }

    @Test fun saveNameAllowsOnlyBasenameJson() {
        assertEquals("卡片备份.JSON", ArchiveDocumentIo.validateFileName("卡片备份.JSON"))
        for (name in listOf("../x.json", "a\\b.json", "x.txt", "", "x\u0000.json", "C:x.json")) {
            assertThrows(IllegalArgumentException::class.java) { ArchiveDocumentIo.validateFileName(name) }
        }
    }

    @Test fun imageAndBackupNamesKeepSeparateExtensionsAndTheSameLengthLimit() {
        val png = "图".repeat(236) + ".PnG"
        val json = "档".repeat(235) + ".json"
        assertEquals(png, ArchiveDocumentIo.validatePngFileName(png))
        assertEquals(json, ArchiveDocumentIo.validateFileName(json))
        for (name in listOf("x$png", "x/图.png", json, "a\u0000.png")) {
            val error = assertThrows(IllegalArgumentException::class.java) { ArchiveDocumentIo.validatePngFileName(name) }
            assertEquals("需要有效的 PNG 文件名", error.message)
        }
        for (name in listOf("x$json", png)) {
            val error = assertThrows(IllegalArgumentException::class.java) { ArchiveDocumentIo.validateFileName(name) }
            assertEquals("需要有效的 JSON 文件名", error.message)
        }
    }

    @Test fun nonEmptyOrUnverifiedDestinationCannotBeOverwritten() {
        for (length in listOf(4L, -1L)) {
            val original = "原备份".toByteArray()
            val output = ByteArrayOutputStream().apply { write(original) }
            assertThrows(IOException::class.java) {
                ArchiveDocumentIo.writeNewDocument(output, length, byteArrayOf(9)) { false }
            }
            assertEquals(original.toList(), output.toByteArray().toList())
        }
        val empty = ByteArrayOutputStream()
        ArchiveDocumentIo.writeNewDocument(empty, 0L, byteArrayOf(9)) { false }
        assertEquals(listOf<Byte>(9), empty.toByteArray().toList())
    }

    private fun withNewDocument(block: (File) -> Unit) {
        val file = File.createTempFile("trafarch-export-", ".json")
        try {
            block(file)
        } finally {
            file.delete()
        }
    }

    @Test fun cancelledBackupClearsOwnPartialBytesAndAllowsRetry() = withNewDocument { file ->
        FileOutputStream(file).use { output ->
            assertThrows(InterruptedIOException::class.java) {
                ArchiveDocumentIo.writeNewDocument(output, file.length(), ByteArray(32768)) {
                    file.length() >= 16384L
                }
            }
            assertEquals(0L, file.length())
            ArchiveDocumentIo.writeNewDocument(output, file.length(), "{}".toByteArray()) { false }
        }
        assertEquals("{}", file.readText())
    }

    @Test fun failedSecondWriteDoesNotLeavePrivateBackupData() = withNewDocument { file ->
        val stream = object : FileOutputStream(file) {
            override fun write(bytes: ByteArray, offset: Int, length: Int) {
                if (offset > 0) throw IOException("no space")
                super.write(bytes, offset, length)
            }
        }
        stream.use { output ->
            val failure = assertThrows(IOException::class.java) {
                ArchiveDocumentIo.writeNewDocument(output, 0L, ByteArray(32768)) { false }
            }
            assertEquals("no space", failure.message)
            assertEquals(0L, file.length())
        }
    }

    @Test fun interruptedTransferRollsBackAndKeepsInterruptStatus() = withNewDocument { file ->
        FileOutputStream(file).use { output ->
            try {
                assertThrows(InterruptedIOException::class.java) {
                    ArchiveDocumentIo.writeNewDocument(output, 0L, ByteArray(32768)) {
                        if (file.length() > 0L) Thread.currentThread().interrupt()
                        false
                    }
                }
                assertEquals(true, Thread.currentThread().isInterrupted)
            } finally {
                Thread.interrupted()
            }
        }
        assertEquals(0L, file.length())
    }

    @Test fun neverTruncateIfAnotherWriterAppendedBytes() = withNewDocument { file ->
        FileOutputStream(file).use { output ->
            assertThrows(InterruptedIOException::class.java) {
                ArchiveDocumentIo.writeNewDocument(output, 0L, ByteArray(32768)) {
                    if (file.length() == 0L) return@writeNewDocument false
                    file.appendText("other")
                    true
                }
            }
        }
        assertEquals("other", file.readText().takeLast(5))
    }

    @Test fun rollbackNeverTruncatesAnUnverifiedOrExistingBackup() = withNewDocument { file ->
        file.writeText("previous backup")
        FileOutputStream(file, true).use { output ->
            for (size in listOf(-1L, file.length())) {
                assertThrows(IOException::class.java) {
                    ArchiveDocumentIo.writeNewDocument(output, size, ByteArray(32768)) { true }
                }
                assertEquals("previous backup", file.readText())
            }
        }
    }

    @Test fun writesUtf8WithoutChangingEvidence() {
        val original = "{\"站点\":\"001号站\",\"amount\":null}"
        val output = ByteArrayOutputStream()
        ArchiveDocumentIo.writeUtf8(output, ArchiveDocumentIo.encodeUtf8(original)) { false }
        assertEquals(original, output.toString("UTF-8"))
    }

    @Test fun failedWritePropagatesInsteadOfReportingSuccess() {
        val output = object : OutputStream() {
            override fun write(value: Int) { throw IOException("provider unavailable") }
        }
        assertThrows(IOException::class.java) {
            ArchiveDocumentIo.writeUtf8(output, "{}".toByteArray()) { false }
        }
    }

    @Test fun cancelledWriteStopsBeforeWritingOrFlushing() {
        var flushed = false
        val output = object : ByteArrayOutputStream() {
            override fun flush() { flushed = true }
        }
        assertThrows(InterruptedIOException::class.java) {
            ArchiveDocumentIo.writeUtf8(output, "{}".toByteArray()) { true }
        }
        assertEquals(0, output.size())
        assertEquals(false, flushed)
    }

    @Test fun invalidUtf16CannotBecomeReplacementCharactersInExport() {
        assertThrows(CharacterCodingException::class.java) {
            ArchiveDocumentIo.encodeUtf8("\uD800")
        }
    }

    @Test fun pngFileNameMustUsePngExtensionAndSafeCharacters() {
        assertEquals("TrafArch-2026-Day.png", ArchiveDocumentIo.validatePngFileName("TrafArch-2026-Day.png"))
        for (name in listOf("archive.json", "TrafArch-2026-Day", "a/b.png", "a:b.png")) {
            assertThrows(IllegalArgumentException::class.java) { ArchiveDocumentIo.validatePngFileName(name) }
        }
    }
}
