package com.kajolno.TrafArch.nfc

import android.nfc.NfcAdapter

/** Only fixed discovery states may cross the diagnostic channel boundary. */
internal enum class NfcDiscoveryPhase(val diagnosticValue: String) {
    WAITING_FOR_TAG("waiting_for_tag"),
    CONNECTING("connecting"),
}

/** Reader configuration and guarded activation on the main looper. */
internal object NfcDiscoveryLifecycle {
    private const val TIMEOUT_MS = 55_000L
    private const val PROBE_WINDOW_MS = 900L
    private const val ISO_DEP_READER_FLAGS = NfcAdapter.FLAG_READER_NFC_A or
        NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
    private const val FELICA_READER_FLAGS = NfcAdapter.FLAG_READER_NFC_F or
        NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
    const val READER_FLAGS = NfcAdapter.FLAG_READER_NFC_A or
        NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_V or FELICA_READER_FLAGS

    /** A WAITING session can survive pause/resume, its old reader callback cannot. */
    class Registration {
        private var generation = 0L

        fun begin(isWaiting: () -> Boolean): () -> Boolean {
            val current = ++generation
            return { current == generation && isWaiting() }
        }
    }

    fun readerFlags(felicaOnly: Boolean, probe: Boolean, silentRetry: Boolean = false): Int {
        val flags = when {
            felicaOnly -> FELICA_READER_FLAGS
            probe -> ISO_DEP_READER_FLAGS
            else -> READER_FLAGS
        }
        // Android plays its discovery sound before delivering the callback.
        // A retry, companion or UID recheck belongs to the acknowledged tap.
        return if (probe || silentRetry) flags or NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS else flags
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

    /** Queue I/O before a potentially slow reader-mode update on the main looper. */
    fun onTagClaimed(flags: Int, enqueueConnection: () -> Unit, update: (Int) -> Unit) {
        enqueueConnection()
        val silent = flags or NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS
        if (silent == flags) return
        try {
            update(silent)
        } catch (_: Exception) {
            // Some adapters may refuse a live update. Keep reading on the original registration.
        }
    }

    fun acceptsTag(felicaOnly: Boolean, probe: Boolean, technologies: Array<String>?): Boolean = when {
        felicaOnly -> technologies?.contains("android.nfc.tech.NfcF") == true
        probe -> technologies?.contains("android.nfc.tech.IsoDep") == true
        else -> true
    }

    fun armTimeout(
        schedule: (Long, Runnable) -> Unit,
        remove: (Runnable) -> Unit,
        currentPhase: () -> NfcDiscoveryPhase?,
        onTimeout: (NfcDiscoveryPhase) -> Unit,
        probe: Boolean = false,
    ): () -> Unit {
        val timeout = Runnable {
            // The owning session supplies null after discovery, stop or replacement.
            currentPhase()?.let(onTimeout)
        }
        schedule(if (probe) PROBE_WINDOW_MS else TIMEOUT_MS, timeout)
        return { remove(timeout) }
    }
}
