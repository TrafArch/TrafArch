package com.kajolno.TrafArch.nfc

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcTapGuardTest {
    @Test fun heldCardDoesNotRestartAfterRadioProbeOrDialog() {
        val taps = NfcTapGuard()
        val first = byteArrayOf(1)
        val companion = byteArrayOf(2)
        taps.accept(first, probe = false)
        taps.accept(companion, probe = true)
        taps.arm(10000)
        assertTrue(taps.repeated(first.copyOf(), 10010))
        assertTrue(taps.repeated(companion, 10020))
        assertFalse(taps.repeated(byteArrayOf(3), 10030))
        taps.removed(companion)
        assertFalse(taps.repeated(first, 10400))
    }

    @Test fun delayedRemovalCannotUnlockTheNextCard() {
        val taps = NfcTapGuard()
        val old = byteArrayOf(1)
        val next = byteArrayOf(2)
        taps.accept(old, false)
        taps.arm(100)
        assertTrue(taps.repeated(old, 110))
        taps.accept(next, false)
        taps.removed(old)
        taps.arm(200)
        assertTrue(taps.repeated(next, 210))
        assertFalse(taps.repeated(old, 211))
        assertFalse(taps.repeated(next, 1200))
    }
}
