package com.kajolno.TrafArch.updates

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** All record and PackageInstaller operations, including broadcast receipts,
 * share this queue even while an Activity or Flutter engine is being replaced. */
internal object UpdateWork {
    val queue = Executors.newSingleThreadExecutor()
    val main = Handler(Looper.getMainLooper())
    val claimed = AtomicBoolean()
    var confirmation: Pair<String, Intent>? = null // Never serialize a system intent.
    var preparedToken: String? = null // A live engine is rechecking business state.
    var onChanged: (() -> Unit)? = null // Main thread only.
}

internal const val INSTALL_RESULT = "com.kajolno.TrafArch.UPDATE_RESULT"

internal class ApkInstaller(private val context: Context) {
    // Registered on the main thread. Only UpdateWork.queue uses these resources.
    val verifier by lazy(LazyThreadSafetyMode.NONE) { ApkVerifier(context) }
    val cache = UpdateCache { context.cacheDir }
    private val installer by lazy(LazyThreadSafetyMode.NONE) { context.packageManager.packageInstaller }
    private var prepared: InstallRecord? = null

    private fun session(record: InstallRecord): PackageInstaller.SessionInfo? {
        val info = installer.getSessionInfo(record.id)
            ?: installer.mySessions.firstOrNull { it.sessionId == record.id } ?: return null
        if (info.installerPackageName != context.packageName ||
            (info.appPackageName != null && info.appPackageName != APP_ID)
        ) throw UpdateRejected("session")
        return info
    }

    private fun release(record: InstallRecord) {
        if (UpdateWork.confirmation?.first == record.token) UpdateWork.confirmation = null
        InstallRecord.clear(context)
    }

    private fun trustedInstalled() = verifier.installed().also {
        if (it.name != APP_ID) throw UpdateRejected("package_name")
        if (it.signer != RELEASE_SIGNER) throw UpdateRejected("installed_signer")
    }

    fun status(): Map<String, Any> {
        val record = InstallRecord.load(context) ?: return mapOf("state" to "idle")
        if (record.token == UpdateWork.preparedToken) throw UpdateRejected("busy")
        var current = trustedInstalled()
        val query = current.code < record.build &&
            (record.stage !in terminalResults || record.stage == "success")
        val info = if (query) session(record) else null
        if (query && info == null) current = trustedInstalled()
        val sealed = info?.let { it.isSealed || (Build.VERSION.SDK_INT >= 29 && it.isCommitted) }
        val state = recoverInstall(record.stage, current.code, record.build, sealed,
            UpdateWork.confirmation?.first == record.token)
        if (state == "incomplete") {
            // No writer can still own an open session here: all work is serialized.
            installer.abandonSession(record.id)
            if (session(record) != null) throw UpdateRejected("busy")
        }
        if (state !in listOf("confirm", "waiting", "lost")) release(record)
        return mapOf(
            "state" to state, "sessionId" to record.id,
            "build" to record.build, "sha256" to record.digest,
            "canAbandon" to canAbandonInstall(record.stage, state),
        )
    }

    fun abandon(id: Int) {
        val record = InstallRecord.load(context) ?: return
        if (record.id != id || record.stage !in listOf("pending", "launched")) throw UpdateRejected("busy")
        if (session(record) != null) {
            installer.abandonSession(id)
            if (session(record) != null) throw UpdateRejected("busy")
        }
        release(record)
        if (verifier.installed().code >= record.build) throw UpdateRejected("stale")
    }

    private fun requireNoSession() {
        if (UpdateWork.preparedToken != null) throw UpdateRejected("busy")
        if (status()["state"] in listOf("waiting", "lost", "confirm")) throw UpdateRejected("busy")
    }

    fun prepareInstaller(target: ApkTarget): String {
        requireNoSession()
        return cache.prepareInstaller(target) { verifier.verify(target, it) }
    }

    fun installerIntent(token: String): Intent {
        val (target, file) = cache.takeInstaller(token)
        requireNoSession()
        if (trustedInstalled().code >= target.build) throw UpdateRejected("stale")
        return UpdateFileProvider.viewIntent(context, file)
    }

