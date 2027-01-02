package com.kajolno.TrafArch.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class PendingDownloadTest {
    @Test fun interruptedExportDiscardsItsPendingRowWithoutPublishing() {
        var published = false
        var discarded = 0
        try {
            Thread.currentThread().interrupt()
            assertThrows(InterruptedIOException::class.java) {
                commitPendingDownload(
                    publish = {
                        published = true
                        1
                    },
                    discard = { discarded++ }
                )
            }
        } finally {
            Thread.interrupted()
        }
        assertEquals(false, published)
        assertEquals(1, discarded)
    }

    @Test fun ownerDisposalDuringStreamClosePreventsPublication() {
        var cancelled = false
        var discarded = 0
        assertThrows(InterruptedIOException::class.java) {
            commitPendingDownload(
                write = { cancelled = true },
                cancelled = { cancelled },
                publish = { throw AssertionError("published after cancellation") },
                discard = { discarded++ }
            )
        }
        assertEquals(1, discarded)
    }

    @Test fun displayNameFailureAfterPublicationStillReportsTheDownloadDirectory() {
        var discarded = false
        commitPendingDownload(publish = { 1 }, discard = { discarded = true })
        val path = publishedDownloadPath { throw SecurityException("metadata unavailable") }
        assertEquals("Download/", path)
        assertEquals(false, discarded)
    }

    @Test fun blockedNameQueryAfterPublicationDoesNotBlockTheNextExport() {
        val worker = Executors.newSingleThreadExecutor()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        var discarded = false
        try {
            val path = worker.submit<String> {
                commitPendingDownload(publish = { 1 }, discard = { discarded = true })
                publishedDownloadPath {
                    entered.countDown()
                    release.await()
                    "first.json"
                }
            }
            assertTrue(entered.await(3, TimeUnit.SECONDS))
            assertEquals("Download/", path.get(3, TimeUnit.SECONDS))
            assertEquals(false, discarded)
            val retry = worker.submit {
                commitPendingDownload(publish = { 1 }, discard = { discarded = true })
            }
            retry.get(2, TimeUnit.SECONDS)
            assertEquals(false, discarded)
        } finally {
            release.countDown()
            worker.shutdownNow()
        }
    }

    @Test fun reportsTheNameAssignedByAndroidAfterAConflict() {
        assertEquals("Download/log (1).json", publishedDownloadPath { "log (1).json" })
        assertEquals("Download/", publishedDownloadPath { null })
        assertEquals("Download/", publishedDownloadPath { " " })
    }

    @Test fun zeroPublishedRowsDiscardThePendingDownloadAndReportFailure() {
        var discarded = 0
        assertThrows(IOException::class.java) {
            commitPendingDownload(publish = { 0 }, discard = { discarded++ })
        }
        assertEquals(1, discarded)
    }

    @Test fun onePublishedRowKeepsTheDownload() {
        var published = 0
        commitPendingDownload(
            publish = { ++published },
            discard = { throw AssertionError("Published download was discarded") }
        )
        assertEquals(1, published)
    }

    @Test fun failedCleanupDoesNotHideTheWriteError() {
        val failure = IOException("write failed")
        var discarded = 0
        val reported = assertThrows(IOException::class.java) {
            commitPendingDownload(
                write = { throw failure },
                publish = { throw AssertionError("published after a failed write") },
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
