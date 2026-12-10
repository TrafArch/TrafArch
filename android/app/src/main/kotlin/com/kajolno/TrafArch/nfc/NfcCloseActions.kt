package com.kajolno.TrafArch.nfc

/** Called serially by its owning thread. A confirmed close must never run again. */
internal class NfcCloseActions(actions: List<() -> Unit>) {
    private val pending = actions.toMutableList()

    fun run(): List<String> {
        val errors = mutableListOf<String>()
        val iterator = pending.iterator()
        while (iterator.hasNext()) {
            try {
                iterator.next().invoke()
                iterator.remove()
            } catch (error: Exception) {
                errors.add(error.message ?: error.javaClass.simpleName)
            }
        }
        return errors
    }
}
