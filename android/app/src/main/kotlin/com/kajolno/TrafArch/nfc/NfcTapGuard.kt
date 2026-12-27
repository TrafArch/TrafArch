package com.kajolno.TrafArch.nfc

import android.nfc.NfcAdapter

/** An immediate foreground retry may need the very same tag. Suppress only
 * the second sound, never the tag or its connection. Main looper only. */
internal class NfcTapGuard {
    private var quietUntil = 0L

    fun released(now: Long, interrupted: Boolean) {
        quietUntil = if (interrupted) now + 550L else 0L
    }

    fun register(
        flags: Int,
        now: Long,
        isCurrent: () -> Boolean,
        schedule: (Long, () -> Unit) -> Unit,
        enable: (Int) -> Unit,
    ) {
        val remaining = quietUntil - now
        if (remaining <= 0) {
            enable(flags)
            return
        }
        enable(flags or NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS)
        // Update feedback in place only if this registration still awaits a tag.
        schedule(remaining) {
            if (isCurrent()) enable(flags)
        }
    }
}
