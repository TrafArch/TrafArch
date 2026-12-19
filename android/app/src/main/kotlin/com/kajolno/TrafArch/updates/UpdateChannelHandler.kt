package com.kajolno.TrafArch.updates

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.zip.ZipException

internal class UpdateChannelHandler(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "transit_card_analyzer/updates")
    private val installer = ApkInstaller(activity.applicationContext)
    private val notifyStatus: () -> Unit = { channel.invokeMethod("installChanged", null) }
    @Volatile private var visibility = 0L
    private var stagedVisibility = -1L
    @Volatile var resumed = false
        set(value) {
            if (value != field) visibility++
            field = value
        }
    @Volatile private var disposed = false

    init {
        UpdateWork.onChanged = notifyStatus
        channel.setMethodCallHandler(::handle)
    }

    fun dispose() {
        disposed = true
        resumed = false
        if (UpdateWork.onChanged === notifyStatus) UpdateWork.onChanged = null
        channel.setMethodCallHandler(null)
        UpdateWork.queue.execute {
            runCatching { installer.cache.cancelAttempt() }
            runCatching { installer.cancelInstall() }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "openSettings") {
            if (!resumed) return result.error("foreground", null, null)
            try {
                activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}")))
                result.success(null)
            } catch (_: Exception) {
                result.error("settings", null, null)
            }
            return
        }

        val requestedVisibility = visibility
        UpdateWork.queue.execute {
            if (disposed) return@execute
            try {
                val cache = installer.cache
                fun target() = ApkTarget.parse(call.arguments)
                fun sessionId() = call.arguments as? Int ?: throw UpdateRejected("session")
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
