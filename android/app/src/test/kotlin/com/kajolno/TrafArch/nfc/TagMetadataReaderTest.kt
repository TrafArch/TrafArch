package com.kajolno.TrafArch.nfc

import android.nfc.Tag
import android.nfc.tech.TagTechnology
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

class TagMetadataReaderTest {
    private class Technology(private val connectResult: () -> Boolean) : TagTechnology {
        val events = mutableListOf<String>()
        private var connected = false

        override fun getTag(): Tag = error("No Android tag needed")
        override fun connect() {
            events.add("connect")
            connected = connectResult()
        }
        override fun isConnected(): Boolean {
            events.add("check")
            return connected
        }
        override fun close() {
            events.add("close")
            connected = false
        }
    }

    @Test fun returnedButDisconnectedUsesTheSameFailurePathAsAnIoError() {
        val technology = Technology { false }
        assertThrows(IOException::class.java) { technology.connectChecked() }
        // The caller still owns the handle and releases it before any fallback.
        assertEquals(listOf("connect", "check"), technology.events)
    }

    @Test fun connectedInterfacePassesWithoutAnExtraConnectOrClose() {
        val technology = Technology { true }
        assertEquals(true, technology.connectChecked())
        assertEquals(listOf("connect", "check"), technology.events)
    }

    @Test fun lostReusedInterfaceDoesNotReportAnUnattemptedConnect() {
        val technology = Technology { error("Unexpected second connect") }
        assertEquals(false, technology.connectChecked(reuse = true))
        assertEquals(listOf("check"), technology.events)
    }

    @Test fun originalConnectionExceptionIsPreserved() {
        val failure = IOException("synthetic transport failure")
        val technology = Technology { throw failure }
        val thrown = assertThrows(IOException::class.java) { technology.connectChecked() }
        assertSame(failure, thrown)
        assertEquals(listOf("connect"), technology.events)
    }

    @Test fun androidWarningDoesNotIncludeAnExpiredTagsIdentifier() {
        val error = SecurityException("Permission Denial: Tag ( ID: 01 02 03 04 ) is out of date")
        assertEquals("ISO-DEP: SecurityException", nfcWarning("ISO-DEP", error))
    }

    @Test fun felicaSendsOnceAfterTheSessionCheckAndPreservesTheTransportFailure() {
        val technology = Technology { true }
        technology.connect()
        val failure = IOException("synthetic exchange failure")
        val frame = byteArrayOf(2, 1)
        val bridge = FelicaNfcBridge(technology) {
            technology.events.add("exchange")
            assertSame(frame, it)
            throw failure
        }
        assertEquals(true, bridge.isConnected)
        val thrown = assertThrows(IOException::class.java) { bridge.transceive(frame) }
        assertSame(failure, thrown)
        assertEquals(listOf("connect", "check", "exchange"), technology.events)
    }
}
