package com.msinfotech.doorman

import android.util.Base64
import com.jcraft.jsch.ChannelShell
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.KeyPair
import com.jcraft.jsch.Session
import com.jcraft.jsch.UserInfo
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import javax.net.SocketFactory
import kotlin.concurrent.thread

/**
 * The SSH connection to a server the router starts for this one session. All
 * tabs of the terminal share it: the router lets in only one login.
 * The router accepts only [key], made on this phone for this session, and the
 * phone accepts only the host keys the router named ([hostKeys]).
 */
class SshHost(
    private val sockets: SocketFactory, private val host: String, private val port: Int,
    private val user: String, private val key: Key, private val hostKeys: List<String>,
) {

    /** A key pair for one session. The private half never leaves the app's memory. */
    class Key {
        internal val private: ByteArray
        /** The way the router wants it: "ecdsa-sha2-nistp256 AAAA...". */
        val public: String

        init {
            val pair = KeyPair.genKeyPair(JSch(), KeyPair.ECDSA, 256)
            private = ByteArrayOutputStream().also { pair.writePrivateKey(it) }.toByteArray()
            public = ByteArrayOutputStream().also { pair.writePublicKey(it, "") }.toString("UTF-8").trim()
            pair.dispose()
        }
    }

    @Volatile private var session: Session? = null
    @Volatile private var closed = false

    /** It was connected and no longer is. */
    val broken get() = session?.isConnected == false

    /** End the connection and every shell on it. Closing a socket can block, so not on the main thread. */
    fun close() {
        closed = true
        thread(isDaemon = true) { try { session?.disconnect() } catch (e: Exception) { } }
    }

    private inner class Expected : HostKeyRepository {
        private val good = hostKeys.map { it.split(' ') }.filter { it.size == 2 }
        override fun check(h: String?, k: ByteArray): Int =
            if (good.any { it[1] == Base64.encodeToString(k, Base64.NO_WRAP) }) HostKeyRepository.OK else HostKeyRepository.CHANGED
        override fun add(k: HostKey?, ui: UserInfo?) {}
        override fun remove(h: String?, type: String?) {}
        override fun remove(h: String?, type: String?, key: ByteArray?) {}
        override fun getKnownHostsRepositoryID() = "doorman"
        override fun getHostKey(): Array<HostKey> = emptyArray()
        override fun getHostKey(h: String?, type: String?): Array<HostKey> = emptyArray()
    }

    /** The connection; the first shell that asks makes it, the others wait for that. */
    @Synchronized
    fun connect(): Session {
        session?.let { if (it.isConnected) return it else throw IOException("the connection was lost") }
        val jsch = JSch()
        jsch.hostKeyRepository = Expected()
        jsch.addIdentity("terminal", key.private, null, null)
        val s = jsch.getSession(user, host, port)
        session = s
        if (closed) throw IOException("closed")
        s.setConfig("StrictHostKeyChecking", "yes")
        s.setConfig("PreferredAuthentications", "publickey")
        s.setServerAliveInterval(15_000)
        s.setServerAliveCountMax(2)
        var reached = false
        s.setSocketFactory(object : com.jcraft.jsch.SocketFactory {
            override fun createSocket(h: String, p: Int): Socket =
                sockets.createSocket().apply { tcpNoDelay = true; connect(InetSocketAddress(h, p), CONNECT_MS); reached = true }
            override fun getInputStream(k: Socket) = k.getInputStream()
            override fun getOutputStream(k: Socket) = k.getOutputStream()
        })
        try { s.connect(CONNECT_MS) } catch (e: JSchException) {
            throw IOException(when {
                !reached -> "the terminal started, but this phone can't reach port $port on the router. If you connect through your own VPN, allow that port there."
                e.message.orEmpty().contains("HostKey", true) -> "something else answered in the router's place, so nothing was sent to it"
                e.message.orEmpty().contains("Auth", true) -> "the router didn't accept this session's key"
                else -> e.message ?: "no answer from the router"
            })
        }
        if (closed) s.disconnect()      // meanwhile
        return s
    }

    internal companion object { const val CONNECT_MS = 10_000 }
}

/** One shell on the router: a tab of the terminal. */
class SshConnection(
    private val host: SshHost, onOpen: () -> Unit, onOutput: (ByteArray) -> Unit, onClosed: (error: String?) -> Unit,
) : TerminalLink(onOpen, onOutput, onClosed) {
    private val outbox = LinkedBlockingQueue<ByteArray>()
    @Volatile private var channel: ChannelShell? = null

    override fun open(columns: Int, rows: Int) {
        thread(name = "terminal-read", isDaemon = true) {
            var error: String? = null
            try { run(columns, rows) } catch (e: Exception) { error = e.message ?: e.javaClass.simpleName }
            shut()
            ended(error)
        }
    }

    override fun send(data: ByteArray, offset: Int, count: Int) { outbox.add(data.copyOfRange(offset, offset + count)) }

    override fun resize(columns: Int, rows: Int) {
        // Sends a packet, so not on the main thread.
        thread(isDaemon = true) { try { channel?.setPtySize(columns, rows, 0, 0) } catch (e: Exception) { } }
    }

    /** Only this shell: the other tabs keep the connection. */
    override fun hangUp() {
        outbox.add(ByteArray(0))      // wakes the writer
        try { channel?.disconnect() } catch (e: Exception) { }
    }

    private fun run(columns: Int, rows: Int) {
        val s = host.connect()
        if (closed) return
        val c = s.openChannel("shell") as ChannelShell
        c.setPtyType("xterm-256color", columns, rows, 0, 0)
        val input = c.inputStream
        val out = c.outputStream
        channel = c
        c.connect(SshHost.CONNECT_MS)
        if (closed) { c.disconnect(); return }
        thread(name = "terminal-write", isDaemon = true) {
            try {
                while (!closed) {
                    val b = outbox.take()
                    if (b.isNotEmpty()) { out.write(b); out.flush() }
                }
            } catch (e: Exception) { try { c.disconnect() } catch (e: Exception) { } }
        }
        main.post { if (!closed) onOpen() }
        val b = ByteArray(16 * 1024)
        while (!closed) {
            val n = input.read(b)
            if (n < 0) break
            output(b, 0, n)
        }
        // The shell says how it ended, a moment after its last output; without that the connection broke.
        for (i in 0 until 20) { if (closed || c.exitStatus >= 0 || !s.isConnected) break; Thread.sleep(50) }
        if (!closed && c.exitStatus < 0 && !s.isConnected) throw IOException("the connection was lost")
    }
}
