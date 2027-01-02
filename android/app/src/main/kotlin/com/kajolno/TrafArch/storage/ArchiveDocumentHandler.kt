package com.kajolno.TrafArch.storage

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import com.kajolno.TrafArch.platform.OnceResult
import com.kajolno.TrafArch.platform.pickerUriOrFinish
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.io.InterruptedIOException
import java.lang.ref.WeakReference
import java.nio.charset.CharacterCodingException
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** System document picker owns file access; no broad storage permission is used. */
internal class ArchiveDocumentHandler(private val activity: Activity, messenger: BinaryMessenger) {
    private class Request(val result: OnceResult, val content: ByteArray? = null, val binary: Boolean = false) {
        val requestCode = requestCodes.getAndUpdate { if (it >= 0x7FFF) 0x4000 else it + 1 }
        var imageShare: PendingImageShare? = null
        @Volatile var cancelled = false
    }

    private val channel = MethodChannel(messenger, "transit_card_analyzer/archive_documents")
    private val io = Executors.newSingleThreadExecutor { Thread(it, "TrafArch-archive-documents") }
    // Let one retry proceed even if a cancelled provider is still blocked.
    // Never queue PNGs or hold up ordinary document transfers behind it.
    private val shares = ThreadPoolExecutor(
        0, 2, 30, TimeUnit.SECONDS, SynchronousQueue<Runnable>(),
        { Thread(it, "TrafArch-image-share") },
    )
    private var pending: Request? = null
    private var transferring = false
    private var disposed = false

    init {
        io.execute { ImageShareProvider.prune(activity) }
        channel.setMethodCallHandler { call, rawResult ->
            val result = OnceResult(rawResult)
            if (call.method == "cancelSharePng") {
                val id = (call.arguments as? Map<*, *>)?.get("shareId") as? String
                result.success(cancelShare(id))
            } else if (call.method !in setOf("openImport", "openJson", "saveJson", "savePng", "sharePng")) {
                result.notImplemented()
            } else if (disposed) {
                result.success(null)
            } else if (pending != null) {
                result.error("DOCUMENT_IN_PROGRESS", "已有文件操作正在进行", null)
            } else {
                try {
                    when (call.method) {
                        "saveJson" -> {
                            val arguments = call.arguments as? Map<*, *>
                            val name = arguments?.get("fileName") as? String
                                ?: throw IllegalArgumentException("缺少文件名")
                            val content = arguments.get("content") as? String
                                ?: throw IllegalArgumentException("缺少文件内容")
                            ArchiveDocumentIo.validateFileName(name)
                            launch(Request(result, ArchiveDocumentIo.encodeUtf8(content)), name)
                        }
                        "savePng", "sharePng" -> {
                            val arguments = call.arguments as? Map<*, *>
                            val name = arguments?.get("fileName") as? String
                                ?: throw IllegalArgumentException("缺少文件名")
                            val bytes = arguments.get("bytes") as? ByteArray
                                ?: throw IllegalArgumentException("缺少图片内容")
                            if (bytes.isEmpty() || bytes.size > ArchiveDocumentIo.MAX_BYTES) {
                                throw ArchiveDocumentTooLarge()
                            }
                            ArchiveDocumentIo.validatePngFileName(name)
                            if (call.method == "sharePng") {
                                share(Request(result), name, bytes, arguments["shareId"] as? String)
                            } else {
                                launch(Request(result, bytes), name, mime = "image/png")
                            }
                        }
                        else -> launch(Request(result, binary = call.method == "openImport"), null)
                    }
                } catch (error: Exception) {
                    pending = null
                    replyError(
                        result,
                        error,
                        writing = call.method == "saveJson" || call.method == "savePng",
                    )
                }
            }
        }
    }

    private fun cancelShare(id: String?): Boolean {
        val request = pending ?: return false
        if (request.imageShare?.cancelIfPending(id) != true) return false
        finish(request)
        request.result.success(null)
        return true
    }

    private fun share(request: Request, name: String, bytes: ByteArray, id: String?) {
        val share = PendingImageShare(id, bytes)
        request.imageShare = share
        pending = request
        val context = activity.applicationContext
        val owner = WeakReference(this)
        try {
            shares.execute {
                // The receiver form of runCatching would capture this handler.
                val chooser = kotlin.runCatching { ImageShareProvider.chooser(context, name, share) }
                owner.get()?.activity?.runOnUiThread {
                    owner.get()?.openShare(share, chooser) ?: share.cancel()
                } ?: share.cancel()
            }
        } catch (error: RejectedExecutionException) {
            openShare(share, Result.failure(error))
        }
    }

