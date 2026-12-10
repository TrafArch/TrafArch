package com.kajolno.TrafArch.nfc

import org.junit.Assert.assertEquals
import org.junit.Test

class NfcCloseActionsTest {
    @Test fun retryAfterServiceRecoveryClosesOnlyUnconfirmedHandles() {
        var first = 0
        var second = 0
        val sweep = NfcCloseActions(listOf(
            { first += 1 },
            { second++; if (second <= 2) error("service busy") },
        ))
        assertEquals(listOf("service busy"), sweep.run())
        assertEquals(listOf("service busy"), sweep.run())
        assertEquals(emptyList<String>(), sweep.run())
        assertEquals(emptyList<String>(), sweep.run())
        assertEquals(1, first)
        assertEquals(3, second)
    }
}
