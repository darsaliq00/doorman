package com.msinfotech.doorman

import android.os.Handler
import android.os.Looper
import android.util.Base64
import com.termux.terminal.TerminalSession
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.locks.ReentrantLock
import javax.net.SocketFactory
import kotlin.concurrent.thread
import kotlin.concurrent.withLock

/**
 * The terminal's connection to ttyd on the router: a WebSocket, spoken here
 * directly instead of by a web page.
 *
 * ttyd's messages start with one character. To ttyd: "{" the login and size
 * (once, first), "0" typed text, "1" a new size. From ttyd: "0" output, "1"
 * the window's title, "2" settings for its web page.
 *
 * [headers] go with the first request; [token] is the session's password the
 * way ttyd wants it, base64 of "user:password". The callbacks run on the main
 * thread, and never after [close].
 */
class TtydConnection(
    private val sockets: SocketFactory, private val host: String, private val port: Int,
    private val headers: Map<String, String>, private val token: String,
    private val onOpen: () -> Unit, private val onOutput: (ByteArray) -> Unit, private val onClosed: (error: String?) -> Unit,
) : TerminalSession.Remote {
    private class Frame(val opcode: Int, val data: ByteArray)

    private val main = Handler(Looper.getMainLooper())
    private val random = SecureRandom()
    private val outbox = LinkedBlockingQueue<Frame>()
    /**
     * Output waiting to be drawn, all of it at once: the main thread gets only one turn per screen refresh, and
     * ttyd sends long output in thousands of small messages. When it's full the reader stops, and with it the
     * router: nothing piles up.
     */
    private val waiting = ByteArrayOutputStream()
    private val lock = ReentrantLock()
    private val drawn = lock.newCondition()
    @Volatile private var closed = false
    @Volatile private var dropped = false       // closed by the app: no more callbacks
    @Volatile private var socket: Socket? = null

    fun open(columns: Int, rows: Int) {
        thread(name = "terminal-read", isDaemon = true) {
            var error: String? = null
            try { run(columns, rows) } catch (e: Exception) { error = e.message ?: e.javaClass.simpleName }
            shut()
            main.post { if (!dropped) onClosed(error) }
        }
    }

    // --- TerminalSession.Remote ---

    override fun send(data: ByteArray, offset: Int, count: Int) {
        val m = ByteArray(count + 1)
        m[0] = '0'.code.toByte()
        data.copyInto(m, 1, offset, offset + count)
        outbox.add(Frame(BINARY, m))
    }

    override fun resize(columns: Int, rows: Int) {
        outbox.add(Frame(BINARY, ("1" + size(columns, rows)).toByteArray()))
    }

    /** End the session. ttyd ends the shell when its only visitor leaves. */
    fun close() {
        dropped = true
        closed = true
        main.removeCallbacksAndMessages(null)
        // Closing a socket can block, so not on the main thread.
        thread(isDaemon = true) { shut() }
    }

    private fun shut() {
        closed = true
        outbox.add(Frame(CLOSE, ByteArray(0)))      // wakes the writer
        lock.withLock { drawn.signalAll() }         // and the reader
        try { socket?.close() } catch (e: IOException) { }
    }

    // --- The connection ---

    private fun size(columns: Int, rows: Int) = JSONObject().put("columns", columns).put("rows", rows)

    private fun run(columns: Int, rows: Int) {
        val s = sockets.createSocket()
        socket = s
        if (closed) { s.close(); return }
        s.tcpNoDelay = true
        try { s.connect(InetSocketAddress(host, port), CONNECT_MS) } catch (e: IOException) {
            throw IOException("the terminal started, but this phone can't reach port $port on the router. " +
                "If you connect through your own VPN, allow that port there.")
        }
        s.soTimeout = IDLE_MS
        val input = DataInputStream(BufferedInputStream(s.getInputStream(), 16 * 1024))
        greet(s, input)
        // ttyd wants the login before anything else.
        outbox.clear()
        outbox.add(Frame(BINARY, size(columns, rows).put("AuthToken", token).toString().toByteArray()))
        thread(name = "terminal-write", isDaemon = true) {
            try {
                val out = s.getOutputStream()
                while (!closed) {
                    val f = outbox.take()
                    out.write(encode(f))
                    out.flush()
                    if (f.opcode == CLOSE) break
                }
            } catch (e: Exception) {
                // The reader sees the closed socket and reports it.
                try { s.close() } catch (e: IOException) { }
            }
        }
        main.post { if (!closed) onOpen() }
        read(input)
    }

    /** The HTTP request that turns into a WebSocket. */
    private fun greet(s: Socket, input: DataInputStream) {
        val key = Base64.encodeToString(ByteArray(16).also { random.nextBytes(it) }, Base64.NO_WRAP)
        val request = buildString {
            append("GET /ws HTTP/1.1\r\nHost: $host:$port\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n")
            append("Sec-WebSocket-Key: $key\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: tty\r\n")
            headers.forEach { (k, v) -> append("$k: $v\r\n") }
            append("\r\n")
        }
        s.getOutputStream().apply { write(request.toByteArray()); flush() }

        val answer = StringBuilder()
        while (!answer.endsWith("\r\n\r\n")) {
            val b = input.read()
            if (b < 0) throw IOException("the router closed the connection")
            answer.append(b.toChar())
            if (answer.length > 16 * 1024) throw IOException("the router sent an unexpected answer")
        }
        val lines = answer.split("\r\n")
        val status = lines[0].split(' ').getOrNull(1)
        if (status != "101") throw IOException("the router's terminal refused the connection ($status)")
        val accept = lines.firstOrNull { it.startsWith("Sec-WebSocket-Accept:", ignoreCase = true) }?.substringAfter(':')?.trim()
        val wanted = MessageDigest.getInstance("SHA-1").digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray())
        if (accept != Base64.encodeToString(wanted, Base64.NO_WRAP)) throw IOException("the router sent an unexpected answer")
    }

    private fun read(input: DataInputStream) {
        val message = ByteArrayOutputStream()
        var asked = false       // whether we sent a ping after a silence
        while (!closed) {
            // Only a silence between two frames is harmless; inside one the connection is gone.
            val first = try { input.read() } catch (e: SocketTimeoutException) {
                if (asked) throw IOException("the connection was lost")
                asked = true
                outbox.add(Frame(PING, ByteArray(0)))
                continue
            }
            if (first < 0) return
            asked = false
            val second = input.readUnsignedByte()
            val masked = second and 0x80 != 0
            val length = when (val n = second and 0x7F) {
                126 -> input.readUnsignedShort().toLong()
                127 -> input.readLong()
                else -> n.toLong()
            }
            if (length < 0 || length + message.size() > MAX_MESSAGE) throw IOException("the router sent too much at once")
            val mask = if (masked) ByteArray(4).also { input.readFully(it) } else null
            val data = ByteArray(length.toInt())
            input.readFully(data)
            if (mask != null) for (i in data.indices) data[i] = (data[i].toInt() xor mask[i % 4].toInt()).toByte()

            when (first and 0x0F) {
                CONTINUATION, TEXT, BINARY -> {
                    message.write(data)
                    if (first and 0x80 != 0) { received(message.toByteArray()); message.reset() }
                }
                PING -> outbox.add(Frame(PONG, data))
                CLOSE -> return
            }
        }
    }

    private fun received(m: ByteArray) {
        if (m.size < 2 || m[0] != '0'.code.toByte()) return
        lock.withLock {
            while (waiting.size() >= MAX_WAITING && !closed) drawn.await()
            if (closed) return
            if (waiting.size() == 0) main.post(::drawWaiting)
            waiting.write(m, 1, m.size - 1)
        }
    }

    private fun drawWaiting() {
        val all = lock.withLock { waiting.toByteArray().also { waiting.reset(); drawn.signalAll() } }
        // Also after the router ended the session: its last words still count.
        if (!dropped) onOutput(all)
    }

    /** One frame, masked, as everything from a WebSocket's client has to be. */
    private fun encode(f: Frame): ByteArray {
        val n = f.data.size
        val out = ByteArrayOutputStream(n + 14)
        out.write(0x80 or f.opcode)
        when {
            n < 126 -> out.write(0x80 or n)
            n < 65536 -> { out.write(0x80 or 126); out.write(n shr 8); out.write(n) }
            else -> { out.write(0x80 or 127); for (i in 7 downTo 0) out.write((n.toLong() shr (8 * i)).toInt()) }
        }
        val mask = ByteArray(4).also { random.nextBytes(it) }
        out.write(mask)
        for (i in 0 until n) out.write(f.data[i].toInt() xor mask[i % 4].toInt())
        return out.toByteArray()
    }

    private companion object {
        const val CONTINUATION = 0; const val TEXT = 1; const val BINARY = 2
        const val CLOSE = 8; const val PING = 9; const val PONG = 10
        const val CONNECT_MS = 10_000
        const val IDLE_MS = 20_000
        const val MAX_WAITING = 64 * 1024
        const val MAX_MESSAGE = 4L * 1024 * 1024
    }
}
