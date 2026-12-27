package com.kajolno.TrafArch.nfc

import android.nfc.tech.IsoDep
import android.nfc.tech.TagTechnology
import java.io.IOException

/** A captured, immutable technology port. Only the session controller owns its lifetime. */
internal interface NfcConnection {
    val isFelica: Boolean
    val isConnected: Boolean
    fun transceive(bytes: ByteArray): ByteArray
}

internal class IsoDepConnection(private val technology: IsoDep) : NfcConnection {
    override val isFelica = false
    override val isConnected get() = technology.isConnected
    override fun transceive(bytes: ByteArray): ByteArray = technology.transceive(bytes)
}

/** Register before connect. Only ownership changes run under the lock, never NFC I/O. */
internal class SessionTagAccess {
    private val technologies = linkedSetOf<TagTechnology>()
    @Volatile var stopped = false
        private set

    fun checkActive() { if (stopped) throw NfcSessionClosed() }

    @Synchronized fun own(technology: TagTechnology) {
        checkActive()
        technologies.add(technology)
    }

    fun release(technology: TagTechnology) {
        technology.close()
        synchronized(this) { technologies.remove(technology) }
    }

    @Synchronized fun stop(connecting: Boolean): NfcCloseActions {
        stopped = true
        return NfcCloseActions(technologies.map { technology ->
            // An in-flight connect can reopen a handle after the abort.
            { if (connecting) technology.close() else release(technology) }
        })
    }

    /** Called after the connection worker and the abort have both finished. */
    @Synchronized fun sweep(): NfcCloseActions {
        val remaining = NfcCloseActions(technologies.map { technology -> { technology.close() } })
        technologies.clear()
        return remaining
    }
}

internal class NfcSessionClosed : IOException("扫描已停止")

internal data class TagDiscovery(
    val metadata: MutableMap<String, Any?>,
    val connection: NfcConnection?,
)
