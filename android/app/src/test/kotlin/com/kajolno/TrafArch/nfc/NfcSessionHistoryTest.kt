package com.kajolno.TrafArch.nfc

import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class NfcSessionHistoryTest {
    @Test fun continuousAcceptedIdsNeedOneRangeAndNoTemporaryFile() {
        val directory = Files.createTempDirectory("nfc-id-test")
        try {
            NfcSessionHistory<String> { directory }.use { history ->
                val source = NfcSessionIds()
                val first = source.next()
                assertTrue(history.add(first))
                repeat(20000) {
                    val id = source.next()
                    assertTrue(history.add(id))
                    assertEquals("pending", history.retire(id) { "pending" })
                    history.settle(id, success = true)
                }
                assertTrue(history.unresolved.isEmpty())
                val last = source.next()
                assertTrue(history.add(last))
                assertFalse(history.add(first))
                assertTrue(last in history)
                assertFalse(source.next() in history)
                assertEquals(1, history.memoryEntries)
                assertFalse(history.spilled)
            }
        } finally { Files.delete(directory) }
    }

    @Test fun repeatedStopsJoinUnfinishedWorkAndKeepFailedClosuresRetryable() {
        val ids = NfcSessionIds()
        NfcSessionHistory<String> { error("no disk expected") }.use { history ->
            val old = ids.next()
            val current = ids.next()
            assertTrue(history.add(old))
            assertEquals("first close", history.retire(old) { "first close" })
            assertTrue(history.add(current))
            assertFalse(history.add(old))
            assertEquals("first close", history.retire(old) { error("duplicate close work") })
            history.settle(old, success = false)
            assertEquals("first close", history.unresolved[old])
            history.settle(old, success = true)
            assertFalse(old in history.unresolved)
            assertTrue(old in history)
            assertFalse(history.add(old))
            assertFalse("never-started" in history)
            assertTrue(current in history)
        }
    }

    @Test fun unorderedScopesAndLegacyIdsKeepExactMembershipAfterSpilling() {
        val directory = Files.createTempDirectory("nfc-id-test")
        try {
            NfcSessionHistory<String> { directory }.use { history ->
                val ids = NfcSessionIds()
                val sequences = List(400) { ids.next() }
                sequences.filterIndexed { i, _ -> i % 2 == 0 }.reversed().forEach {
                    assertTrue(history.add(it))
                }
                assertFalse(sequences[1] in history)
                assertTrue(history.add(sequences[1]))
                assertFalse(history.add(sequences[0]))
                val unusual = (0..1500).map { "旧会话:🚃/$it" } +
                    listOf("Case", "case", "a".repeat(700), "0", "00") +
                    List(200) { NfcSessionIds().next() }
                for (id in unusual) assertTrue(history.add(id))
                assertTrue(history.spilled)
                for (id in unusual.reversed()) {
                    assertTrue(id in history)
                    assertFalse(history.add(id))
                }
                assertFalse("旧会话:🚃/1501" in history)
                assertFalse(sequences.last() in history)
                assertTrue(history.memoryEntries <= 256)
            }
            Files.list(directory).use { assertEquals(0, it.count()) }
        } finally { Files.delete(directory) }
    }
}
