package com.kajolno.TrafArch.storage

import java.io.File
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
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
}
