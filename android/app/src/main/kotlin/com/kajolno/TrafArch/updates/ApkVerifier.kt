package com.kajolno.TrafArch.updates

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import java.io.File
import java.security.MessageDigest

internal class ApkVerifier(private val context: Context) {
    private val pm = context.packageManager
    private val sdk = Build.VERSION.SDK_INT

    @Suppress("DEPRECATION")
    private fun info(apk: File?): ApkIdentity {
        // Some archive parsers only collect certificates with the legacy flag.
        // On API 28+ never trust the legacy result: it may be a retired key.
        val flags = when {
            sdk < 28 -> PackageManager.GET_SIGNATURES
            apk == null -> PackageManager.GET_SIGNING_CERTIFICATES
            else -> PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        }
        val info: PackageInfo = if (sdk >= 33) {
            val longFlags = PackageManager.PackageInfoFlags.of(flags.toLong())
            if (apk == null) pm.getPackageInfo(context.packageName, longFlags)
            else pm.getPackageArchiveInfo(apk.path, longFlags)
        } else {
            if (apk == null) pm.getPackageInfo(context.packageName, flags)
            else pm.getPackageArchiveInfo(apk.path, flags)
        } ?: throw UpdateRejected("invalid")
        val app = info.applicationInfo ?: throw UpdateRejected("invalid")
        val signer = try {
            if (sdk >= 28) {
                val signing = info.signingInfo ?: throw UpdateRejected("certificate_unavailable")
                currentSigner(signing.hasMultipleSigners(), signing.apkContentsSigners) {
                    signing.signingCertificateHistory
                }
            } else {
                currentSigner(false, info.signatures) { null }
            }
        } catch (error: UpdateRejected) {
            // Report unsupported installed identities as unknown, not as a
            // transient read failure. Never accept a multi-signer archive.
            if (apk != null || error.code != "multiple_signers") throw error
            null
        }
        val digest = signer?.let { MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).hexDigest() }
        return ApkIdentity(
            info.packageName,
            if (sdk >= 28) info.longVersionCode else info.versionCode.toLong(),
            info.versionName, app.minSdkVersion, digest,
            app.flags and (ApplicationInfo.FLAG_DEBUGGABLE or ApplicationInfo.FLAG_TEST_ONLY) == 0 &&
                info.splitNames.isNullOrEmpty(),
        )
    }

    fun installed(): ApkIdentity = info(null)

    fun device(): Map<String, Any?> {
        val local = installed()
        val channel = local.distributionChannel
        return mapOf(
            "build" to local.code, "version" to local.version, "sdk" to sdk,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "trusted" to (channel == DistributionChannel.DIRECT),
            "distributionChannel" to channel.wireValue,
        )
    }

    fun verify(target: ApkTarget, file: File, rehash: Boolean = true) {
        if (!file.isFile || file.length() != target.bytes) throw UpdateRejected("hash")
        if (rehash) file.inputStream().use { copyChecked(it, target) }
        checkIdentity(target, installed(), info(file), sdk, Build.SUPPORTED_ABIS.toList())
        checkLibraries(file, target.abi)
    }
}
