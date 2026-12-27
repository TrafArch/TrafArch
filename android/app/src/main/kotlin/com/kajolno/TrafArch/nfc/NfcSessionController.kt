package com.kajolno.TrafArch.nfc

import android.app.Activity
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.TagTechnology
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.kajolno.TrafArch.NfcLogBuildFlags
import com.kajolno.TrafArch.nfc.NfcDiscoveryLifecycle.READER_FLAGS
import com.kajolno.TrafArch.platform.OnceResult
import java.io.IOException

/**
 * Main looper owns sessions/replies/reader mode. The NFC worker owns all normal I/O.
 * A separate close worker interrupts blocked I/O; a serial retirement barrier runs
 * before any successor can connect, including a connect which finishes after abort.
 */
internal class NfcSessionController(private val activity: Activity) {
    private enum class State { WAITING, DISCOVERING, CONNECTED, METADATA_ONLY, CLOSED }

    private class Session(
        val id: String, val discovery: OnceResult, val felicaOnly: Boolean,
        val passive: Boolean, val probe: Boolean,
    ) {
        val gate = Any()
        val registration = NfcDiscoveryLifecycle.Registration()
        @Volatile var stopped = false
        var state = State.WAITING // Main looper only.
        var lastExchangeFailed = false // Main looper only.
        var connection: NfcConnection? = null // Installed on the main looper only.
        val replies = linkedSetOf<OnceResult>() // Main looper only.
        val technologies = linkedSetOf<TagTechnology>() // Protected by gate; never do I/O under it.
    }

    private class SessionWork(val session: Session, private val action: () -> Unit) : Runnable {
        override fun run() { if (!session.stopped) action() }
    }

    private class Retirement {
        val waiters = mutableListOf<OnceResult>()
        var completed = false
        var timedOut = false
        var errors: List<String> = emptyList()
        var retry: (() -> Unit)? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private val io = NfcIoScheduler.io
    private val closer = NfcIoScheduler.closer
    private val metadata = TagMetadataReader()
    private val taps = NfcTapGuard()
    private var active: Session? = null
    private var foreground = false
    private var disposed = false
    private val defaultIds = NfcSessionIds()
    private val history = NfcSessionHistory<Retirement> { activity.cacheDir.toPath() }
    private var lastRetiredId: String? = null
    private val adapter: NfcAdapter? by lazy { NfcAdapter.getDefaultAdapter(activity) }

    fun adapterEnabled(): Boolean? = adapter?.isEnabled

    fun start(
        requestedId: String?, result: OnceResult, felicaOnly: Boolean,
        probe: Boolean = false, passive: Boolean = false,
    ) {
        if (disposed) {
            result.error("NFC_STOPPED", "扫描已停止", null)
            return
        }
        val nfc = adapter
        if (nfc == null) {
            result.error("NFC_UNAVAILABLE", "当前设备没有 NFC", null)
            return
        }
        if (!nfc.isEnabled) {
            result.error("NFC_DISABLED", "请先打开系统 NFC", null)
            return
        }
        val id = requestedId ?: defaultIds.next()
        val fresh = try {
            history.add(id)
        } catch (error: IOException) {
            result.error("NFC_SCAN_FAILED", "无法登记 NFC 会话，请重试", null)
            return
        }
        if (!fresh) {
            result.error("STALE_SESSION", "NFC 会话已失效", mapOf("sessionId" to id))
            return
        }
        active?.let { retire(it) }
        val session = Session(id, result, felicaOnly, passive, probe)
        active = session
        if (probe) {
            // The preceding interface has already been released. A bounded
            // window checks for a companion while the card remains in place.
            main.postDelayed({
                if (active === session &&
                    (session.state == State.WAITING || session.state == State.DISCOVERING)) {
                    session.discovery.success(null)
                    retire(session)
                }
            }, PROBE_WINDOW_MS)
        }
        if (felicaOnly && !probe) {
            NfcDiscoveryLifecycle.armTimeout(
                schedule = { delay, action -> main.postDelayed({ action() }, delay) },
                currentPhase = {
                    if (disposed || active !== session || session.stopped) null else when (session.state) {
                        State.WAITING -> NfcDiscoveryPhase.WAITING_FOR_TAG
                        State.DISCOVERING -> NfcDiscoveryPhase.CONNECTING
                        else -> null
                    }
                },
                onTimeout = { phase ->
                    session.discovery.error(
                        "NFC_DISCOVERY_TIMEOUT", "NFC 接口发现超时，请重新贴卡。",
                        mapOf("sessionId" to session.id, "discoveryPhase" to phase.diagnosticValue),
                    )
                    retire(session)
                },
            )
        }
        if (foreground) enableDiscovery(session)
    }

