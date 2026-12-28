package com.kajolno.TrafArch.memory

import java.io.File
import java.io.IOException
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class RecoveryFileTest {
    private fun withCheckpoint(test: (File) -> Unit) {
        val directory = Files.createTempDirectory("trafarch-recovery-").toFile()
        try {
            test(File(directory, "memory_recovery.json"))
        } finally {
            directory.listFiles()?.forEach { it.delete() }
            directory.delete()
        }
    }

    @Test fun directoryLookupIsDeferredAndRetriedAfterFailure() {
        var lookups = 0
        val recovery = RecoveryFile {
            lookups++
            throw IOException("storage unavailable")
        }
        assertEquals(0, lookups)
        assertThrows(IOException::class.java) { recovery.read() }
        assertThrows(IOException::class.java) { recovery.write("checkpoint") }
        assertThrows(IOException::class.java) { recovery.clear() }
        assertEquals(3, lookups)
    }

    @Test fun finishWriteCannotReportSuccessWithAnUncommittedCopy() = withCheckpoint { base ->
        for (suffix in listOf(".new", ".bak")) {
            val other = File(base.path + suffix)
            assertThrows(IOException::class.java) {
                writeRecoveryFile(base, 3) {
                    base.writeText(if (suffix == ".new") "old" else "new")
                    other.writeText(if (suffix == ".new") "new" else "old")
                }
            }
            check(other.delete())
        }
    }

    @Test fun finishWriteChecksTheFinalByteLength() = withCheckpoint { base ->
        val bytes = "现场".toByteArray()
        assertThrows(IOException::class.java) { writeRecoveryFile(base, bytes.size) { } }
        assertThrows(IOException::class.java) {
            writeRecoveryFile(base, bytes.size) { base.writeBytes(bytes.copyOf(3)) }
        }
        writeRecoveryFile(base, bytes.size) { base.writeBytes(bytes) }
        assertEquals("现场", base.readText())
    }

    @Test fun silentDeleteFailureIsReportedForEachAtomicFileCopy() = withCheckpoint { base ->
        for (suffix in listOf("", ".bak", ".new")) {
            val remaining = File(base.path + suffix)
            remaining.writeText("old checkpoint")
            assertThrows(IOException::class.java) {
                clearRecoveryFiles(base) { /* platform returned without removing the file */ }
            }
            assertEquals("old checkpoint", remaining.readText())
            check(remaining.delete())
        }
    }

    @Test fun clearIsIdempotentAndDoesNotCheckUnrelatedFiles() = withCheckpoint { base ->
        val sibling = File(base.path + ".other")
        sibling.writeText("independent")
        base.writeText("old checkpoint")
        clearRecoveryFiles(base) { check(base.delete()) }
        clearRecoveryFiles(base) { }
        assertEquals("independent", sibling.readText())
    }
}