    private fun openShare(share: PendingImageShare, chooser: Result<Intent>) {
        val request = pending ?: return
        if (request.imageShare !== share) return
        finish(request)
        try {
            val intent = chooser.getOrThrow()
            share.launch { activity.startActivity(intent) }
            request.result.success(null)
        } catch (_: Exception) {
            share.cancel()
            request.result.error("IMAGE_SHARE_FAILED", "无法打开分享，请稍后重试", null)
        }
    }

    @Suppress("DEPRECATION")
    private fun launch(request: Request, fileName: String?, mime: String = "application/json") {
        pending = request
        val intent = if (fileName == null) {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                type = "*/*"
                if (!request.binary) {
                    putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/json", "text/plain", "application/octet-stream"))
                }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } else {
            Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                type = mime
                putExtra(Intent.EXTRA_TITLE, fileName)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
        }
        intent.addCategory(Intent.CATEGORY_OPENABLE)
        activity.startActivityForResult(intent, request.requestCode)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        val request = pending ?: return
        if (requestCode != request.requestCode || transferring) return
        val uri = pickerUriOrFinish(
            confirmed = resultCode == Activity.RESULT_OK,
            uri = data?.data,
            release = { finish(request) },
            onCancel = { request.result.success(null) },
            onMissingUri = {
                val writing = request.content != null
                val message = if (writing) "未能取得保存位置，请重新选择。" else "未能取得所选文件，请重新选择。"
                replyError(request.result, IOException(message), writing)
            },
        ) ?: return
        transferring = true
        io.execute {
            try {
                val output = if (request.binary) {
                    val bytes = activity.contentResolver.openInputStream(uri)?.use {
                        ArchiveDocumentIo.readBytes(it, ArchiveDocumentIo.MAX_BYTES) { request.cancelled }
                    } ?: throw IOException("无法打开所选文件")
                    mapOf("name" to displayName(uri), "bytes" to bytes)
                } else if (request.content == null) {
                    val content = activity.contentResolver.openInputStream(uri)?.use {
                        ArchiveDocumentIo.readUtf8(it, cancelled = { request.cancelled })
                    } ?: throw IOException("无法打开所选文件")
                    mapOf("name" to displayName(uri), "content" to content)
                } else {
                    if (request.cancelled) throw InterruptedIOException("文件操作已取消")
                    // SAF can return an existing URI after the picker confirms replacement.
                    // Open without truncating and inspect this same descriptor before writing.
                    val descriptor = activity.contentResolver.openFileDescriptor(uri, "rw")
                        ?: throw IOException("无法写入所选位置，请选择新的文件名或保存位置。")
                    ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use {
                        ArchiveDocumentIo.writeNewDocument(it, descriptor.statSize, request.content) { request.cancelled }
                    }
                    displayName(uri)
                }
                activity.runOnUiThread {
                    finish(request)
                    request.result.success(output)
                }
            } catch (error: Exception) {
                activity.runOnUiThread {
                    finish(request)
                    if (request.cancelled) request.result.success(null)
                    else replyError(request.result, error, writing = request.content != null)
                }
            }
        }
    }

    private fun displayName(uri: Uri): String {
        // A timed-out query must not retain the handler or its Activity.
        val context = activity.applicationContext
        return ArchiveDocumentIo.displayName {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                val column = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (column >= 0 && it.moveToFirst()) it.getString(column) else null
            }
        }
    }

    private fun finish(request: Request) {
        if (pending === request) {
            pending = null
            transferring = false
        }
    }

    private fun replyError(result: OnceResult, error: Exception, writing: Boolean) {
        val code = when (error) {
            is ArchiveDocumentTooLarge -> "DOCUMENT_TOO_LARGE"
            is CharacterCodingException -> "DOCUMENT_INVALID_UTF8"
            is IllegalArgumentException -> "BAD_ARGUMENT"
            else -> if (writing) "DOCUMENT_WRITE_FAILED" else "DOCUMENT_READ_FAILED"
        }
        val message = if (error is CharacterCodingException) "请选择 UTF-8 编码的 JSON 文件"
            else error.message ?: if (writing) "文件保存失败" else "文件读取失败"
        result.error(code, message, null)
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        channel.setMethodCallHandler(null)
        pending?.let {
            it.cancelled = true
            it.imageShare?.cancel()
            it.result.success(null)
        }
        pending = null
        transferring = false
        shares.shutdownNow()
        io.shutdownNow()
    }

    // A result belonging to a disposed handler cannot complete a new operation
    // after Flutter engine replacement on the same Activity.
    companion object { private val requestCodes = AtomicInteger(0x4000) }
}
