package com.kajolno.TrafArch.storage

import java.io.File
import java.io.InterruptedIOException
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PendingImageShareTest {
    @get:Rule val folder = TemporaryFolder()

    private fun image(name: String) = folder.newFile(name).apply { writeText(name) }

    private fun awaitRemoval(file: File) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        while (file.exists() && System.nanoTime() < deadline) Thread.sleep(10)
        assertFalse("Undelivered PNG must be removed", file.exists())
    }

    @Test fun failedLaunchOnlyRemovesItsOwnImageAndPreservesTheError() {
        val old = image("old.png")
        val file = image("failed.png")
        val share = PendingImageShare()
        share.prepared(file)
        val failure = IllegalStateException("chooser unavailable")
        val reported = assertThrows(IllegalStateException::class.java) {
            share.launch { throw failure }
        }
        val retry = image("retry.png")
        assertSame(failure, reported)
        awaitRemoval(file)
        assertEquals("old.png", old.readText())
        assertEquals("retry.png", retry.readText())
    }

    @Test fun disposalReclaimsEarlierAndLaterCopiesWithoutWaitingForTheUi() {
        for (cancelFirst in listOf(true, false)) {
            val share = PendingImageShare()
            if (cancelFirst) share.cancel()
            val file = image("cancelled-$cancelFirst.png")
            share.prepared(file)
            if (!cancelFirst) share.cancel()
            awaitRemoval(file)
            share.launch { fail("A cancelled chooser cannot open") }
        }
    }

    @Test fun openedChooserRetainsTheImageForDeferredReads() {
        val file = image("sent.png")
        val share = PendingImageShare()
        share.prepared(file)
        var launches = 0
        share.launch { launches++ }
        share.cancel()
        assertEquals(1, launches)
        assertEquals("sent.png", file.readText())
    }

    @Test fun startingTheChooserAlreadyClaimsTheShareBeforeTheSystemCallReturns() {
        val share = PendingImageShare("owner")
        var launches = 0
        share.launch {
            launches++
            assertFalse(share.cancelIfPending("owner"))
            share.launch { launches++ }
        }
        assertEquals(1, launches)
        assertFalse(share.cancelIfPending("owner"))
    }

    @Test fun exactCancellationReleasesQueuedBytesAndCannotClaimAnotherAttempt() {
        val old = PendingImageShare("A", byteArrayOf(1))
        val retry = PendingImageShare("B", byteArrayOf(2))
        for (invalid in listOf(null, "", " ", "a", " A", "A ", "B")) {
            assertFalse(old.cancelIfPending(invalid))
        }
        assertTrue(old.cancelIfPending("A"))
        assertFalse(old.cancelIfPending("A"))
        assertThrows(InterruptedIOException::class.java) { old.takeBytes() }
        old.launch { fail("A late worker cannot open a cancelled chooser") }
        assertFalse(retry.cancelIfPending("A"))
        assertEquals(listOf<Byte>(2), retry.takeBytes().toList())
        assertThrows(InterruptedIOException::class.java) { retry.takeBytes() }
    }

    @Test fun legacyAndBlankIdsCannotCancelAnyShare() {
        for (id in listOf(null, "", "  ")) {
            val share = PendingImageShare(id)
            assertFalse(share.cancelIfPending(id))
            assertFalse(share.cancelIfPending("x"))
            var opened = false
            share.launch { opened = true }
            assertTrue(opened)
        }
    }

    @Test fun returningAfterTheWorkerTookBytesStillDiscardsItsLateCopy() {
        val share = PendingImageShare("old", byteArrayOf(1))
        val bytes = share.takeBytes()
        assertTrue(share.cancelIfPending("old"))
        val file = folder.newFile("late.png").apply { writeBytes(bytes) }
        share.prepared(file)
        awaitRemoval(file)
        share.launch { fail("Late delivery after close") }
    }
}
