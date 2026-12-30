package com.kajolno.TrafArch

import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import androidx.core.view.WindowCompat
import com.kajolno.TrafArch.analytics.AnalyticsHandler
import com.kajolno.TrafArch.attestation.AndroidKeyAttestationHandler
import com.kajolno.TrafArch.browser.CustomTabsHandler
import com.kajolno.TrafArch.nfc.NfcChannelHandler
import com.kajolno.TrafArch.platform.WindowInsetsHandler
import com.kajolno.TrafArch.qr.QrImageHandler
import com.kajolno.TrafArch.storage.FileExportHandler
import com.kajolno.TrafArch.storage.ArchiveDocumentHandler
import com.kajolno.TrafArch.updates.UpdateChannelHandler
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/** Android composition root: channels own their pending requests and native resources. */
class MainActivity : FlutterActivity() {
    private var nfc: NfcChannelHandler? = null
    private var qrImage: QrImageHandler? = null
    private var fileExport: FileExportHandler? = null
    private var browser: CustomTabsHandler? = null
    private var analytics: AnalyticsHandler? = null
    private var archiveDocuments: ArchiveDocumentHandler? = null
    private var keyAttestation: AndroidKeyAttestationHandler? = null
    private var updates: UpdateChannelHandler? = null
    private var windowInsets: WindowInsetsHandler? = null
    private var foreground = false

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // FlutterActivity sets a translucent status bar before the first Dart frame.
        if (Build.VERSION.SDK_INT < 35) window.statusBarColor = Color.TRANSPARENT
    }

    override fun onPostResume() {
        super.onPostResume()
        // Flutter ignores edgeToEdge before API 29 and restores its default layout
        // flags on every resume. Keep the icon appearance set by PlatformPlugin.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            WindowCompat.setDecorFitsSystemWindows(window, false)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        (application as TrafArchApplication).memory.attach(flutterEngine)
        disposeHandlers()
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        nfc = NfcChannelHandler(this, messenger)
        qrImage = QrImageHandler(this, messenger)
        fileExport = FileExportHandler(this, messenger)
        browser = CustomTabsHandler(this, messenger)
        analytics = AnalyticsHandler(applicationContext, messenger)
        archiveDocuments = ArchiveDocumentHandler(this, messenger)
        keyAttestation = AndroidKeyAttestationHandler(messenger)
        updates = UpdateChannelHandler(this, messenger).also { it.resumed = foreground }
        windowInsets = WindowInsetsHandler(this, messenger)
        if (foreground) nfc?.onResume()
    }

    override fun onResume() {
        super.onResume()
        foreground = true
        updates?.resumed = true
        nfc?.onResume()
    }

    override fun onPause() {
        foreground = false
        updates?.resumed = false
        nfc?.onPause()
        super.onPause()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        fileExport?.onRequestPermissionsResult(requestCode, grantResults)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        updates?.onActivityResult(requestCode, resultCode)
        qrImage?.onActivityResult(requestCode, resultCode, data)
        archiveDocuments?.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        (application as TrafArchApplication).memory.detach(flutterEngine)
        disposeHandlers()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        disposeHandlers()
        super.onDestroy()
    }

    private fun disposeHandlers() {
        updates?.dispose()
        updates = null
        nfc?.dispose()
        qrImage?.dispose()
        fileExport?.dispose()
        browser?.dispose()
        analytics?.dispose()
        analytics = null
        archiveDocuments?.dispose()
        keyAttestation?.dispose()
        keyAttestation = null
        windowInsets?.dispose()
        windowInsets = null
        nfc = null
        qrImage = null
        fileExport = null
        browser = null
        archiveDocuments = null
    }
}
