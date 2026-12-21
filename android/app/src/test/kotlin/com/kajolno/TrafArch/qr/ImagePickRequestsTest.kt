package com.kajolno.TrafArch.qr

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InterruptedIOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

class ImagePickRequestsTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun deadlineReclaimsAnUndeliveredCopyEvenWithoutARetry() {
        var now = 1L
        val expired = mutableListOf<String>()
        val requests = ImagePickRequests<String>({ now }) { expired.add(it) }
        try {
            val old = requests.begin("held", null)!!
            now += 250_000
            assertEquals(50_000L, requests.remainingMillis(old))
            val path = old.reserve(folder.root)
            val written = CountDownLatch(1)
            requests.copy(old) {
                path.writeText("private")
                written.countDown()
            }
            assertTrue(written.await(5, TimeUnit.SECONDS))
            requests.expireCopy()
            assertTrue(path.exists())
            now += 50_000
            requests.expireCopy()
            assertEquals(listOf("held"), expired)
            awaitRemoval(path)
            assertFalse(requests.finish(old))
            val next = requests.begin("decoder", null)!!
            val kept = next.reserve(folder.root).apply { writeText("keep") }
            assertTrue(requests.finish(next))
            now += 300_000
            requests.expireCopy()
            assertNull(requests.dispose())
            assertEquals("keep", kept.readText())
        } finally {
            requests.dispose()
        }
    }

    @Test fun cancellationBeforeReservationCannotLeaveOrRecreateTheFile() {
        val requests = ImagePickRequests<String>({ 0L }) { fail() }
        val old = requests.begin("old", null)!!
        assertEquals("old", requests.dispose())
        assertThrows(InterruptedIOException::class.java) { old.reserve(folder.root) }
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    private fun awaitRemoval(path: File) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        while (path.exists() && System.nanoTime() < deadline) Thread.sleep(10)
        assertFalse("discard the undelivered copy before close returns", path.exists())
    }

    @Test fun retryReclaimsTheOldCopyWhileTheProviderIsStillClosing() =
        cancelDuringClose(retry = true)

    @Test fun disposalReclaimsTheOldCopyWhileTheProviderIsStillClosing() =
        cancelDuringClose(retry = false)

    private fun cancelDuringClose(retry: Boolean) {
        var elapsed = 0L
        val retired = mutableListOf<String>()
        val requests = ImagePickRequests<String>({ elapsed }) { retired.add(it) }
        val entered = CountDownLatch(1)
        val gate = CountDownLatch(1)
        val exited = CountDownLatch(1)
        val sibling = PickedImageCache.reserve(folder.root).apply { writeText("keep") }
        try {
            val old = requests.begin("old", 10)!!
            lateinit var path: File
            requests.copy(old) {
                try {
                    path = old.reserve(folder.root)
                    PickedImageCache.createCopy(path) {
                        val provider = object : ByteArrayInputStream("data".toByteArray()) {
                            override fun close() {
                                entered.countDown()
                                while (gate.count > 0) {
                                    try {
                                        gate.await()
                                    } catch (_: InterruptedException) {
                                        continue
                                    }
                                }
                            }
                        }
                        provider.use {
                            PickedImageCache.write(path, it, 4, old.limit) { old.cancelled }
                        }
                    }
                } finally {
                    exited.countDown()
                }
            }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertEquals("data", path.readText())
            if (retry) {
                elapsed = 300_000
                assertNotNull(requests.begin("next", 20))
                assertEquals(listOf("old"), retired)
            } else {
                assertEquals("old", requests.dispose())
            }
            awaitRemoval(path)
            assertEquals("keep", sibling.readText())
            assertEquals(1L, exited.count)
            gate.countDown()
            assertTrue(exited.await(5, TimeUnit.SECONDS))
            assertFalse(requests.finish(old))
            if (retry) assertEquals("next", requests.selection()?.reply)
        } finally {
            gate.countDown()
            requests.dispose()
            exited.await(5, TimeUnit.SECONDS)
        }
    }

    @Test fun retryCanCopyEvenWhenThePreviousProviderIgnoresInterrupts() {
        var elapsed = 0L
        val expired = mutableListOf<String>()
        val requests = ImagePickRequests<String>({ elapsed }) { expired.add(it) }
        val entered = CountDownLatch(1)
        val gate = CountDownLatch(1)
        val exited = CountDownLatch(1)
        try {
            val old = requests.begin("qr", null)!!
            assertSame(old, requests.selection())
            requests.copy(old) {
                entered.countDown()
                // Some providers block in read or close, even after cancellation.
                while (true) {
                    try {
                        gate.await()
                        break
                    } catch (_: InterruptedException) {
                        continue
                    }
                }
                exited.countDown()
            }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertNull(requests.selection())
            elapsed = 299_999
            assertNull(requests.begin("too soon", 10))
            elapsed = 300_000
            val retry = requests.begin("face", 123)
            assertNotNull("an expired copy cannot hold the next selection", retry)
            assertEquals(listOf("qr"), expired)
            assertTrue(old.cancelled)
            assertSame(retry, requests.selection())
            assertEquals(123L, retry!!.limit)
            val copied = CountDownLatch(1)
            requests.copy(retry) { copied.countDown() }
            assertTrue(copied.await(5, TimeUnit.SECONDS))
            gate.countDown()
            assertTrue(exited.await(5, TimeUnit.SECONDS))
            assertFalse(requests.finish(old))
            assertTrue(requests.finish(retry))
            assertFalse(requests.finish(retry))
            assertEquals(listOf("qr"), expired)
        } finally {
            gate.countDown()
            requests.dispose()
        }
    }

    @Test fun expiredChooserResultIsConsumedBeforeReusingTheFixedRequestCode() {
        var elapsed = 10L
        val expired = mutableListOf<String>()
        val requests = ImagePickRequests<String>({ elapsed }) { expired.add(it) }
        try {
            val old = requests.begin("qr", null)!!
            elapsed += 300_100
            requests.expireCopy()
            assertTrue(expired.isEmpty())
            assertNull(requests.begin("face", 5))
            assertNull("no copy of an expired selection", requests.selection())
            assertEquals(listOf("qr"), expired)
            val next = requests.begin("retry", 5)!!
            assertFalse(requests.finish(old))
            assertSame(next, requests.selection())
            assertTrue(requests.finish(next))
            assertEquals(1, expired.size)
        } finally {
            requests.dispose()
        }
    }

    @Test fun twoUnresponsiveProvidersCannotQueueFurtherWorkOrSpawnMoreWorkers() {
        var now = 0L
        val requests = ImagePickRequests<String>({ now }) {}
        val gate = CountDownLatch(1)
        try {
            repeat(2) { i ->
                val request = requests.begin("stuck$i", null)!!
                val entered = CountDownLatch(1)
                requests.copy(request) {
                    entered.countDown()
                    while (gate.count > 0) {
                        try {
                            gate.await()
                        } catch (_: InterruptedException) {
                            continue
                        }
                    }
                }
                assertTrue(entered.await(5, TimeUnit.SECONDS))
                now += 300_001
            }
            val next = requests.begin("retry", 12)!!
            assertThrows(RejectedExecutionException::class.java) {
                requests.copy(next) { fail() }
            }
            assertTrue(requests.finish(next))
        } finally {
            gate.countDown()
            requests.dispose()
        }
    }

    @Test fun disposalCancelsOnlyTheCurrentOwnerOnce() {
        val requests = ImagePickRequests<String>({ 0L }) { fail() }
        val current = requests.begin("first", null)!!
        assertEquals("first", requests.dispose())
        assertTrue(current.cancelled)
        assertFalse(requests.finish(current))
        assertNull(requests.dispose())
        assertNull(requests.selection())
    }
}
