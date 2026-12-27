package com.kajolno.TrafArch.nfc

import android.nfc.tech.NfcF
import android.nfc.tech.TagTechnology
import java.io.IOException

/** Complete LEN-prefixed frames, unchanged. The captured handle never switches sessions. */
internal class FelicaNfcBridge(
    private val technology: TagTechnology,
    private val send: (ByteArray) -> ByteArray,
) : NfcConnection {
    constructor(technology: NfcF) : this(technology, technology::transceive)

    override val isFelica = true
    override val isConnected get() = technology.isConnected

    // The session checked this handle just before sending. A second presence
    // check could hide the transport's TagLostException behind a generic error.
    override fun transceive(bytes: ByteArray): ByteArray {
        if (bytes.isEmpty()) throw IOException("FeliCa 帧为空")
        return send(bytes)
    }
}
