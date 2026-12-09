package com.kajolno.TrafArch.storage

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LegacyDownloadTest {
    @get:Rule val folder = TemporaryFolder()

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
}
