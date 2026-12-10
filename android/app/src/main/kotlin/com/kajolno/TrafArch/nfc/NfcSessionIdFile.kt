package com.kajolno.TrafArch.nfc

import java.io.Closeable
import java.io.DataInputStream
import java.io.DataOutputStream
import java.nio.ByteBuffer
import java.nio.channels.Channels
import java.nio.channels.FileChannel
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import java.util.UUID

/**
 * Disk-backed digital search tree for legacy or very sparse caller-chosen IDs.
 * Each node contains two child offsets followed by a length and the exact UTF-16
 * bytes. Digest bits select a path, never establish equality. In the event of a
 * digest collision, length and raw key bits continue the path unambiguously.
 */
internal class NfcSessionIdFile(directory: Path) : Closeable {
    private val file = FileChannel.open(directory.resolve("nfc-ids-${UUID.randomUUID()}.tmp"),
        StandardOpenOption.CREATE_NEW, StandardOpenOption.READ, StandardOpenOption.WRITE,
        StandardOpenOption.DELETE_ON_CLOSE)
    private val input = DataInputStream(Channels.newInputStream(file))
    private val output = DataOutputStream(Channels.newOutputStream(file))
    private val digest = MessageDigest.getInstance("SHA-256")

    fun add(id: String): Boolean = lookup(id, insert = true)
    operator fun contains(id: String): Boolean = lookup(id, insert = false)

    private fun lookup(id: String, insert: Boolean): Boolean {
        val bytes = ByteBuffer.allocate(id.length * 2).also { it.asCharBuffer().put(id) }.array()
        val hash = digest.digest(bytes)
        var childOffset = -1L
        var node = if (file.size() == 0L) -1L else 0L
        var depth = 0
        while (node >= 0L) {
            file.position(node)
            val left = input.readLong()
            val right = input.readLong()
            if (input.readInt() == bytes.size) {
                val stored = ByteArray(bytes.size)
                input.readFully(stored)
                if (stored.contentEquals(bytes)) return !insert
            }
            val bit = routeBit(depth++, hash, bytes)
            childOffset = node + if (bit == 0) 0 else 8
            node = if (bit == 0) left else right
        }
        if (!insert) return false
        val end = file.size()
        file.position(end)
        try {
            output.writeLong(-1L)
            output.writeLong(-1L)
            output.writeInt(bytes.size)
            output.write(bytes)
        } catch (e: java.io.IOException) {
            file.truncate(end)
            throw e
        }
        if (childOffset >= 0) {
            file.position(childOffset)
            output.writeLong(end)
        }
        return true
    }

    private fun routeBit(depth: Int, hash: ByteArray, bytes: ByteArray): Int {
        if (depth < 256) return (hash[depth / 8].toInt() ushr (7 - depth % 8)) and 1
        if (depth < 288) return (bytes.size ushr (287 - depth)) and 1
        val index = depth - 288
        return (bytes[index / 8].toInt() ushr (7 - index % 8)) and 1
    }

    override fun close() = file.close()
}
