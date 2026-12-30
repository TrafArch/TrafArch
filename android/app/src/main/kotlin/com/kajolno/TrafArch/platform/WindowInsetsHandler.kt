package com.kajolno.TrafArch.platform

import android.app.Activity
import android.os.Build
import android.view.WindowInsets
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.max

/** Read-only bottom gesture inset. Flutter viewPadding can under-report this. */
internal class WindowInsetsHandler(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "transit_card_analyzer/window_insets")

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "bottomInset") {
                result.success(bottomInsetPx())
            } else {
                result.notImplemented()
            }
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)

    @Suppress("DEPRECATION")
    private fun bottomInsetPx(): Int {
        val insets = activity.window.decorView.rootWindowInsets ?: return 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val navigation = insets.getInsets(WindowInsets.Type.navigationBars()).bottom
            val mandatory = insets.getInsets(WindowInsets.Type.mandatorySystemGestures()).bottom
            return max(navigation, mandatory)
        }
        // Before R, systemWindowInsetBottom can include the entire IME. Only
        // report stable bar geometry; Flutter accounts for the keyboard itself.
        val navigation = insets.stableInsetBottom
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            max(navigation, insets.mandatorySystemGestureInsets.bottom)
        } else {
            navigation
        }
    }
}
