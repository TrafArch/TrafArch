package com.kajolno.TrafArch.updates

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.io.FileNotFoundException
import org.json.JSONObject

internal data class InstallRecord(
    val id: Int, val build: Int, val token: String, val stage: String, val digest: String,
) {
    fun accepts(sessionId: Int, nonce: String?, pending: Boolean = false) =
        id == sessionId && token == nonce && stage !in terminalResults &&
            (!pending || stage == "committing" || stage == "submitted")

    fun save(context: Context) {
        val raw = JSONObject().put("id", id).put("build", build).put("token", token)
            .put("stage", stage).put("digest", digest).toString().toByteArray()
        val file = store(context)
        val stream = file.startWrite()
        try {
            stream.write(raw)
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
    }

    companion object {
        private fun store(context: Context) =
            AtomicFile(File(context.noBackupFilesDir, "trafarch_install.json"))

        fun clear(context: Context) = store(context).delete()

        fun load(context: Context): InstallRecord? {
            val raw = try {
                store(context).readFully()
            } catch (_: FileNotFoundException) {
                return null
            }
            val obj = JSONObject(String(raw, Charsets.UTF_8))
            return InstallRecord(
                obj.getInt("id"), obj.getInt("build"), obj.getString("token"),
                obj.getString("stage"), obj.getString("digest"),
            )
        }
    }
}
