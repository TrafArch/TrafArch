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