    // An explicit fallback only. The normal handoff never checks or requests
    // the per-source install grant and never opens an Android session.
    fun stage(target: ApkTarget, foreground: () -> Boolean): Int {
        requireNoSession()
        if (!foreground()) throw UpdateRejected("foreground")
        if (!context.packageManager.canRequestPackageInstalls()) throw UpdateRejected("permission")
        val file = cache.candidate(target)
        if (!cache.isCached(target)) throw UpdateRejected("hash")
        verifier.verify(target, file, rehash = false)
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(APP_ID)
            setSize(target.bytes)
            if (Build.VERSION.SDK_INT >= 31) {
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            }
            if (Build.VERSION.SDK_INT >= 33) setPackageSource(PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE)
        }
        val id = installer.createSession(params)
        val record = InstallRecord(id, target.build, UUID.randomUUID().toString(), "writing", target.sha256)
        try {
            record.save(context)
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, target.bytes).use { output ->
                    file.inputStream().use { copyChecked(it, target, output) }
                    session.fsync(output)
                }
            }
            if (!foreground()) throw UpdateRejected("foreground")
            val written = record.copy(stage = "prepared")
            written.save(context)
            prepared = written
            UpdateWork.preparedToken = written.token
            return id
        } catch (error: Exception) {
            discardUnsealed(record)
            throw error
        }
    }

    // The user can leave or start a new read while a large file is being
    // copied. Do not seal it until Dart has explicitly authorised this ID.
    fun submit(id: Int, foreground: () -> Boolean): Int {
        val record = prepared?.takeIf { it.id == id } ?: throw UpdateRejected("session")
        var submitted = false
        try {
            if (record != InstallRecord.load(context) || record.token != UpdateWork.preparedToken ||
                session(record)?.isSealed != false
            ) throw UpdateRejected("session")
            installer.openSession(id).use { session ->
                val callback = Intent(context, InstallStatusReceiver::class.java).apply {
                    action = INSTALL_RESULT
                    data = Uri.Builder().scheme("trafarch-install").authority("result")
                        .appendPath(record.token).build()
                }
                // PackageInstaller fills in the status and optional confirmation
                // intent. API 35+ rejects immutable status receivers.
                val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
                val receiver = PendingIntent.getBroadcast(context, id, callback,
                    PendingIntent.FLAG_UPDATE_CURRENT or mutable)
                record.copy(stage = "committing").save(context)
                if (!context.packageManager.canRequestPackageInstalls()) throw UpdateRejected("permission")
                if (trustedInstalled().code >= record.build) throw UpdateRejected("stale")
                if (!foreground()) throw UpdateRejected("foreground")
                session.commit(receiver.intentSender)
                submitted = true
                // A durable committing record already identifies this session
                // even if the follow-up write fails after Binder accepted it.
                runCatching { record.copy(stage = "submitted").save(context) }
            }
            return id
        } finally {
            prepared = null
            UpdateWork.preparedToken = null
            if (!submitted) discardUnsealed(record)
        }
    }

    fun cancelInstall(id: Int? = null) {
        val record = prepared ?: return
        if (id != null && record.id != id) throw UpdateRejected("session")
        prepared = null
        UpdateWork.preparedToken = null
        discardUnsealed(record)
    }

    private fun discardUnsealed(record: InstallRecord) {
        // A Binder error can occur after commit. Never abandon or resend a
        // sealed session when the actual outcome is uncertain.
        val info = session(record)
        if (info?.isSealed == true || (Build.VERSION.SDK_INT >= 29 && info?.isCommitted == true)) return
        if (info != null) {
            installer.abandonSession(record.id)
            if (session(record) != null) throw UpdateRejected("busy")
        }
        if (InstallRecord.load(context)?.token == record.token) release(record)
    }

    fun takeConfirmation(id: Int): Intent {
        val record = InstallRecord.load(context) ?: throw UpdateRejected("session")
        if (record.id != id || record.stage != "pending" || session(record) == null) {
            throw UpdateRejected("session")
        }
        if (trustedInstalled().code >= record.build) throw UpdateRejected("stale")
        if (!context.packageManager.canRequestPackageInstalls()) throw UpdateRejected("permission")
        val intent = UpdateWork.confirmation?.takeIf { it.first == record.token }?.second
            ?: throw UpdateRejected("session")
        record.copy(stage = "launched").save(context)
        UpdateWork.confirmation = null
        return intent
    }

    fun restoreConfirmation(id: Int, intent: Intent) {
        val record = InstallRecord.load(context) ?: return
        if (record.id == id && record.stage == "launched") {
            record.copy(stage = "pending").save(context)
            UpdateWork.confirmation = record.token to intent
        }
    }
}
