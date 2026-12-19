package com.kajolno.TrafArch.updates

import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import java.io.File

/** Share only the verified APK, with a temporary read grant to Android's chosen handler. */
class UpdateFileProvider : FileProvider() {
    internal companion object {
        fun viewIntent(context: Context, apk: File): Intent {
            val uri = getUriForFile(context, "${context.packageName}.updates", apk)
            return Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                clipData = ClipData.newRawUri("TrafArch", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                putExtra(Intent.EXTRA_RETURN_RESULT, true)
            }
        }
    }
}
