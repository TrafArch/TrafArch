package com.kajolno.TrafArch.nfc

import java.io.Closeable
import java.nio.file.Path
import java.util.TreeMap
import java.util.UUID

/** UUIDv8 scope with a 48-bit counter; Dart generates the same wire format. */
internal class NfcSessionIds {
    private var prefix = newScope()
    private var sequence = 0L

    fun next(): String {
        if (sequence > 0xffffffffffffL) {
            prefix = newScope()
            sequence = 0
        }
        return prefix + (sequence++).toString(16).padStart(12, '0')
    }

    private fun newScope() = UUID.randomUUID().toString().substring(0, 24).replaceRange(14, 15, "8")
}

/** Exact ID membership for the lifetime of one native controller. Main looper only. */
internal class NfcSessionHistory<T : Any>(private val cache: () -> Path) : Closeable {
    private class Scope {
        val ranges = TreeMap<Long, Long>()
        var overflow = false
    }

    // Official callers normally occupy one contiguous range per isolate.
    // The caps bound RAM even for sparse counters or arbitrary external IDs.
    private val scopes = mutableMapOf<String, Scope>()
    private val legacy = mutableSetOf<String>()
    private val closing = mutableMapOf<String, T>()
    val unresolved: Map<String, T> get() = closing

    fun retire(id: String, create: () -> T): T = closing.getOrPut(id, create)
    fun settle(id: String, success: Boolean) {
        if (success) closing.remove(id)
    }

    private var disk: NfcSessionIdFile? = null

    internal val memoryEntries: Int get() = legacy.size + scopes.values.sumOf { it.ranges.size }
    internal val spilled: Boolean get() = disk != null

    fun add(id: String): Boolean = lookup(id, insert = true)
    operator fun contains(id: String): Boolean = lookup(id, insert = false)

    private fun lookup(id: String, insert: Boolean): Boolean {
        if (id.length == 36 && UUID8.matches(id)) {
            val prefix = id.substring(0, 24)
            val scope = scopes[prefix] ?: if (insert && scopes.size < 8) {
                Scope().also { scopes[prefix] = it }
            } else null
            if (scope != null) {
                val n = id.substring(24).toLong(16)
                val previous = scope.ranges.floorEntry(n)
                if (previous != null && previous.value >= n) return !insert
                if (!scope.overflow) {
                    if (!insert) return false
                    val left = previous?.value == n - 1
                    val right = scope.ranges[n + 1]
                    if (left || right != null || scope.ranges.size < 16) {
                        scope.ranges[if (left) previous.key else n] = right ?: n
                        if (right != null) scope.ranges.remove(n + 1)
                        return true
                    }
                    // Freeze sparse external scopes so old holes stay distinguishable.
                    scope.overflow = true
                }
            }
        }
        if (id in legacy) return !insert
        if (!insert) return disk?.contains(id) == true
        if (legacy.size < 128 && id.length <= 128) return legacy.add(id)
        val file = disk ?: NfcSessionIdFile(cache()).also { disk = it }
        return file.add(id)
    }

    override fun close() { disk?.close() }

    private companion object {
        val UUID8 = Regex("[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")
    }
}
