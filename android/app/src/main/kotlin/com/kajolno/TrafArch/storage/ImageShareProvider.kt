package com.kajolno.TrafArch.storage

import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import java.io.File
import java.util.concurrent.TimeUnit

class ImageShareProvider : FileProvider() {
    companion object {
        // A recipient can read the stream after the chooser closes.
        fun prune(context: Context) {
            val cutoff = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
            File(context.cacheDir, "shared-images").listFiles()?.forEach {
                if (it.isFile && it.extension == "png" && it.lastModified() < cutoff) it.delete()
            }
        }

        fun chooser(context: Context, name: String, bytes: ByteArray): Intent =
            chooser(context, name, null) { bytes }

        internal fun chooser(context: Context, name: String, share: PendingImageShare): Intent =
            chooser(context, name, share, share::takeBytes)

        private fun chooser(context: Context, name: String, share: PendingImageShare?, bytes: () -> ByteArray): Intent {
            prune(context)
            val directory = File(context.cacheDir, "shared-images").apply { mkdirs() }
            // Never replace a file for which another app still has a URI grant.
            val file = File.createTempFile("card-", ".png", directory)
            try {
                file.writeBytes(bytes())
            } catch (error: Exception) {
                file.delete()
                throw error
            }
            share?.prepared(file)
            try {
                val uri = FileProvider.getUriForFile(context, "${context.packageName}.images", file, name)
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = "image/png"
                    putExtra(Intent.EXTRA_STREAM, uri)
                    clipData = ClipData.newUri(context.contentResolver, name, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                return Intent.createChooser(send, "分享年度总结卡片")
            } catch (error: Exception) {
                // A tracked share stays cancellable until its UI reply.
                if (share == null) file.delete()
                throw error
            }
        }
    }
}
