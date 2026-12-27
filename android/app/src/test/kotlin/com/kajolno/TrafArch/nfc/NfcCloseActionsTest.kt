package com.kajolno.TrafArch.nfc

import android.nfc.Tag
import android.nfc.tech.TagTechnology
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class NfcCloseActionsTest {
    private class Handle(private val failures: Int = 0) : TagTechnology {
        var closes = 0
        override fun getTag(): Tag = error("No Android tag needed")
        override fun connect() = Unit
        override fun isConnected() = false
        override fun close() {
            if (++closes <= failures) throw IOException("busy")
        }
    }

    @Test fun aConfirmedCloseAfterDiscoveryNeverTouchesTheRetiredTagAgain() {
        val access = SessionTagAccess()
        val tag = Handle()
        val busy = Handle(failures = 2)
        access.own(tag)
        access.own(busy)
        val abort = access.stop(connecting = false)
        assertThrows(NfcSessionClosed::class.java) { access.own(Handle()) }
        assertEquals(listOf("busy"), abort.run())
        val sweep = access.sweep()
        assertEquals(listOf("busy"), sweep.run())
        assertEquals(emptyList<String>(), sweep.run())
        assertEquals(emptyList<String>(), sweep.run())
        assertEquals(1, tag.closes)
        assertEquals(3, busy.closes)
    }

    @Test fun aConnectThatCanFinishAfterAbortStillNeedsTheFinalSweep() {
        val access = SessionTagAccess()
        val tag = Handle()
        access.own(tag)
        assertEquals(emptyList<String>(), access.stop(connecting = true).run())
        assertEquals(1, tag.closes)
        assertEquals(emptyList<String>(), access.sweep().run())
        assertEquals(2, tag.closes)
    }
}