    private fun enableDiscovery(session: Session) {
        if (disposed || active !== session || session.state != State.WAITING) return
        try {
            // Leave room for read-only NFC-F exchanges between presence checks.
            val options = if (session.felicaOnly) {
                Bundle().apply {
                    putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 500)
                }
            } else null
            val isCurrent = session.registration.begin {
                !disposed && foreground && active === session &&
                    !session.stopped && session.state == State.WAITING
            }
            val callback = NfcAdapter.ReaderCallback { tag ->
                main.post { if (isCurrent()) discovered(session, tag) }
            }
            fun enable(flags: Int) {
                adapter?.enableReaderMode(activity, callback, flags, options)
            }
            NfcDiscoveryLifecycle.activate(
                flags = NfcDiscoveryLifecycle.readerFlags(session.felicaOnly, session.probe),
                isCurrent = isCurrent,
                disable = { adapter?.disableReaderMode(activity) },
                enable = { flags ->
                    if (session.passive) {
                        taps.register(
                            flags, SystemClock.elapsedRealtime(), isCurrent,
                            schedule = ::scheduleFeedbackRestore, enable = ::enable,
                        )
                    } else enable(flags)
                },
            )
        } catch (error: Exception) {
            session.discovery.error("NFC_SCAN_FAILED", error.message ?: "无法启动 NFC 扫描", details(session, error))
            retire(session)
        }
    }

    private fun scheduleFeedbackRestore(delay: Long, restore: () -> Unit) {
        main.postDelayed({
            try {
                restore()
            } catch (_: Exception) {
                // The silent reader is already active. Don't fail a wait over feedback.
                Log.w("NFC", "Unable to restore discovery feedback")
            }
        }, delay)
    }

    private fun enableIdleReaderMode() {
        if (disposed || !foreground || active != null) return
        // Keep tag dispatch inside this foreground Activity between scans. Without
        // reader mode Android handles an accidental tap and shows its tag prompt.
        adapter?.enableReaderMode(activity, { _ -> }, READER_FLAGS or
            NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS, null)
    }

    private fun discovered(session: Session, tag: Tag) {
        if (!NfcDiscoveryLifecycle.acceptsTag(session.felicaOnly, session.probe, tag.techList)) return
        session.state = State.DISCOVERING
        io.execute(SessionWork(session) {
            try {
                val discovery = metadata.read(tag, access(session), preferFelica = session.felicaOnly)
                main.post {
                    if (active === session && !session.stopped) {
                        session.connection = discovery.connection
                        session.state = if (discovery.connection == null) State.METADATA_ONLY else State.CONNECTED
                        discovery.metadata["sessionId"] = session.id
                        session.discovery.success(discovery.metadata)
                    }
                }
            } catch (error: Exception) {
                main.post {
                    if (active === session && !session.stopped) {
                        session.discovery.error("NFC_SCAN_FAILED", error.message, details(session, error))
                        retire(session)
                    }
                }
            }
        })
    }

    private fun access(session: Session) = object : SessionTagAccess {
        override fun checkActive() { if (session.stopped) throw NfcSessionClosed() }
        override fun own(technology: TagTechnology) {
            synchronized(session.gate) {
                checkActive()
                session.technologies.add(technology)
            }
        }
        override fun release(technology: TagTechnology) {
            // Worker only. Keep a failed close registered for the retirement sweep.
            technology.close()
            synchronized(session.gate) { session.technologies.remove(technology) }
        }
    }

