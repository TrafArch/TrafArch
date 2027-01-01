package com.kajolno.TrafArch.updates

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.*
import org.junit.Test

class UpdatePolicyTest {
    private val certificate = "3b86c43104ea366997126a8d1600a34b3ccaf83c212a30159eb0853e2e1312b5"
    private val digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private val args = mapOf(
        "version" to "2.0.0-beta.5", "build" to 2338, "abi" to "arm64-v8a",
        "minSdk" to 26, "bytes" to 3, "sha256" to digest,
    )
    private val candidate = ApkIdentity("com.kajolno.TrafArch", 2338L, "2.0.0-beta.5", 26, certificate, true)
    private val installed = candidate.copy(code = 2337)
    private val target = ApkTarget.parse(args)

    @Test fun onlyExactCurrentAppCertificatesSelectAnUpdateChannel() {
        assertEquals("direct", installed.distributionChannel.wireValue)
        val play = listOf(
            "29:A8:98:32:CB:F0:84:F1:CE:84:8D:AD:BC:49:F8:C8:16:20:A6:34:DC:6D:52:8F:78:A5:FB:3D:04:7A:EB:2B",
            "D8:7D:7B:51:E6:52:5B:04:EF:97:52:90:E3:DE:03:F3:3E:47:CF:F5:BF:3D:AD:1D:E0:5D:E7:12:0C:B2:D9:1A",
            "B1:7A:EF:C5:72:13:22:34:27:55:7D:37:B4:E0:15:25:9F:60:36:79:5D:FB:FE:B0:D1:35:AF:0F:CC:64:6B:2A",
        ).map { it.replace(":", "").lowercase() }
        for (key in play) {
            val split = installed.copy(signer = key, release = false)
            assertEquals("googlePlay", split.distributionChannel.wireValue)
            assertEquals("unknown", split.copy(name = "other").distributionChannel.wireValue)
            assertThrows(UpdateRejected::class.java) {
                checkIdentity(target, split, candidate, 37, listOf("arm64-v8a"))
            }
            assertThrows(UpdateRejected::class.java) {
                checkIdentity(target, installed, candidate.copy(signer = key), 37, listOf("arm64-v8a"))
            }
        }
        val rotated = currentSigner(false, arrayOf(digest)) { play.toTypedArray() }
        for (key in listOf(null, rotated, play.first().dropLast(1), certificate.take(8))) {
            assertEquals("unknown", installed.copy(signer = key).distributionChannel.wireValue)
        }
        assertThrows(UpdateRejected::class.java) { currentSigner(true, play.toTypedArray()) { null } }
    }

    @Test fun onlyPlayMayLaunchStoreAndOnlyDirectMayRunApkOperations() {
        for (channel in DistributionChannel.entries) {
            for (method in listOf("claimColdStart", "prepare", "inspect", "cached", "prepareInstaller",
                "openInstaller", "canInstall", "openSettings", "status", "stageInstall", "submit",
                "confirm", "abandon", "openPlayStoreDetails")) {
                val permitted = if (method == "openPlayStoreDetails") DistributionChannel.GOOGLE_PLAY
                    else DistributionChannel.DIRECT
                if (channel == permitted) channel.requireMethod(method)
                else assertEquals("unsupported_channel", assertThrows(UpdateRejected::class.java) {
                    channel.requireMethod(method)
                }.code)
            }
        }
    }

    @Test fun playDetailsTargetsTheStoreThenOnlyTheOfficialWebListing() {
        val market = "market://details?id=com.kajolno.TrafArch" to "com.android.vending"
        val web = "https://play.google.com/store/apps/details?id=com.kajolno.TrafArch" to null
        for (expected in listOf("store", "web", "unavailable")) {
            val attempts = mutableListOf<Pair<String, String?>>()
            val result = openPlayDetails { uri, name ->
                attempts.add(uri to name)
                expected == if (attempts.size == 1) "store" else "web"
            }
            assertEquals(expected, result)
            assertEquals(if (expected == "store") listOf(market) else listOf(market, web), attempts)
        }
    }

