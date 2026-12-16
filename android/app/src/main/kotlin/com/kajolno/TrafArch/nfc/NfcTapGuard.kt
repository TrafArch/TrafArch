package com.kajolno.TrafArch.nfc

/** A reader reset can immediately rediscover either interface of a held card.
 * Keep the physical IDs in memory only, for the most recent logical capture. */
internal class NfcTapGuard {
    private val interfaces = mutableListOf<ByteArray>()
    private var armedAt = 0L
    private var ignored: ByteArray? = null

    fun arm(now: Long) {
        armedAt = now
    }

    fun repeated(uid: ByteArray, now: Long): Boolean {
        if (now - armedAt > 550 || interfaces.none { it.contentEquals(uid) }) return false
        ignored = uid
        return true
    }

    fun removed(uid: ByteArray) {
        if (ignored !== uid) return
        ignored = null
        interfaces.clear()
    }

    fun accept(uid: ByteArray, probe: Boolean) {
        ignored = null
        if (!probe) interfaces.clear()
        interfaces.add(uid.copyOf())
    }
}
