package com.kajolno.TrafArch.attestation

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.UUID

internal class AndroidKeyAttestationHandler(messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger,
        "transit_card_analyzer/android_key_attestation",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "createExchangePayload") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val challenge = (call.arguments as? Map<*, *>)?.get("challenge") as? String
            val challengeBytes = challenge?.let(::decodeAttestationChallenge)
            if (challenge == null || challengeBytes == null) {
                result.error("INVALID_CHALLENGE", "Expected a 32-byte unpadded base64url challenge.", null)
                return@setMethodCallHandler
            }
            val payload = try {
                createExchangePayload(challenge, challengeBytes)
            } catch (_: Exception) {
                result.error("ATTESTATION_FAILED", "Android Keystore could not complete attestation.", null)
                return@setMethodCallHandler
            }
            result.success(payload)
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)

    private fun createExchangePayload(challenge: String, challengeBytes: ByteArray): Map<String, Any> {
        val keyStore = KeyStore.getInstance(ANDROID_KEY_STORE).apply { load(null) }
        val alias = "trafarch-attestation-${UUID.randomUUID()}"
        try {
            val key = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, ANDROID_KEY_STORE)
                .apply {
                    initialize(
                        KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                            .setDigests(KeyProperties.DIGEST_SHA256)
                            .setAttestationChallenge(challengeBytes)
                            .build(),
                    )
                }.generateKeyPair()
            // Android Keystore returns the leaf certificate first. The server validates
            // the chain, challenge extension, and hardware security level.
            val chain = requireNotNull(keyStore.getCertificateChain(alias))
            check(chain.isNotEmpty())
            val proof = Signature.getInstance("SHA256withECDSA").run {
                initSign(key.private)
                update(challenge.toByteArray(Charsets.UTF_8))
                sign()
            }
            val base64 = Base64.getEncoder()
            return mapOf(
                "challenge" to challenge,
                "certificateChain" to chain.map { base64.encodeToString(it.encoded) },
                "proof" to base64.encodeToString(proof),
            )
        } finally {
            // A cleanup failure also fails the exchange rather than reporting success.
            keyStore.deleteEntry(alias)
        }
    }

    private companion object {
        const val ANDROID_KEY_STORE = "AndroidKeyStore"
    }
}

internal fun decodeAttestationChallenge(challenge: String): ByteArray? {
    // 32 bytes use 43 unpadded characters. Re-encoding rejects nonzero padding bits.
    if (!Regex("[A-Za-z0-9_-]{43}").matches(challenge)) return null
    val decoded = Base64.getUrlDecoder().decode(challenge)
    return decoded.takeIf { Base64.getUrlEncoder().withoutPadding().encodeToString(it) == challenge }
}