    @Test fun currentCertificateDoesNotRequireHistoryOrAcceptRetiredKeys() {
        val actual = currentSigner(false, arrayOf(certificate)) { fail("unexpected history read"); null }
        checkIdentity(target, installed, candidate.copy(signer = actual), 28, listOf("arm64-v8a"))
        assertEquals(certificate, currentSigner(false, emptyArray()) { arrayOf("old", certificate) })
        for (key in listOf(
            currentSigner(false, arrayOf("different")) { arrayOf(certificate) },
            currentSigner(false, null) { arrayOf(certificate, "different") },
        )) {
            val error = assertThrows(UpdateRejected::class.java) {
                checkIdentity(target, installed, candidate.copy(signer = key), 37, listOf("arm64-v8a"))
            }
            assertEquals("signer", error.code)
        }
    }

    @Test fun unavailableAndMultipleCertificatesFailClosed() {
        assertEquals("certificate_unavailable", assertThrows(UpdateRejected::class.java) {
            currentSigner<String>(false, null) { null }
        }.code)
        for ((multiple, keys) in listOf(true to arrayOf(certificate), false to arrayOf(certificate, "other"))) {
            assertEquals("multiple_signers", assertThrows(UpdateRejected::class.java) {
                currentSigner(multiple, keys) { arrayOf(certificate) }
            }.code)
        }
    }

    @Test fun onlyTheExpectedNewerOriginalPackageCanBeInstalled() {
        checkIdentity(target, installed, candidate, 37, listOf("arm64-v8a"))
        val bad = listOf(
            candidate.copy(name = "com.kajolno.trafarch"), candidate.copy(code = 2339),
            candidate.copy(signer = "a".repeat(64)), candidate.copy(version = "2.0.0"),
            candidate.copy(minSdk = 27), candidate.copy(release = false),
        )
        bad.forEach {
            assertThrows(UpdateRejected::class.java) { checkIdentity(target, installed, it, 37, listOf("arm64-v8a")) }
        }
        listOf(candidate, candidate.copy(code = 2340), installed.copy(signer = null)).forEach {
            assertThrows(UpdateRejected::class.java) { checkIdentity(target, it, candidate, 37, listOf("arm64-v8a")) }
        }
        assertThrows(UpdateRejected::class.java) { checkIdentity(target, installed, candidate, 25, listOf("arm64-v8a")) }
        assertThrows(UpdateRejected::class.java) { checkIdentity(target, installed, candidate, 37, listOf("x86_64")) }
    }

    @Test fun rejectsPathsAndUnboundedTargets() {
        for ((key, value) in listOf("sha256" to "../bad", "abi" to "x86", "bytes" to -1,
            "bytes" to 268435457, "version" to "3/", "build" to 0x100000001L, "minSdk" to 0)) {
            assertThrows(UpdateRejected::class.java) { ApkTarget.parse(args + (key to value)) }
        }
    }

    @Test fun sessionBytesAreCheckedEvenAfterLocalVerification() {
        val output = ByteArrayOutputStream()
        copyChecked("abc".byteInputStream(), target, output)
        assertArrayEquals("abc".toByteArray(), output.toByteArray())
        for (value in listOf("ab","abd","abcd")) {
            assertThrows(UpdateRejected::class.java) { copyChecked(value.byteInputStream(), target, output) }
        }
    }

    @Test fun universalRequiresExactlyThreeCompleteFlutterAbis() {
        val file = File.createTempFile("libraries", ".zip")
        fun put(abis: List<String>, missing: Boolean = false) {
            ZipOutputStream(file.outputStream()).use { out ->
                for (abi in abis) {
                    out.putNextEntry(ZipEntry("lib/$abi/libapp.so"))
                    out.write(1)
                    if (!missing) {
                        out.putNextEntry(ZipEntry("lib/$abi/libflutter.so"))
                        out.write(2)
                    }
                }
            }
        }
        try {
            put(listOf("arm64-v8a"))
            checkLibraries(file, "arm64-v8a")
            assertThrows(UpdateRejected::class.java) { checkLibraries(file, "universal") }
            put(listOf("arm64-v8a", "armeabi-v7a", "x86_64"))
            checkLibraries(file, "universal")
            assertThrows(UpdateRejected::class.java) { checkLibraries(file, "arm64-v8a") }
            put(listOf("x86_64"), missing = true)
            assertThrows(UpdateRejected::class.java) { checkLibraries(file, "x86_64") }
        } finally {
            file.delete()
        }
    }

