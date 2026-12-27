package com.kajolno.TrafArch.nfc

import android.nfc.NfcAdapter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcDiscoveryLifecycleTest {
    private class PresentTagReader {
        val events = mutableListOf<String>()
        private var presenceLatched = false
        var discoveries = 0
        var sounds = 0
        var activeFlags = 0

        fun closeTechnology() {
            // Android BasicTagTechnology.close reconnects rather than removing the tag.
            events.add("technology-close")
        }

        fun idle() {
            events.add("idle-enable")
            // The silent callback saw the card before a scan session was waiting.
            presenceLatched = true
        }

        fun disable() {
            events.add("disable")
            activeFlags = 0
            presenceLatched = false
        }

        fun enable(flags: Int, tagTechnology: Int = NfcAdapter.FLAG_READER_NFC_F) {
            events.add("enable")
            activeFlags = flags
            discover(tagTechnology)
        }

        fun returnToField(tagTechnology: Int) {
            presenceLatched = false
            discover(tagTechnology)
        }

        private fun discover(tagTechnology: Int) {
            // Changing nonzero reader flags does not retire a present old tag.
            if (!presenceLatched && activeFlags and tagTechnology != 0) {
                presenceLatched = true
                discoveries++
                if (activeFlags and NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS == 0) sounds++
            }
        }
    }

    @Test
    fun presentIsoTagIsRediscoveredAsFelicaAfterTechnologyClose() {
        val reader = PresentTagReader()
        reader.closeTechnology()
        reader.idle()

        val flags = NfcDiscoveryLifecycle.readerFlags(felicaOnly = true, probe = false)
        NfcDiscoveryLifecycle.activate(flags, { true }, reader::disable) { reader.enable(it) }

        assertEquals(1, reader.discoveries)
        assertEquals(
            listOf("technology-close", "idle-enable", "disable", "enable"),
            reader.events,
        )
    }

    @Test
    fun ordinaryScanPollsEverySupportedTechnologyOnItsFirstRegistration() {
        val flags = NfcDiscoveryLifecycle.readerFlags(felicaOnly = false, probe = false)
        val technologies = listOf(
            NfcAdapter.FLAG_READER_NFC_A, NfcAdapter.FLAG_READER_NFC_B,
            NfcAdapter.FLAG_READER_NFC_F, NfcAdapter.FLAG_READER_NFC_V,
        )
        for (technology in technologies) {
            val reader = PresentTagReader()
            NfcDiscoveryLifecycle.activate(flags, { true }, reader::disable) { reader.enable(it, technology) }
            assertEquals("first registration for technology $technology", 1, reader.discoveries)
        }
        assertTrue(flags and NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK != 0)
        assertEquals(0, flags and NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS)
    }

    @Test
    fun fullReaderRediscoversCardAlreadyPresentDuringIdleMode() {
        val reader = PresentTagReader()
        reader.idle()
        NfcDiscoveryLifecycle.activate(NfcDiscoveryLifecycle.READER_FLAGS, { true }, reader::disable) {
            reader.enable(it, NfcAdapter.FLAG_READER_NFC_A)
        }
        assertEquals(1, reader.discoveries)
    }

    @Test
    fun returningTagDuringReadIsQuietWithoutResettingTheConnectionOrMutingTheNextWait() {
        for (felicaOnly in listOf(false, true)) {
            val reader = PresentTagReader()
            val technology = if (felicaOnly) NfcAdapter.FLAG_READER_NFC_F else NfcAdapter.FLAG_READER_NFC_A
            val flags = NfcDiscoveryLifecycle.readerFlags(felicaOnly, probe = false)
            val enable = { value: Int -> reader.enable(value, technology) }
            NfcDiscoveryLifecycle.activate(flags, { true }, reader::disable, enable)
            assertEquals(1, reader.sounds)

            NfcDiscoveryLifecycle.onTagClaimed(flags, { reader.events.add("queue-connect") }, enable)
            assertEquals(listOf("disable", "enable", "queue-connect", "enable"), reader.events)
            assertEquals(flags or NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS, reader.activeFlags)
            assertEquals(1, reader.discoveries)
            reader.returnToField(technology)
            assertEquals(2, reader.discoveries)
            assertEquals(1, reader.sounds)

            NfcDiscoveryLifecycle.activate(flags, { true }, reader::disable, enable)
            assertEquals(2, reader.sounds)
        }
    }

    @Test
    fun alreadySilentRetriesAndCompanionsNeedNoReaderUpdate() {
        val silentModes = listOf(
            NfcDiscoveryLifecycle.readerFlags(felicaOnly = false, probe = false, silentRetry = true),
            NfcDiscoveryLifecycle.readerFlags(felicaOnly = true, probe = true),
            NfcDiscoveryLifecycle.readerFlags(felicaOnly = false, probe = true),
        )
        for (flags in silentModes) {
            var connections = 0
            var updates = 0
            NfcDiscoveryLifecycle.onTagClaimed(flags, { connections++ }) { updates++ }
            assertEquals(1, connections)
            assertEquals(0, updates)
        }
    }

    @Test
    fun connectionIsQueuedBeforeAnAdapterCanBlockOrRejectTheSoundUpdate() {
        val events = mutableListOf<String>()
        NfcDiscoveryLifecycle.onTagClaimed(NfcDiscoveryLifecycle.READER_FLAGS, { events.add("connect") }) {
            events.add("update")
            throw IllegalStateException("synthetic reader update refusal")
        }
        assertEquals(listOf("connect", "update"), events)
    }

    @Test
    fun automaticRetryIsSilentForTheWholeWaitAndNextUserReadCanSound() {
        val reader = PresentTagReader()
        val normal = NfcDiscoveryLifecycle.READER_FLAGS
        for (retry in listOf(false, true, false)) {
            val flags = NfcDiscoveryLifecycle.readerFlags(
                felicaOnly = false, probe = false, silentRetry = retry,
            )
            assertEquals(normal, flags and NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS.inv())
            NfcDiscoveryLifecycle.activate(flags, { true }, reader::disable) {
                reader.enable(it, NfcAdapter.FLAG_READER_NFC_A)
            }
            if (retry) assertEquals(1, reader.sounds)
        }
        assertEquals(3, reader.discoveries)
        assertEquals(2, reader.sounds)
    }

    @Test
    fun companionDiscoveryAndUidRecheckOnlySoundOnTheInitialTap() {
        val iso = NfcAdapter.FLAG_READER_NFC_A
        val felica = NfcAdapter.FLAG_READER_NFC_F
        for (radios in listOf(listOf(iso, felica, iso), listOf(felica, iso, felica))) {
            val reader = PresentTagReader()
            radios.forEachIndexed { index, technology ->
                val probe = index > 0
                val flags = NfcDiscoveryLifecycle.readerFlags(
                    felicaOnly = probe && technology == felica, probe = probe,
                )
                reader.idle()
                NfcDiscoveryLifecycle.activate(flags, { true }, reader::disable) {
                    reader.enable(it, technology)
                }
                assertEquals(index + 1, reader.discoveries)
                assertEquals("radio sequence $radios, step $index", 1, reader.sounds)
            }
        }
    }

    @Test
    fun directedScansKeepTheirRadioFilter() {
        val skipNdef = NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
        val silent = NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS
        assertEquals(
            silent or skipNdef or NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B,
            NfcDiscoveryLifecycle.readerFlags(felicaOnly = false, probe = true),
        )
        for (probe in listOf(false, true)) {
            assertEquals(
                skipNdef or NfcAdapter.FLAG_READER_NFC_F or (if (probe) silent else 0),
                NfcDiscoveryLifecycle.readerFlags(felicaOnly = true, probe = probe),
            )
        }
    }

    @Test
    fun cancelledOrReplacedSessionCannotChangeReaderMode() {
        val reader = PresentTagReader()
        val flags = NfcDiscoveryLifecycle.readerFlags(felicaOnly = false, probe = false)
        NfcDiscoveryLifecycle.activate(flags, { false }, reader::disable) { reader.enable(it) }
        assertTrue(reader.events.isEmpty())
    }

    @Test
    fun resumedSessionRejectsCallbacksQueuedByItsPreviousRegistration() {
        val registration = NfcDiscoveryLifecycle.Registration()
        var foreground = true
        var waiting = true
        val beforePause = registration.begin { foreground && waiting }
        assertTrue(beforePause())
        foreground = false
        assertFalse(beforePause())
        foreground = true
        val afterResume = registration.begin { foreground && waiting }
        assertFalse(beforePause())
        assertTrue(afterResume())
        waiting = false
        assertFalse(afterResume())
    }

    @Test
    fun cancellationDuringResetDoesNotReenableDiscovery() {
        val reader = PresentTagReader()
        var current = true
        val flags = NfcDiscoveryLifecycle.readerFlags(felicaOnly = false, probe = false)
        NfcDiscoveryLifecycle.activate(flags, { current }, {
            reader.disable()
            current = false
        }) { reader.enable(it) }
        assertEquals(listOf("disable"), reader.events)
        assertEquals(0, reader.discoveries)
    }

    @Test
    fun resetFailureDoesNotEnableAReaderWithUncertainPresenceState() {
        var enabled = false
        var failed = false
        try {
            val flags = NfcDiscoveryLifecycle.readerFlags(felicaOnly = true, probe = false)
            NfcDiscoveryLifecycle.activate(flags, { true }, {
                throw IllegalStateException("reset failed")
            }, { enabled = true })
        } catch (_: IllegalStateException) {
            failed = true
        }
        assertTrue(failed)
        assertFalse(enabled)
    }

    private class WaitingDiscovery(private val felicaOnly: Boolean, private val probe: Boolean = false) {
        var connectedTechnology: String? = null
        fun onTagDiscovered(hasFelica: Boolean) {
            if (connectedTechnology != null) return
            val tech = if (hasFelica) "android.nfc.tech.NfcF" else "android.nfc.tech.IsoDep"
            if (!NfcDiscoveryLifecycle.acceptsTag(felicaOnly, probe, arrayOf(tech))) return
            connectedTechnology = if (hasFelica) "NFC-F" else "ISO-DEP"
        }
    }

    @Test
    fun queuedOldIsoCallbackCannotClaimTheNewFelicaDiscovery() {
        val session = WaitingDiscovery(felicaOnly = true)
        // Android delivers through the current Activity callback: an old tag
        // notification may already be queued when reader flags are replaced.
        session.onTagDiscovered(hasFelica = false)
        session.onTagDiscovered(hasFelica = true)
        assertEquals("NFC-F", session.connectedTechnology)
    }

    @Test
    fun silentProbesStillWaitForTheirOwnRadio() {
        for (felica in listOf(false, true)) {
            val session = WaitingDiscovery(felicaOnly = felica, probe = true)
            session.onTagDiscovered(hasFelica = !felica)
            session.onTagDiscovered(hasFelica = felica)
            assertEquals(if (felica) "NFC-F" else "ISO-DEP", session.connectedTechnology)
        }
    }

    @Test
    fun ordinaryReaderStillClaimsItsFirstIsoTag() {
        val session = WaitingDiscovery(felicaOnly = false)
        session.onTagDiscovered(hasFelica = false)
        session.onTagDiscovered(hasFelica = true)
        assertEquals("ISO-DEP", session.connectedTechnology)
    }

    private class Clock {
        var now = 0L
        val work = mutableListOf<Pair<Long, Runnable>>()
        fun schedule(delay: Long, action: Runnable) {
            work.add(now + delay to action)
        }
        fun remove(action: Runnable) {
            work.removeAll { it.second === action }
        }
        fun advance(milliseconds: Long) {
            now += milliseconds
            val due = work.filter { it.first <= now }
            work.removeAll(due.toSet())
            due.forEach { it.second.run() }
        }
    }

    @Test
    fun waitingTagTimesOutAt55SecondsBeforeDartFallback() {
        val clock = Clock()
        val failures = mutableListOf<NfcDiscoveryPhase>()
        NfcDiscoveryLifecycle.armTimeout(clock::schedule, clock::remove,
            { NfcDiscoveryPhase.WAITING_FOR_TAG }, failures::add)
        clock.advance(54_999)
        assertTrue(failures.isEmpty())
        clock.advance(1)
        assertEquals(listOf(NfcDiscoveryPhase.WAITING_FOR_TAG), failures)
        clock.advance(60_000)
        assertEquals(1, failures.size)
    }

    @Test
    fun deadlineReportsConnectingIfTagCallbackArrived() {
        val clock = Clock()
        var phase: NfcDiscoveryPhase? = NfcDiscoveryPhase.WAITING_FOR_TAG
        val failures = mutableListOf<NfcDiscoveryPhase>()
        NfcDiscoveryLifecycle.armTimeout(clock::schedule, clock::remove, { phase }, failures::add)
        clock.advance(1_000)
        phase = NfcDiscoveryPhase.CONNECTING
        clock.advance(54_000)
        assertEquals(listOf(NfcDiscoveryPhase.CONNECTING), failures)
    }

    @Test
    fun finishedDiscoveryRemovesOnlyItsOwnDeadlineAndQueuedWorkCannotReply() {
        val clock = Clock()
        val failures = mutableListOf<NfcDiscoveryPhase>()
        var phase: NfcDiscoveryPhase? = NfcDiscoveryPhase.WAITING_FOR_TAG
        val cancel = NfcDiscoveryLifecycle.armTimeout(clock::schedule, clock::remove, { phase }, failures::add)
        val old = clock.work.single().second
        val cancelProbe = NfcDiscoveryLifecycle.armTimeout(clock::schedule, clock::remove,
            { NfcDiscoveryPhase.CONNECTING }, failures::add, probe = true)
        phase = null
        cancel()
        assertEquals(1, clock.work.size)
        old.run()
        clock.advance(899)
        assertTrue(failures.isEmpty())
        clock.advance(1)
        assertEquals(listOf(NfcDiscoveryPhase.CONNECTING), failures)
        cancelProbe()
        assertTrue(clock.work.isEmpty())
    }
}