    fun transceive(id: String?, felica: Boolean, bytes: ByteArray, result: OnceResult) {
        val session = active
        if (id != null && (session == null || session.id != id)) {
            stale(id, result)
            return
        }
        val connection = session?.connection
        if (session == null || session.stopped || connection == null || connection.isFelica != felica) {
            disconnected(felica, result)
            return
        }
        // Bound accepted work, including the running command and replies waiting for the main looper.
        if (session.replies.size >= MAX_PENDING_COMMANDS) {
            result.error("NFC_BUSY", "NFC 指令队列已满", mapOf("sessionId" to session.id))
            return
        }
        session.replies.add(result)
        val logRaw = NfcLogBuildFlags.DEBUGGABLE && !felica
        // Capture BOTH the session and its immutable connection at acceptance, including legacy calls.
        io.execute(SessionWork(session) {
            try {
                if (!connection.isConnected) {
                    complete(session, result, failed = true) { disconnected(felica, result) }
                } else {
                    if (logRaw) Log.d("TrafArchNfcRaw", ">> ${bytes.toHex()}")
                    val response = connection.transceive(bytes)
                    if (logRaw) Log.d("TrafArchNfcRaw", "<< ${response.toHex()}")
                    // ByteArray preserves Dart Uint8List (unsigned bytes), including SW1/SW2 and LEN.
                    complete(session, result) { result.success(response) }
                }
            } catch (error: Exception) {
                if (logRaw) Log.e("TrafArchNfcRaw", "transceive failed", error)
                complete(session, result, failed = true) {
                    result.error("TRANSCEIVE_FAILED", error.message, details(session, error))
                }
            }
        })
    }

    private fun ByteArray.toHex(): String = joinToString("") { "%02X".format(it.toInt() and 0xFF) }

    private fun complete(session: Session, result: OnceResult, failed: Boolean = false, reply: () -> Unit) {
        main.post {
            if (session.replies.remove(result) && active === session && !session.stopped) {
                session.lastExchangeFailed = failed
                reply()
            }
        }
    }

    fun stop(id: String?, result: OnceResult) {
        val session = active
        if (session != null && (id == null || session.id == id)) {
            val retirement = retire(session)
            awaitClose(session.id, retirement, result)
            return
        }
        val target = id ?: lastRetiredId
        val previous = history.unresolved[target]
        if (target == null) {
            result.success(null)
        } else if (previous != null) {
            if (previous.completed) previous.retry?.invoke()
            awaitClose(target, previous, result)
        } else {
            try {
                // At this point the ID is neither active nor still retiring.
                if (target in history) result.success(null) else stale(target, result)
            } catch (error: IOException) {
                result.error("NFC_CLOSE_FAILED", "无法确认 NFC 会话的关闭记录，请重试", mapOf("sessionId" to target))
            }
        }
    }

    private fun awaitClose(id: String, retirement: Retirement, result: OnceResult) {
        if (retirement.completed || retirement.timedOut) closeReply(id, retirement, result)
        else retirement.waiters.add(result)
    }

    private fun retire(session: Session, adapterDisabled: Boolean = false): Retirement {
        history.unresolved[session.id]?.let { return it }
        val retirement = history.retire(session.id) { Retirement() }
        lastRetiredId = session.id
        val toAbort = synchronized(session.gate) {
            session.stopped = true
            session.technologies.toList()
        }
        val claimedTag = session.state != State.WAITING
        val interrupted = session.passive &&
            (session.state == State.METADATA_ONLY || session.lastExchangeFailed)
        session.state = State.CLOSED
        session.connection = null
        if (active === session) active = null
        val readerMode = NfcCloseActions(listOf({
            // A later session owns its own reader mode; old retries must not touch it.
            if (!adapterDisabled && active == null && lastRetiredId == session.id) {
                if (foreground && !disposed) enableIdleReaderMode()
                else adapter?.disableReaderMode(activity)
            }
        }))
        val initialReaderErrors = readerMode.run()
        fun cancelReply(result: OnceResult) {
            if (adapterDisabled) {
                result.error("NFC_DISABLED", "请先打开系统 NFC", mapOf("sessionId" to session.id))
            } else {
                result.error("NFC_STOPPED", "扫描已停止", null)
            }
        }
        cancelReply(session.discovery)
        session.replies.forEach(::cancelReply)
        session.replies.clear()
        // Remove queued commands/connect work, but never another session's retirement barrier.
        io.queue.toList().forEach { task ->
            if (task is SessionWork && task.session === session) io.remove(task)
        }
        val abort = closer.submit {
            toAbort.forEach { technology ->
                try { technology.close() } catch (error: Exception) {
                    Log.w("NFC", "Abort close failed: ${error.message}")
                }
            }
        }
        // FIFO: no successor connect may run until BOTH abort and the old worker have finished.
        // Captured only after the old worker and abort have drained. A failed
        // handle stays here until its close actually succeeds on the I/O worker.
        var physical: NfcCloseActions? = null
        fun sweep(readerErrors: List<String>) {
            retirement.completed = false
            retirement.timedOut = false
            val timeout = Runnable {
                retirement.timedOut = true
                retirement.waiters.forEach { closeReply(session.id, retirement, it) }
                retirement.waiters.clear()
            }
            main.postDelayed(timeout, CLOSE_ACK_TIMEOUT_MS)
            io.execute {
                val errors = readerErrors.toMutableList()
                try {
                    abort.get()
                    val actions = physical ?: synchronized(session.gate) {
                        NfcCloseActions(session.technologies.map { technology -> { technology.close() } })
                            .also { session.technologies.clear(); physical = it }
                    }
                    errors.addAll(actions.run())
                } catch (error: Exception) {
                    errors.add(error.message ?: error.javaClass.simpleName)
                }
                main.post {
                    main.removeCallbacks(timeout)
                    retirement.errors = errors
                    retirement.completed = true
                    history.settle(session.id, success = errors.isEmpty())
                    if (errors.isEmpty()) {
                        if (claimedTag && !adapterDisabled && lastRetiredId == session.id && active == null) {
                            taps.released(SystemClock.elapsedRealtime(), interrupted)
                        }
                        retirement.retry = null
                    } else {
                        retirement.retry = { sweep(readerMode.run()) }
                    }
                    retirement.waiters.forEach { closeReply(session.id, retirement, it) }
                    retirement.waiters.clear()
                }
            }
        }
        sweep(initialReaderErrors)
        return retirement
    }