    @Test fun neverRecommitWhenConfirmationWasLostOrTheInstallIsSealed() {
        assertEquals("installed", recoverInstall("submitted",2338,2338,null,false))
        assertEquals("superseded", recoverInstall("submitted",2339,2338,null,false))
        assertEquals("incomplete", recoverInstall("writing",2337,2338,false,false))
        assertEquals("incomplete", recoverInstall("prepared",2337,2338,false,false))
        assertEquals("waiting", recoverInstall("committing",2337,2338,true,false))
        assertEquals("confirm", recoverInstall("pending",2337,2338,true,true))
        assertEquals("lost", recoverInstall("pending",2337,2338,true,false))
        assertEquals("waiting", recoverInstall("launched",2337,2338,true,false))
        assertEquals("ended", recoverInstall("submitted",2337,2338,null,false))
        assertEquals("aborted", recoverInstall("aborted",2337,2338,null,false))
        assertEquals("waiting", recoverInstall("success",2337,2338,true,false))
        assertEquals("ended", recoverInstall("success",2337,2338,null,false))
        assertEquals("installed", recoverInstall("success",2338,2338,null,false))
        assertEquals("superseded", recoverInstall("success",2340,2338,null,false))
    }

    @Test fun onlyUserConfirmationSessionsOfferExplicitCancellation() {
        for (hasIntent in listOf(true, false)) {
            val state = recoverInstall("pending", 2337, 2338, true, hasIntent)
            assertTrue(canAbandonInstall("pending", state))
        }
        assertTrue(canAbandonInstall("launched", "waiting"))
        for (stage in listOf("writing", "prepared", "committing", "submitted", "success")) {
            assertFalse(canAbandonInstall(stage, "waiting"))
        }
        for (state in listOf("installed", "superseded", "ended", "aborted", "incomplete")) {
            assertFalse(canAbandonInstall("pending", state))
        }
    }

    @Test fun unusedCacheAndCancellationDoNotResolveTheDirectory() {
        val cache = UpdateCache { throw AssertionError("unused cache must not access storage") }
        cache.cancelInstaller()
        cache.cancelAttempt()
        assertThrows(UpdateRejected::class.java) { cache.takeInstaller("unknown") }
    }

