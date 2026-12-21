package com.kajolno.TrafArch.storage

import java.io.File
import java.io.InterruptedIOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LegacyDownloadTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun anInterruptedWriterCannotLeaveAnotherPublicCopy() {
        val dir = folder.newFolder("Download")
        val original = File(dir, "scan.json").apply { writeText("原文件") }
        try {
            Thread.currentThread().interrupt()
            assertThrows(InterruptedIOException::class.java) {
                writeLegacyDownload(dir, "scan.json", "已取消")
            }
        } finally {
            Thread.interrupted()
        }
        assertEquals(listOf(original), dir.listFiles()!!.toList())
        assertEquals("原文件", original.readText())
    }

    @Test fun repeatedExportsPreserveExistingFilesIncludingNumberedCopies() {
        val dir = folder.newFolder("Download")
        val first = writeLegacyDownload(dir, "scan.json", "第一张")
        File(dir, "scan (1).json").writeText("原文件")
        val second = writeLegacyDownload(dir, "scan.json", "第二张")
        assertEquals("第一张", first.readText())
        assertEquals("原文件", File(dir, "scan (1).json").readText())
        assertEquals("scan (2).json", second.name)
        assertEquals("第二张", second.readText())
    }

    @Test fun cancellationAfterStagingLeavesNoPartialDocumentOrPlaceholder() {
        val dir = folder.newFolder("Download")
        val original = File(dir, "scan.json").apply { writeText("原文件") }
        var sawCompletedStage = false
        assertThrows(InterruptedIOException::class.java) {
            writeLegacyDownload(dir, "scan.json", "取消的记录", cancelled = {
                val pending = dir.listFiles()!!.singleOrNull { it.name.endsWith(".part") }
                if (pending != null) {
                    assertEquals("取消的记录", pending.readText())
                    assertEquals(false, File(dir, "scan (1).json").exists())
                    sawCompletedStage = true
                }
                sawCompletedStage
            })
        }
        assertEquals(true, sawCompletedStage)
        assertEquals(listOf(original), dir.listFiles()!!.toList())
        assertEquals("原文件", original.readText())
    }
}
