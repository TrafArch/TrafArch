package com.kajolno.TrafArch.updates

import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.zip.ZipFile

// Same public certificate as the independently verified CNB release job.
// Never take a signing identity from the downloadable manifest.
internal const val RELEASE_SIGNER = "3b86c43104ea366997126a8d1600a34b3ccaf83c212a30159eb0853e2e1312b5"
internal const val APP_ID = "com.kajolno.TrafArch"
// Current, supplementary and previous Play app-signing certificates. None
// authorizes an APK installation; the upload certificate is RELEASE_SIGNER.
private val PLAY_SIGNERS = setOf(
    "29a89832cbf084f1ce848dadbc49f8c81620a634dc6d528f78a5fb3d047aeb2b",
    "d87d7b51e6525b04ef975290e3de03f33e47cff5bf3dad1de05de7120cb2d91a",
    "b17aefc57213223427557d37b4e015259f6036795dfbfeb0d135af0fcc646b2a",
)

internal enum class DistributionChannel(val wireValue: String) {
    DIRECT("direct"), GOOGLE_PLAY("googlePlay"), UNKNOWN("unknown");

    fun requireMethod(method: String) {
        val required = if (method == "openPlayStoreDetails") GOOGLE_PLAY else DIRECT
        if (this != required) throw UpdateRejected("unsupported_channel")
    }
}

internal val ApkIdentity.distributionChannel: DistributionChannel
    get() = when {
        name != APP_ID -> DistributionChannel.UNKNOWN
        signer == RELEASE_SIGNER -> DistributionChannel.DIRECT
        signer in PLAY_SIGNERS -> DistributionChannel.GOOGLE_PLAY
        else -> DistributionChannel.UNKNOWN
    }

internal fun openPlayDetails(launch: (uri: String, packageName: String?) -> Boolean): String = when {
    launch("market://details?id=$APP_ID", "com.android.vending") -> "store"
    launch("https://play.google.com/store/apps/details?id=$APP_ID", null) -> "web"
    else -> "unavailable"
}

internal val releaseAbis = setOf("arm64-v8a", "armeabi-v7a", "x86_64")
internal class UpdateRejected(val code: String) : Exception(code)

internal data class ApkTarget(
    val version: String,
    val build: Int,
    val minSdk: Int,
    val abi: String,
    val bytes: Long,
    val sha256: String,
) {
    companion object {
        fun parse(input: Any?): ApkTarget {
            val args = input as? Map<*, *> ?: throw UpdateRejected("invalid")
            fun positive(key: String): Int {
                val number = args[key]
                if (number !is Int || number < 1) throw UpdateRejected("invalid")
                return number
            }
            val version = args["version"] as? String ?: throw UpdateRejected("invalid")
            val abi = args["abi"] as? String ?: throw UpdateRejected("invalid")
            val hash = args["sha256"] as? String ?: throw UpdateRejected("invalid")
            val size = positive("bytes")
            val build = positive("build")
            if (!version.matches(Regex("[0-9A-Za-z.-]{1,128}")) || build > 2_100_000_000 ||
                size > 256 * 1024 * 1024 || !hash.matches(Regex("[0-9a-f]{64}")) ||
                (abi != "universal" && abi !in releaseAbis)
            ) throw UpdateRejected("invalid")
            return ApkTarget(version, build, positive("minSdk"), abi, size.toLong(), hash)
        }
    }
}

internal data class ApkIdentity(
    val name: String,
    val code: Long,
    val version: String?,
    val minSdk: Int,
    val signer: String?,
    val release: Boolean,
)

// Only use the last (current) history entry when the current array is absent.
// A nonmatching or multi-signer result must never fall back to an older key.
internal fun <T : Any> currentSigner(multiple: Boolean, current: Array<out T>?, history: () -> Array<out T>?): T {
    if (multiple || (current?.size ?: 0) > 1) throw UpdateRejected("multiple_signers")
    return current?.singleOrNull() ?: history()?.lastOrNull() ?: throw UpdateRejected("certificate_unavailable")
}

internal fun checkIdentity(
    target: ApkTarget, local: ApkIdentity, apk: ApkIdentity,
    sdk: Int, abis: List<String>,
) {
    if (local.name != APP_ID || apk.name != APP_ID) throw UpdateRejected("package_name")
    if (local.signer == null || apk.signer == null) throw UpdateRejected("certificate_unavailable")
    if (local.signer != RELEASE_SIGNER) throw UpdateRejected("installed_signer")
    if (apk.signer != RELEASE_SIGNER) throw UpdateRejected("signer")
    if (!apk.release ||
        apk.code != target.build.toLong() || apk.version != target.version ||
        apk.minSdk != target.minSdk
    ) throw UpdateRejected("invalid")
    if (apk.code <= local.code) throw UpdateRejected("stale")
    val supported = if (target.abi == "universal") abis.any { it in releaseAbis } else target.abi in abis
    if (sdk < apk.minSdk || !supported) throw UpdateRejected("incompatible")
}

internal fun checkLibraries(apk: File, abi: String) {
    val expected = if (abi == "universal") releaseAbis else setOf(abi)
    ZipFile(apk).use { zip ->
        val found = mutableSetOf<String>()
        val library = Regex("lib/([^/]+)/[^/]+\\.so")
        for (entry in zip.entries()) {
            val arch = library.matchEntire(entry.name)?.groupValues?.get(1) ?: continue
            if (arch !in expected || !found.add(entry.name)) throw UpdateRejected("invalid")
        }
        for (arch in expected) {
            for (name in listOf("libapp.so", "libflutter.so")) {
                if ((zip.getEntry("lib/$arch/$name")?.size ?: 0L) < 1) throw UpdateRejected("incompatible")
            }
        }
    }
}

internal fun ByteArray.hexDigest() = joinToString("") { "%02x".format(it) }

// Check the exact bytes written to the session, including after a permission round trip.
internal fun copyChecked(input: InputStream, target: ApkTarget, out: OutputStream? = null) {
    val digest = MessageDigest.getInstance("SHA-256")
    val block = ByteArray(64 * 1024)
    var count = 0L
    while (true) {
        val read = input.read(block)
        if (read < 0) break
        count += read
        if (count > target.bytes) throw UpdateRejected("hash")
        digest.update(block, 0, read)
        out?.write(block, 0, read)
    }
    if (count != target.bytes || digest.digest().hexDigest() != target.sha256) throw UpdateRejected("hash")
}

internal val terminalResults = setOf("success", "aborted", "storage", "blocked", "invalid",
    "incompatible", "conflict", "failed", "verification")

internal fun canAbandonInstall(stage: String, state: String): Boolean =
    (stage == "pending" && (state == "confirm" || state == "lost")) ||
        (stage == "launched" && state == "waiting")

// null means a successful query found no matching session. Query failures propagate.
internal fun recoverInstall(
    stage: String, current: Long, target: Int, sealed: Boolean?, hasConfirmation: Boolean,
): String = when {
    current >= target -> if (current == target.toLong()) "installed" else "superseded"
    // A successful receipt may precede visibility of the replacement package.
    // Only the installed identity checked above establishes a completed update.
    stage in terminalResults && stage != "success" -> stage
    sealed == null -> "ended"
    !sealed -> "incomplete"
    stage == "pending" -> if (hasConfirmation) "confirm" else "lost"
    else -> "waiting"
}