    @Test fun cacheRetriesAStorageFailureAndReusesItsResolvedRoot() {
        val dir = java.nio.file.Files.createTempDirectory("updates").toFile()
        try {
            var lookups = 0
            val cache = UpdateCache {
                if (++lookups == 1) throw IOException("storage unavailable")
                dir
            }
            assertEquals(0, lookups)
            assertThrows(IOException::class.java) { cache.prune(0, coldStart = true) }
            cache.cancelAttempt()
            assertEquals(1, lookups)
            val apk = cache.candidate(target).apply { writeText("abc") }
            assertEquals(File(dir.canonicalFile, "trafarch_updates"), apk.parentFile)
            assertTrue(cache.isCached(target))
            assertEquals(2, lookups)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun coldStartCleanupOnlyTouchesRecognizedPrivateFiles() {
        val dir = java.nio.file.Files.createTempDirectory("updates").toFile()
        try {
            val cache = UpdateCache(dir)
            val fresh = cache.candidate(target).apply { writeText("abc") }
            val part = File(fresh.path + ".part").apply { writeText("a") }
            val foreign = File(fresh.parentFile, "unrelated.apk").apply { writeText("keep") }
            val old = cache.candidate(target.copy(build = 2250)).apply { writeText("abc") }
            cache.prune(2337, coldStart = true)
            assertTrue(fresh.exists())
            assertTrue(foreign.exists())
            assertFalse(old.exists())
            assertFalse(part.exists())
            assertTrue(cache.isCached(target))
            fresh.setLastModified(System.currentTimeMillis() - 86_401_000)
            assertFalse(cache.isCached(target))
            fresh.writeText("abc")
            cache.prune(2338, coldStart = true)
            assertFalse(fresh.exists())
            assertTrue(foreign.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun unfinishedDownloadsCannotBecomeReadyOrEraseAnotherEnginesAttempt() {
        val dir = java.nio.file.Files.createTempDirectory("updates").toFile()
        try {
            val old = UpdateCache(dir)
            val newer = UpdateCache(dir)
            val first = File(old.prepare(target)).apply { writeText("abc") }
            assertFalse(old.isCached(target))
            val second = File(newer.prepare(target)).apply { writeText("abc") }
            assertNotEquals(first, second)
            old.discard(target)
            assertFalse(first.exists())
            assertTrue(second.exists())
            assertThrows(UpdateRejected::class.java) {
                newer.publish(target.copy(abi = "universal")) { fail("wrong target") }
            }
            newer.publish(target) { assertEquals("abc", it.readText()) }
            assertFalse(second.exists())
            assertTrue(newer.isCached(target))
            assertFalse(newer.isCached(target.copy(abi = "universal")))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun failedVerificationAndProcessDeathLeaveNoReadyPackage() {
        val dir = java.nio.file.Files.createTempDirectory("updates").toFile()
        try {
            val cache = UpdateCache(dir)
            val bad = File(cache.prepare(target)).apply { writeText("bad") }
            assertThrows(UpdateRejected::class.java) {
                cache.publish(target) { throw UpdateRejected("signer") }
            }
            assertFalse(bad.exists())
            assertFalse(cache.isCached(target))
            val left = File(cache.prepare(target))
            val part = File(left.path + ".part").apply { writeText("a") }
            UpdateCache(dir).prune(2337, coldStart = true)
            assertFalse(part.exists())
            assertFalse(cache.isCached(target))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun staleAndSpoofedReceiptsDoNotOwnAnInstall() {
        val record = InstallRecord(40, 2338, "own-token", "submitted", digest)
        assertTrue(record.accepts(40, "own-token"))
        assertTrue(record.accepts(40, "own-token", pending = true))
        assertTrue(record.copy(stage = "committing").accepts(40, "own-token", pending = true))
        for (stage in listOf("writing", "pending", "launched", "success", "aborted")) {
            assertFalse(record.copy(stage = stage).accepts(40, "own-token", pending = true))
        }
        assertTrue(record.copy(stage = "launched").accepts(40, "own-token"))
        assertFalse(record.accepts(41, "own-token"))
        assertFalse(record.accepts(40, "old-token"))
        assertFalse(record.copy(stage = "aborted").accepts(40, "own-token"))
        assertFalse(record.copy(stage = "success").accepts(40, "own-token"))
    }

    @Test fun onlyFreshVerifiedCacheFilesCanBeHandedToAnotherAppOnce() {
        val dir = java.nio.file.Files.createTempDirectory("installer").toFile()
        try {
            val cache = UpdateCache(dir)
            val file = cache.candidate(target).apply { writeText("abc") }
            fun prepare() = cache.prepareInstaller(target) { apk ->
                apk.inputStream().use { copyChecked(it, target) }
            }
            val token = prepare()
            assertThrows(UpdateRejected::class.java) { cache.takeInstaller("wrong") }
            assertEquals(target to file, cache.takeInstaller(token))
            assertThrows(UpdateRejected::class.java) { cache.takeInstaller(token) }
            val cancelled = prepare()
            cache.cancelInstaller(cancelled)
            assertThrows(UpdateRejected::class.java) { cache.takeInstaller(cancelled) }
            assertTrue(file.exists())
            val changed = prepare()
            file.writeText("bad")
            file.setLastModified(System.currentTimeMillis() - 120_000)
            assertThrows(UpdateRejected::class.java) { cache.takeInstaller(changed) }
            assertThrows(UpdateRejected::class.java) { prepare() }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun rejectingAnInstallerHandoffDoesNotPublishUnverifiedDownloads() {
        val dir = java.nio.file.Files.createTempDirectory("installer").toFile()
        try {
            val cache = UpdateCache(dir)
            val partial = File(cache.prepare(target)).apply { writeText("abc") }
            assertThrows(UpdateRejected::class.java) {
                cache.prepareInstaller(target) { fail("must not expose a pending APK") }
            }
            assertTrue(partial.exists())
            cache.publish(target) { }
            val first = cache.prepareInstaller(target) { }
            val second = cache.prepareInstaller(target) { }
            assertNotEquals(first, second)
            cache.cancelInstaller(first)
            assertThrows(UpdateRejected::class.java) { cache.takeInstaller(first) }
            cache.discard(target)
            assertThrows(UpdateRejected::class.java) { cache.takeInstaller(second) }
        } finally {
            dir.deleteRecursively()
        }
    }
}
