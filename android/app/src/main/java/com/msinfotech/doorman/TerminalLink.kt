package com.msinfotech.doorman

import android.os.Handler
import android.os.Looper
import com.termux.terminal.TerminalSession
import java.io.ByteArrayOutputStream
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * The terminal's connection to the router: SSH to the router's own server
 * (SshConnection), or a WebSocket to ttyd on routers whose SSH server is too
 * old for it (TtydConnection). The callbacks run on the main thread, and never
 * after [close].
 */
abstract class TerminalLink(
    protected val onOpen: () -> Unit, private val onOutput: (ByteArray) -> Unit, private val onClosed: (error: String?) -> Unit,
) : TerminalSession.Remote {
    protected val main = Handler(Looper.getMainLooper())
    @Volatile protected var closed = false
    @Volatile private var dropped = false       // closed by the app: no more callbacks

    /**
     * Output waiting to be drawn, all of it at once: the main thread gets only one turn per screen refresh, and
     * long output comes in thousands of small pieces. When it's full the reader stops, and with it the router:
     * nothing piles up.
     */
    private val waiting = ByteArrayOutputStream()
    private val lock = ReentrantLock()
    private val drawn = lock.newCondition()

    abstract fun open(columns: Int, rows: Int)

    /** End the connection; called once or more, from any thread. */
    protected abstract fun hangUp()

    protected fun shut() {
        closed = true
        lock.withLock { drawn.signalAll() }
        hangUp()
    }

    /** End the session. The router ends the shell when its only visitor leaves. */
    fun close() {
        dropped = true
        closed = true
        main.removeCallbacksAndMessages(null)
        // Closing a socket can block, so not on the main thread.
        kotlin.concurrent.thread(isDaemon = true) { shut() }
    }

    protected fun ended(error: String?) { main.post { if (!dropped) onClosed(error) } }

    protected fun output(b: ByteArray, offset: Int, count: Int) {
        if (count <= 0) return
        lock.withLock {
            while (waiting.size() >= MAX_WAITING && !closed) drawn.await()
            if (closed) return
            if (waiting.size() == 0) main.post(::drawWaiting)
            waiting.write(b, offset, count)
        }
    }

    private fun drawWaiting() {
        val all = lock.withLock { waiting.toByteArray().also { waiting.reset(); drawn.signalAll() } }
        // Also after the router ended the session: its last words still count.
        if (!dropped) onOutput(all)
    }

    private companion object { const val MAX_WAITING = 64 * 1024 }
}
