package com.kajolno.TrafArch.nfc

import android.nfc.NfcAdapter
import org.junit.Assert.assertEquals
import org.junit.Test

class NfcTapGuardTest {
    private val taps = NfcTapGuard()
    private val flags = NfcDiscoveryLifecycle.READER_FLAGS
    private val silent = flags or NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS
    private val registrations = mutableListOf<Int>()
    private val timers = mutableListOf<Pair<Long, () -> Unit>>()

    private fun waitForTag(now: Long, current: () -> Boolean = { true }) {
        taps.register(
            flags, now, current,
            schedule = { delay, action -> timers.add(delay to action) },
            enable = registrations::add,
        )
    }

    @Test fun firstWaitAndLaterManualReadsHaveImmediateNormalFeedback() {
        waitForTag(0)
        taps.released(100, interrupted = true)
        waitForTag(650)
        waitForTag(30_100)
        assertEquals(listOf(flags, flags, flags), registrations)
        assertEquals(0, timers.size)
    }

    @Test fun immediateRetryPollsAllRadiosSilentlyAndLeavesClaimedTagAlone() {
        var waiting = true
        taps.released(100, interrupted = true)
        waitForTag(100) { waiting }
        assertEquals(listOf(silent), registrations)
        waiting = false
        timers.single().second()
        assertEquals(listOf(silent), registrations)
    }

    @Test fun rearmingDoesNotExtendSilenceOrLetAnOldTimerChangeReaderMode() {
        val registration = NfcDiscoveryLifecycle.Registration()
        taps.released(100, interrupted = true)
        waitForTag(110, registration.begin { true })
        waitForTag(500, registration.begin { true })
        assertEquals(listOf(540L, 150L), timers.map { it.first })
        timers[0].second()
        assertEquals(listOf(silent, silent), registrations)
        timers[1].second()
        assertEquals(listOf(silent, silent, flags), registrations)
    }

    @Test fun successRestoresTheNextManualTapEvenIfAnEarlierRetryWasQuiet() {
        var waiting = true
        taps.released(100, interrupted = true)
        waitForTag(101) { waiting }
        waiting = false
        taps.released(200, interrupted = false)
        waitForTag(201)
        timers.single().second()
        assertEquals(listOf(silent, flags), registrations)
    }
}
