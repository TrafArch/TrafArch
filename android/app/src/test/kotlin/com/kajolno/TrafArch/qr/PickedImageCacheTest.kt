package com.kajolno.TrafArch.qr

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException

class PickedImageCacheTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun nextPickPreservesTheCopyStillBeingDecoded() {
        val dir = File(folder.root, "qr_picked")
        val first = PickedImageCache.reserve(dir).apply { writeText("qr") }
        val second = PickedImageCache.reserve(dir).apply { writeText("face") }
        assertNotEquals(first, second)
        assertTrue(second.name.matches(Regex("""picked_\d+\.img""")))
        assertEquals("qr", first.readText())
        PickedImageCache.deliver(second, current = false) { fail() }
        assertFalse(second.exists())
        assertEquals("qr", first.readText())
    }

    @Test fun firstPickOnlySweepsLeftoverPrivateCopies() {
        val dir = folder.newFolder("qr_picked")
        val orphan = File(dir, "picked_123.img").apply { writeText("interrupted") }
        val unrelated = File(dir, "original.jpg").apply { writeText("keep") }
        val subdirectory = File(dir, "picked_4.img").apply { mkdir() }
        val next = PickedImageCache.reserve(dir)
        assertFalse(orphan.exists())
        assertTrue(unrelated.isFile)
        assertTrue(subdirectory.isDirectory)
        assertTrue(next.isFile)
    }

    @Test fun aCopyFinishingAfterDisposalIsRemovedWithoutASecondReply() {
        val stale = folder.newFile("picked_1.img").apply { writeText("first") }
        val next = folder.newFile("picked_2.img").apply { writeText("second") }
        val replies = mutableListOf<String>()
        PickedImageCache.deliver(stale, current = false) { replies.add(it) }
        assertFalse(stale.exists())
        assertTrue(replies.isEmpty())
        PickedImageCache.deliver(next, current = true) { replies.add(it) }
        assertEquals(listOf(next.absolutePath), replies)
        assertEquals("second", next.readText())
    }

    @Test fun aSourceCloseFailureRemovesTheUndeliveredCopyOnly() {
        val file = File(folder.root, "picked_3.img")
        val sibling = folder.newFile("picked_4.img").apply { writeText("keep") }
        val source = object : ByteArrayInputStream(byteArrayOf(1, 2, 3)) {
            override fun close() = throw IOException("provider close failed")
        }
        val error = assertThrows(IOException::class.java) {
            PickedImageCache.createCopy(file) {
                source.use { input -> PickedImageCache.write(file, input, 3, 3) }
            }
        }
        assertEquals("provider close failed", error.message)
        assertFalse(file.exists())
        assertEquals("keep", sibling.readText())
    }

    @Test fun knownOversizeDoesNotReadOrCreateFile() {
        val file = File(folder.root, "image")
        val input = ByteArrayInputStream(ByteArray(32))
        assertThrows(IOException::class.java) { PickedImageCache.write(file, input, 32, 10) }
        assertEquals(32, input.available())
        assertFalse(file.exists())
    }

    @Test fun unknownOrIncorrectLengthStopsReadingAtLimitAndCleansUp() {
        for (size in listOf(-1L, 1L)) {
            val file = File(folder.root, "image")
            val input = ByteArrayInputStream(ByteArray(1000))
            assertThrows(IOException::class.java) { PickedImageCache.write(file, input, size, 10) }
            assertEquals(989, input.available())
            assertFalse(file.exists())
        }
    }

    @Test fun cancelledCopyStopsBetweenChunksAndDiscardsItsOwnFile() {
        for (limit in listOf(null, 100_000L)) {
            val file = folder.newFile()
            var reads = 0
            val source = object : ByteArrayInputStream(ByteArray(20_000)) {
                override fun read(b: ByteArray, off: Int, len: Int): Int {
                    reads++
                    Thread.currentThread().interrupt()
                    return super.read(b, off, len)
                }
            }
            try {
                assertThrows(InterruptedIOException::class.java) {
                    PickedImageCache.write(file, source, -1L, limit)
                }
            } finally {
                Thread.interrupted()
            }
            assertEquals(1, reads)
            assertFalse(file.exists())
        }
    }

    @Test fun providerThatClearsTheInterruptStillCannotPublishACancelledCopy() {
        val file = folder.newFile()
        var cancelled = false
        val source = object : ByteArrayInputStream(ByteArray(100)) {
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                cancelled = true
                return super.read(b, off, len)
            }
        }
        assertThrows(InterruptedIOException::class.java) {
            PickedImageCache.write(file, source, -1L, null) { cancelled }
        }
        assertFalse(file.exists())
    }

    @Test fun acceptsExactLimitAndUnrestrictedQrSelection() {
        val bytes = ByteArray(100) { it.toByte() }
        for (limit in listOf(100L, null)) {
            val file = File(folder.root, "image")
            PickedImageCache.write(file, bytes.inputStream(), -1, limit)
            assertArrayEquals(bytes, file.readBytes())
        }
    }
}
