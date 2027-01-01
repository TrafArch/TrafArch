package com.kajolno.TrafArch.updates

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build

/** Only a matching status receiver created by this application may offer a system
 * confirmation. Never start an Activity or a network request from a broadcast. */
class InstallStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != INSTALL_RESULT || intent.data?.scheme != "trafarch-install" ||
            intent.data?.authority != "result") return
        val pending = goAsync()
        UpdateWork.queue.execute {
            try {
                accept(context.applicationContext, intent)
            } catch (_: Exception) {
                // A malformed receipt cannot take down the app. Reconcile with
                // PackageInstaller when the UI is available again.
            } finally {
                pending.finish()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun accept(context: Context, intent: Intent) {
        if (ApkVerifier(context).installed().distributionChannel != DistributionChannel.DIRECT) return
        val record = InstallRecord.load(context) ?: return
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, Int.MIN_VALUE)
        if (!record.accepts(id, intent.data?.lastPathSegment,
                pending = status == PackageInstaller.STATUS_PENDING_USER_ACTION)) return
        val phase = when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirmation = if (Build.VERSION.SDK_INT >= 33)
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                else intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                UpdateWork.confirmation = confirmation?.let { record.token to it }
                "pending"
            }
            PackageInstaller.STATUS_SUCCESS -> "success"
            PackageInstaller.STATUS_FAILURE_ABORTED -> if (Build.VERSION.SDK_INT >= 37 &&
                intent.hasExtra(PackageInstaller.EXTRA_DEVELOPER_VERIFICATION_FAILURE_REASON)
            ) "verification" else "aborted"
            PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked"
            PackageInstaller.STATUS_FAILURE_STORAGE -> "storage"
            PackageInstaller.STATUS_FAILURE_INVALID -> "invalid"
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "incompatible"
            PackageInstaller.STATUS_FAILURE_CONFLICT -> "conflict"
            Int.MIN_VALUE -> return
            else -> "failed"
        }
        if (phase != "pending") UpdateWork.confirmation = null
        record.copy(stage = phase).save(context)
        UpdateWork.main.post { UpdateWork.onChanged?.invoke() }
    }
}
