package com.kajolno.TrafArch.nfc

import android.nfc.NfcAdapter

/** Only fixed discovery states may cross the diagnostic channel boundary. */
internal enum class NfcDiscoveryPhase(val diagnosticValue: String) {
    WAITING_FOR_TAG("waiting_for_tag"),
    CONNECTING("connecting"),
}

/** Reader configuration and guarded activation on the main looper. */
internal object NfcDiscoveryLifecycle {
    const val TIMEOUT_MS = 55_000L
    const val ISO_DEP_READER_FLAGS = NfcAdapter.FLAG_READER_NFC_A or
        NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
    const val FELICA_READER_FLAGS = NfcAdapter.FLAG_READER_NFC_F or
        NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
    const val READER_FLAGS = NfcAdapter.FLAG_READER_NFC_A or
        NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_V or FELICA_READER_FLAGS

    fun readerFlags(felicaOnly: Boolean, probe: Boolean): Int = when {
        felicaOnly -> FELICA_READER_FLAGS
        probe -> ISO_DEP_READER_FLAGS
        else -> READER_FLAGS
    }

    fun activate(
        flags: Int,
        isCurrent: () -> Boolean,
        disable: () -> Unit,
        enable: (Int) -> Unit,
    ) {
        if (!isCurrent()) return
        // Idle mode may already have claimed the tag without notifying Dart.
        // End its presence check before registering the waiting session.
        disable()
        if (!isCurrent()) return
        enable(flags)
    }

    fun acceptsTag(felicaOnly: Boolean, hasFelica: Boolean): Boolean = !felicaOnly || hasFelica

    fun armTimeout(
        schedule: (Long, () -> Unit) -> Unit,
        currentPhase: () -> NfcDiscoveryPhase?,
        onTimeout: (NfcDiscoveryPhase) -> Unit,
    ) {
        schedule(TIMEOUT_MS) {
            // The owning session supplies null after discovery, stop or replacement.
            currentPhase()?.let(onTimeout)
        }
    }
}
