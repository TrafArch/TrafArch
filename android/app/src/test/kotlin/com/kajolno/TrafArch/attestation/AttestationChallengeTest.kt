package com.kajolno.TrafArch.attestation

import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AttestationChallengeTest {
    @Test
    fun decodesExactlyTheOriginal32Bytes() {
        val bytes = ByteArray(32) { (255 - it).toByte() }
        val challenge = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        assertArrayEquals(bytes, decodeAttestationChallenge(challenge))
    }

    @Test
    fun rejectsWrongLengthAlphabetAndNonCanonicalPaddingBits() {
        val valid = "A".repeat(43)
        listOf(valid.dropLast(1), "A$valid", "$valid=", "+${valid.drop(1)}", "\n$valid", "${valid.dropLast(1)}B")
            .forEach { assertNull(decodeAttestationChallenge(it)) }
    }
}