    private fun closeReply(id: String, retirement: Retirement, result: OnceResult) {
        if (!retirement.completed) {
            result.error("NFC_CLOSE_FAILED", "NFC 连接关闭失败", mapOf(
                "sessionId" to id, "closing" to true, "reason" to "close_timeout",
            ))
        } else if (retirement.errors.isEmpty()) result.success(null) else {
            result.error("NFC_CLOSE_FAILED", "NFC 连接关闭失败", mapOf(
                "sessionId" to id, "closing" to false, "errors" to retirement.errors,
            ))
        }
    }

    fun onAdapterPowerChanged(enabled: Boolean) {
        if (!enabled) {
            active?.let { retire(it, adapterDisabled = true) }
        } else if (foreground && active == null) {
            restoreForegroundReader()
        }
    }

    fun onResume() {
        foreground = true
        if (adapterEnabled() == true) restoreForegroundReader()
        else onAdapterPowerChanged(false)
    }

    private fun restoreForegroundReader() {
        val session = active
        if (session?.state == State.WAITING) enableDiscovery(session)
        else if (session == null) {
            try { enableIdleReaderMode() } catch (error: Exception) {
                Log.w("NFC", "Failed to enable idle reader mode: ${error.message}")
            }
        }
    }

    fun onPause() {
        foreground = false
        // Keep DISCOVERING / CONNECTED reads alive as before; suspend idle and waiting discovery.
        if (active == null || active?.state == State.WAITING) {
            try { adapter?.disableReaderMode(activity) } catch (error: Exception) {
                Log.w("NFC", "Failed to pause reader mode: ${error.message}")
            }
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        val hadActiveSession = active != null
        active?.let { retire(it) }
        if (!hadActiveSession && foreground) {
            try { adapter?.disableReaderMode(activity) } catch (error: Exception) {
                Log.w("NFC", "Failed to dispose idle reader mode: ${error.message}")
            }
        }
        // Finish channel replies before the messenger is detached. Physical
        // retirement still owns the barrier and must not be reported as success.
        history.unresolved.forEach { (id, retirement) ->
            retirement.waiters.forEach { result ->
                result.error("NFC_STOPPED", "NFC 引擎已关闭", mapOf(
                    "sessionId" to id, "closing" to !retirement.completed,
                    "reason" to "engine_disposed",
                ))
            }
            retirement.waiters.clear()
        }
        history.close()
        // The shared scheduler drains retirement barriers and expires idle workers itself.
    }

    private fun stale(id: String, result: OnceResult) = result.error(
        "STALE_SESSION", "NFC 会话已失效", mapOf("sessionId" to id, "activeSessionId" to active?.id),
    )

    private fun disconnected(felica: Boolean, result: OnceResult) = result.error(
        if (felica) "FELICA_NOT_CONNECTED" else "TAG_NOT_CONNECTED",
        if (felica) "NFC-F 未连接" else "ISO-DEP 未连接", null,
    )

    private fun details(session: Session, error: Exception) = mapOf(
        "sessionId" to session.id, "exception" to error.javaClass.name,
    )

    companion object {
        private const val MAX_PENDING_COMMANDS = 64
        private const val CLOSE_ACK_TIMEOUT_MS = 10_000L
        private const val PROBE_WINDOW_MS = 900L
    }
}
