package com.kajolno.TrafArch.nfc

import android.nfc.NfcAdapter
import io.flutter.plugin.common.EventChannel
import org.junit.Assert.assertEquals
import org.junit.Test

class NfcAdapterStatusStreamTest {
    private class Sink : EventChannel.EventSink {
        val events = mutableListOf<Any?>()
        override fun success(event: Any?) { events.add(event) }
        override fun error(code: String, message: String?, details: Any?) = error(code)
        override fun endOfStream() = Unit
    }

    @Test
    fun resumeGetsOneLiveSnapshotEvenWhenTheStatusDidNotChange() {
        val snapshots = listOf(true, true, false, null, true)
        var reads = 0
        val changes = mutableListOf<Boolean>()
        val stream = NfcAdapterStatusStream({ snapshots[reads++] }, { changes.add(it) })
        for ((index, enabled) in snapshots.withIndex()) {
            assertEquals(enabled, stream.refresh())
            assertEquals(index + 1, reads)
        }
        assertEquals(listOf(true, false, false, true), changes)
    }

    @Test
    fun resumeSubscriptionAndUnknownBroadcastEachTakeTheirOwnSnapshot() {
        var enabled: Boolean? = false
        var reads = 0
        val stream = NfcAdapterStatusStream({ reads++; enabled }, {})
        assertEquals(false, stream.refresh())
        enabled = true
        val sink = Sink()
        stream.onListen(null, sink)
        enabled = null
        stream.onAdapterState(-1)
        stream.onAdapterState(NfcAdapter.STATE_TURNING_ON)
        enabled = true
        assertEquals(true, stream.refresh())
        assertEquals(4, reads)
        assertEquals(listOf("enabled", "unavailable", "disabled", "enabled"), sink.events)
    }

    @Test
    fun quickSettingsStopsWaitingOnTurningOffAndAllowsReadingOnlyWhenFullyOn() {
        val readerEnabled = mutableListOf<Boolean>()
        val stream = NfcAdapterStatusStream({ true }, { readerEnabled.add(it) })
        val sink = Sink()
        stream.onListen(null, sink)
        stream.onAdapterState(NfcAdapter.STATE_TURNING_OFF)
        stream.onAdapterState(NfcAdapter.STATE_OFF)
        stream.onAdapterState(NfcAdapter.STATE_TURNING_ON)
        stream.onAdapterState(NfcAdapter.STATE_ON)
        assertEquals(listOf("enabled", "disabled", "enabled"), sink.events)
        assertEquals(listOf(true, false, true), readerEnabled)
    }

    @Test
    fun nativeReaderObservesPowerEvenWithoutDartListenerAndNewListenerGetsLiveSnapshot() {
        var enabled: Boolean? = true
        val readerEnabled = mutableListOf<Boolean>()
        val stream = NfcAdapterStatusStream({ enabled }, { readerEnabled.add(it) })
        val first = Sink()
        stream.onListen(null, first)
        stream.onCancel(null)
        stream.onAdapterState(NfcAdapter.STATE_OFF)
        assertEquals(listOf(true, false), readerEnabled)
        assertEquals(listOf("enabled"), first.events)

        enabled = false
        val second = Sink()
        stream.onListen(null, second)
        enabled = true
        stream.refresh()
        assertEquals(listOf("disabled", "enabled"), second.events)
        assertEquals(listOf(true, false, true), readerEnabled)
    }

    @Test
    fun deviceWithoutAdapterReportsUnavailableOnEverySubscription() {
        val stream = NfcAdapterStatusStream({ null }, {})
        repeat(2) {
            val sink = Sink()
            stream.onListen(null, sink)
            assertEquals(listOf("unavailable"), sink.events)
            stream.onCancel(null)
        }
    }
}
