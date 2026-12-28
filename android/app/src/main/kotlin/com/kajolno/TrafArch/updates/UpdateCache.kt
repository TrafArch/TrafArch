package com.kajolno.TrafArch.updates

import java.io.File
import java.io.IOException
import java.util.UUID

/** Only this channel owner can publish its verified attempt. All operations run
 * on UpdateWork.queue. Never visit user archives, references or public storage. */
internal class UpdateCache(parent: () -> File) {
    constructor(parent: File) : this({ parent })

    // Disposing an unused channel must not resolve or create a cache directory.
    private val root by lazy(LazyThreadSafetyMode.NONE) {
        File(parent().canonicalFile, "trafarch_updates")
    }
    private val pattern by lazy(LazyThreadSafetyMode.NONE) {
        Regex(
            """([1-9]\d{0,9})-(?:arm64-v8a|armeabi-v7a|x86_64|universal)-[0-9a-f]{64}""" +
                """(\.[0-9a-f-]{36}\.pending)?\.apk(\.part)?""",
        )
    }
    private var pending: Pair<ApkTarget, File>? = null
    private data class Handoff(val token: String, val target: ApkTarget, val modified: Long)
    private var handoff: Handoff? = null

    private fun directory(): File {
        if (root.canonicalFile != root) throw UpdateRejected("invalid")
        if (!root.isDirectory && !root.mkdir()) throw IOException("Update cache unavailable")
        return root
    }

    private fun own(file: File): File {
        if (file.canonicalFile != file || file.parentFile != root || !pattern.matches(file.name)) {
            throw UpdateRejected("invalid")
        }
        return file
    }

    private fun stem(target: ApkTarget) = "${target.build}-${target.abi}-${target.sha256}"

    fun candidate(target: ApkTarget): File = own(File(directory(), "${stem(target)}.apk"))

    // Never accept a filename or URI from the UI. The opaque, single-use
    // ticket binds the second user-state check to the file just verified.
    fun prepareInstaller(target: ApkTarget, verify: (File) -> Unit): String {
        handoff = null
        if (!isCached(target)) throw UpdateRejected("hash")
        val file = candidate(target)
        val modified = file.lastModified()
        verify(file)
        val ticket = Handoff(UUID.randomUUID().toString(), target, modified)
        handoff = ticket
        return ticket.token
    }

    fun cancelInstaller(token: String? = null) {
        if (token == null || token == handoff?.token) handoff = null
    }

    fun takeInstaller(token: String): Pair<ApkTarget, File> {
        val ticket = handoff?.takeIf { it.token == token } ?: throw UpdateRejected("invalid")
        handoff = null
        val file = candidate(ticket.target)
        if (!isCached(ticket.target) || file.lastModified() != ticket.modified) {
            throw UpdateRejected("hash")
        }
        return ticket.target to file
    }

    fun prepare(target: ApkTarget): String {
        if (pending != null) throw UpdateRejected("busy")
        val file = own(File(directory(), "${stem(target)}.${UUID.randomUUID()}.pending.apk"))
        val part = own(File(file.path + ".part"))
        if (file.exists() || part.exists()) throw UpdateRejected("busy")
        prune(0, coldStart = false)
        if (root.usableSpace < 2 * target.bytes + 32L * 1024 * 1024) throw UpdateRejected("storage")
        pending = target to file
        return file.path
    }

    fun publish(target: ApkTarget, verify: (File) -> Unit) {
        val file = pending?.takeIf { it.first == target }?.second ?: throw UpdateRejected("invalid")
        try {
            verify(own(file))
            val ready = candidate(target)
            if (!file.renameTo(ready)) throw IOException("Cannot publish update")
            pending = null
            // Only one ready package is needed. Do not touch another writer.
            prune(0, coldStart = false, keep = ready)
        } finally {
            cancelAttempt()
        }
    }

    fun cancelAttempt() {
        val file = pending?.second ?: return
        pending = null
        own(file).delete()
        own(File(file.path + ".part")).delete()
    }

    fun discard(target: ApkTarget) {
        if (pending != null) {
            if (pending?.first != target) throw UpdateRejected("busy")
            cancelAttempt()
            return
        }
        if (handoff?.target == target) handoff = null
        val file = candidate(target)
        if (file.exists() && !file.delete()) throw IOException("Cannot remove update")
    }

    private fun expired(file: File) =
        System.currentTimeMillis() - file.lastModified() !in 0L until 86_400_000L

    fun isCached(target: ApkTarget): Boolean {
        val file = candidate(target)
        if (!file.isFile) return false
        if (!expired(file) && file.length() == target.bytes) return true
        file.delete()
        return false
    }

    fun prune(current: Long, coldStart: Boolean, keep: File? = null) {
        for (file in directory().listFiles().orEmpty()) {
            val match = pattern.matchEntire(file.name) ?: continue
            if (file == keep || file.canonicalFile != file || !file.isFile) continue
            val partial = match.groupValues[2].isNotEmpty() || match.groupValues[3].isNotEmpty()
            if (partial) {
                if (coldStart) file.delete()
            } else if (keep != null || match.groupValues[1].toLong() <= current || expired(file)) {
                file.delete()
            }
        }
    }
}
