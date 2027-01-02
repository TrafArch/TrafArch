package com.kajolno.TrafArch.qr

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import com.kajolno.TrafArch.platform.OnceResult
import com.kajolno.TrafArch.platform.pickerUriOrFinish
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.RejectedExecutionException

internal class QrImageHandler(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "transit_card_analyzer/qr_image")
    private val requests = ImagePickRequests<OnceResult>(SystemClock::elapsedRealtime) {
        it.error("PICK_TIMEOUT", "相册选择超时，请重试", null)
    }
    private val main = Handler(activity.mainLooper)
    private val expireCopy = Runnable { requests.expireCopy() }
    private var disposed = false

    init {
        channel.setMethodCallHandler { call, rawResult ->
            val result = OnceResult(rawResult)
            if (call.method == "pickImage") {
                pickImage(result, call.argument<Number>("maxBytes")?.toLong())
            } else result.notImplemented()
        }
    }

    @Suppress("DEPRECATION", "InlinedApi")
    private fun pickImage(result: OnceResult, limit: Long?) {
        if (disposed) {
            result.error("PICK_CANCELLED", "页面已关闭，相册选择已取消", null)
            return
        }
        val request = requests.begin(result, limit)
        if (request == null) {
            result.error("PICK_IN_PROGRESS", "相册选择已在进行中", null)
            return
        }
        try {
            try {
                activity.startActivityForResult(
                    Intent(MediaStore.ACTION_PICK_IMAGES).apply { type = "image/*" }, REQUEST_PICK_QR_IMAGE,
                )
            } catch (_: ActivityNotFoundException) {
                Log.w("QRImage", "Photo picker unavailable, fallback to GET_CONTENT")
                activity.startActivityForResult(
                    Intent(Intent.ACTION_GET_CONTENT).apply {
                        type = "image/*"
                        addCategory(Intent.CATEGORY_OPENABLE)
                    }, REQUEST_PICK_QR_IMAGE,
                )
            }
        } catch (error: Exception) {
            requests.finish(request)
            result.error("PICKER_UNAVAILABLE", "未找到可用的相册/文件选择器", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_PICK_QR_IMAGE) return
        val request = requests.selection() ?: return
        val uri = pickerUriOrFinish(
            confirmed = resultCode == Activity.RESULT_OK,
            uri = data?.data,
            release = { requests.finish(request) },
            onCancel = { request.reply.success(null) },
            onMissingUri = { request.reply.error("IMAGE_READ_FAILED", "读取所选图片失败", null) },
        ) ?: return
        try {
            requests.copy(request) { copySelectedImage(uri, request) }
            main.removeCallbacks(expireCopy)
            main.postDelayed(expireCopy, requests.remainingMillis(request))
        } catch (_: RejectedExecutionException) {
            requests.finish(request)
            request.reply.error("IMAGE_READ_BUSY", "图片读取繁忙，请稍后重试", null)
        }
    }

    private fun copySelectedImage(uri: Uri, request: ImagePickRequests.Request<OnceResult>) {
        try {
            val file = cachePickedImage(uri, request)
            activity.runOnUiThread {
                val current = requests.finish(request)
                if (current) main.removeCallbacks(expireCopy)
                PickedImageCache.deliver(file, current = current) { path ->
                    request.reply.success(path)
                }
            }
        } catch (error: Exception) {
            activity.runOnUiThread {
                if (!requests.finish(request)) return@runOnUiThread
                main.removeCallbacks(expireCopy)
                Log.w("QRImage", "Failed to cache picked image: ${error.javaClass.simpleName}")
                if (error is PickedImageCache.TooLarge) {
                    request.reply.error("IMAGE_TOO_LARGE", "所选图片超过大小限制", null)
                } else {
                    request.reply.error("IMAGE_READ_FAILED", "读取所选图片失败", null)
                }
            }
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        main.removeCallbacks(expireCopy)
        channel.setMethodCallHandler(null)
        requests.dispose()?.error("PICK_CANCELLED", "页面已关闭，相册选择已取消", null)
    }

    companion object { private const val REQUEST_PICK_QR_IMAGE = 1002 }

    /** 每次选择独占一份私有副本，交付成功后由对应的 Dart 调用方释放。 */
    private fun cachePickedImage(uri: Uri, request: ImagePickRequests.Request<OnceResult>): File {
        val dir = File(activity.cacheDir, "qr_picked")
        val file = request.reserve(dir)
        return PickedImageCache.createCopy(file) {
            activity.contentResolver.openAssetFileDescriptor(uri, "r")?.use { descriptor ->
                descriptor.createInputStream().use { input ->
                    PickedImageCache.write(file, input, descriptor.length, request.limit) {
                        request.cancelled
                    }
                }
            } ?: throw IOException("无法打开所选图片")
        }
    }

}
