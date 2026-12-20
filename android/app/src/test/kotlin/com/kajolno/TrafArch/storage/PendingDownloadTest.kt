package com.kajolno.TrafArch.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException

class PendingDownloadTest {
    @Test fun displayNameFailureAfterPublicationStillReportsTheDownloadDirectory() {
        var discarded = false
        commitPendingDownload(writeAndPublish = { 1 }, discard = { discarded = true })
        val path = publishedDownloadPath { throw SecurityException("metadata unavailable") }
        assertEquals("Download/", path)
        assertEquals(false, discarded)
    }

    @Test fun reportsTheNameAssignedByAndroidAfterAConflict() {
        assertEquals("Download/log (1).json", publishedDownloadPath { "log (1).json" })
        assertEquals("Download/", publishedDownloadPath { null })
        assertEquals("Download/", publishedDownloadPath { " " })
    }

    @Test fun zeroPublishedRowsDiscardThePendingDownloadAndReportFailure() {
        var discarded = 0
        assertThrows(IOException::class.java) {
            commitPendingDownload(writeAndPublish = { 0 }, discard = { discarded++ })
        }
        assertEquals(1, discarded)
    }

    @Test fun onePublishedRowKeepsTheDownload() {
        var published = 0
        commitPendingDownload(
            writeAndPublish = { ++published },
            discard = { throw AssertionError("Published download was discarded") }
        )
        assertEquals(1, published)
    }

    @Test fun failedCleanupDoesNotHideTheWriteError() {
        val failure = IOException("write failed")
        var discarded = 0
        val reported = assertThrows(IOException::class.java) {
            commitPendingDownload(
                writeAndPublish = { throw failure },
                discard = {
                    discarded++
                    throw IOException("cleanup failed")
                }
            )
        }
        assertSame(failure, reported)
        assertEquals(1, discarded)
    }
}
