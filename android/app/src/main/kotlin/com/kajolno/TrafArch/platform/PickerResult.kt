package com.kajolno.TrafArch.platform

/** Release before replying so an immediate retry can acquire the picker. */
internal inline fun <T : Any> pickerUriOrFinish(
    confirmed: Boolean,
    uri: T?,
    release: () -> Unit,
    onCancel: () -> Unit,
    onMissingUri: () -> Unit,
): T? {
    if (confirmed && uri != null) return uri
    release()
    if (confirmed) onMissingUri() else onCancel()
    return null
}
