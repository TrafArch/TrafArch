package com.kajolno.TrafArch.updates

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.ZipException

internal class UpdateChannelHandler(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "transit_card_analyzer/updates")
    private val installer = ApkInstaller(activity.applicationContext)
    private val notifyStatus: () -> Unit = { channel.invokeMethod("installChanged", null) }
    @Volatile private var visibility = 0L
    private var stagedVisibility = -1L
    private var playLaunchVisibility = -1L // Main thread only.
    private var external: Pair<Int, MethodChannel.Result>? = null // Main thread only.
    @Volatile var resumed = false
        set(value) {
            if (value == field) return
            visibility++
            field = value
            // Android normally delivers onActivityResult before onResume.
            // A handler returning without a result must never trigger fallback.
            if (value && !disposed) finishExternal("returned")
        }
    @Volatile private var disposed = false

    init {
        UpdateWork.onChanged = notifyStatus
        channel.setMethodCallHandler(::handle)
    }

    fun dispose() {
        disposed = true
        resumed = false
        external = null
        if (UpdateWork.onChanged === notifyStatus) UpdateWork.onChanged = null
        channel.setMethodCallHandler(null)
        UpdateWork.queue.execute {
            installer.cache.cancelInstaller()
            runCatching { installer.cache.cancelAttempt() }
            runCatching { installer.cancelInstall() }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val requestedVisibility = visibility
        UpdateWork.queue.execute {
            if (disposed) return@execute
            try {
                // Only identity lookup and cleanup of an in-flight operation
                // may run without a verified distribution channel.
                when (call.method) {
                    "device", "cancelDownload", "cancelInstaller", "cancelInstall", "discard" -> Unit
                    else -> installer.verifier.installed().distributionChannel.requireMethod(call.method)
                }
                val cache = installer.cache
                fun target() = ApkTarget.parse(call.arguments)
                fun sessionId() = call.arguments as? Int ?: throw UpdateRejected("session")
                fun token() = call.arguments as? String ?: throw UpdateRejected("invalid")
                val answer: Any? = when (call.method) {
                    "claimColdStart" -> {
                        val claimed = UpdateWork.claimed.compareAndSet(false, true)
                        if (claimed) {
                            // An unavailable cache must not stop a version check.
                            runCatching { cache.prune(installer.verifier.installed().code, coldStart = true) }
                        }
                        claimed
                    }
                    "device" -> installer.verifier.device()
                    "openSettings", "openPlayStoreDetails" -> {
                        UpdateWork.main.post { launchDetails(call.method, requestedVisibility, result) }
                        return@execute
                    }
                    "prepare" -> {
                        if (installer.status()["state"] in listOf("confirm", "lost", "waiting")) {
                            throw UpdateRejected("busy")
                        }
                        cache.prepare(target())
                    }
                    "cancelDownload" -> {
                        cache.cancelAttempt()
                        null
                    }
                    "discard" -> {
                        cache.discard(target())
                        null
                    }
                    "inspect" -> {
                        val target = target()
                        cache.publish(target) { installer.verifier.verify(target, it) }
                        true
                    }
                    "cached" -> {
                        val target = target()
                        if (!cache.isCached(target)) false
                        else {
                            val file = cache.candidate(target)
                            try {
                                installer.verifier.verify(target, file)
                                true
                            } catch (error: Exception) {
                                file.delete()
                                throw error
                            }
                        }
                    }
                    "prepareInstaller" -> {
                        if (!resumed || visibility != requestedVisibility) throw UpdateRejected("foreground")
                        stagedVisibility = requestedVisibility
                        installer.prepareInstaller(target())
                    }
                    "cancelInstaller" -> {
                        cache.cancelInstaller(token())
                        null
                    }
                    "openInstaller" -> {
                        val expected = stagedVisibility
                        val intent = installer.installerIntent(token())
                        UpdateWork.main.post { launchInstaller(expected, intent, result) }
                        return@execute
                    }
                    "canInstall" -> activity.packageManager.canRequestPackageInstalls()
                    "stageInstall" -> {
                        stagedVisibility = requestedVisibility
                        installer.stage(target()) { !disposed && resumed && visibility == requestedVisibility }
                    }
                    "cancelInstall" -> {
                        installer.cancelInstall(sessionId())
                        null
                    }
                    "submit" -> installer.submit(sessionId()) {
                        !disposed && resumed && visibility == stagedVisibility
                    }
                    "status" -> installer.status()
                    "abandon" -> {
                        installer.abandon(sessionId())
                        null
                    }
                    "confirm" -> {
                        val id = sessionId()
                        val intent = installer.takeConfirmation(id)
                        UpdateWork.main.post { launchConfirmation(id, intent, result) }
                        return@execute
                    }
                    else -> {
                        UpdateWork.main.post { if (!disposed) result.notImplemented() }
                        return@execute
                    }
                }
                UpdateWork.main.post { if (!disposed) result.success(answer) }
            } catch (error: Exception) {
                val code = when (error) {
                    is UpdateRejected -> error.code
                    is SecurityException -> "blocked"
                    is ZipException -> "invalid"
                    is IOException -> "storage"
                    else -> "failed"
                }
                UpdateWork.main.post { if (!disposed) result.error(code, null, null) }
            }
        }
    }

    private fun launchDetails(method: String, expected: Long, result: MethodChannel.Result) {
        if (disposed) return
        if (!resumed || visibility != expected || activity.isFinishing || activity.isDestroyed) {
            return result.error("foreground", null, null)
        }
        if (method == "openSettings") {
            try {
                activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}")))
                result.success(null)
            } catch (_: Exception) {
                result.error("settings", null, null)
            }
            return
        }
        if (playLaunchVisibility == expected) return result.error("busy", null, null)
        val outcome = openPlayDetails { uri, packageName ->
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uri))
            if (packageName != null) intent.setPackage(packageName)
            else intent.addCategory(Intent.CATEGORY_BROWSABLE)
            try {
                activity.startActivity(intent)
                true
            } catch (_: RuntimeException) {
                false
            }
        }
        if (outcome != "unavailable") playLaunchVisibility = expected
        result.success(outcome)
    }

    @Suppress("DEPRECATION")
    private fun launchInstaller(expected: Long, intent: Intent, result: MethodChannel.Result) {
        if (disposed) return
        if (!resumed || visibility != expected || activity.isFinishing || activity.isDestroyed) {
            return result.error("foreground", null, null)
        }
        if (external != null) return result.error("busy", null, null)
        val code = requestCodes.getAndUpdate { if (it >= 0x3fff) 0x3000 else it + 1 }
        external = code to result
        try {
            // Keep the calling Activity visible to the installer. No forced
            // chooser, hard-coded handler or substitute installer identity.
            activity.startActivityForResult(intent, code)
        } catch (error: Exception) {
            external = null
            val reason = when (error) {
                is ActivityNotFoundException, is SecurityException -> "installer_unavailable"
                else -> "failed"
            }
            result.error(reason, null, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int) {
        if (requestCode != external?.first) return
        finishExternal(when (resultCode) {
            Activity.RESULT_CANCELED -> "cancelled"
            Activity.RESULT_FIRST_USER -> "failed"
            else -> "returned"
        })
    }

    private fun finishExternal(outcome: String) {
        val pending = external ?: return
        external = null
        pending.second.success(outcome)
    }

    // Keep codes separate from file export, QR, and archive requests. Late
    // results from a disposed Flutter engine cannot finish a new request.
    companion object { private val requestCodes = AtomicInteger(0x3000) }

    private fun launchConfirmation(id: Int, intent: Intent, result: MethodChannel.Result) {
        if (!disposed && resumed && !activity.isFinishing && !activity.isDestroyed) {
            try {
                activity.startActivity(intent)
                result.success(null)
                return
            } catch (_: Exception) {
                // Retain the genuine system intent for an explicit user retry.
            }
        }
        UpdateWork.queue.execute { runCatching { installer.restoreConfirmation(id, intent) } }
        if (!disposed) result.error(if (resumed) "session" else "foreground", null, null)
    }
}
