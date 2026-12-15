package com.msinfotech.doorman

import android.content.Context
import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.JSch
import com.jcraft.jsch.Session
import com.jcraft.jsch.UserInfo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL

/**
 * SSH to a router with its admin password, for setting up Doorman on it. The
 * password is only kept in memory for the connection; it is never saved.
 *
 * The router's SSH key is remembered after the first connection: if another
 * machine answers at that address later, the app refuses to send it the
 * password.
 */
class RouterSsh(private val ctx: Context, val host: String,
                /** What the router's key is remembered under, when its address changes or another router uses it too. */
                private val keyName: String = host, private val port: Int = 22,
                /** The only keys to accept, when they are already known from elsewhere. */
                private val expected: Set<String>? = null) : AutoCloseable {
    private val jsch = JSch()
    private var session: Session? = null
    var fingerprint: String = ""; private set

    /** Remembered host keys, one per router address, in app-private storage. */
    private inner class Known : HostKeyRepository {
        private val p = ctx.getSharedPreferences("ssh_known", Context.MODE_PRIVATE)
        override fun check(h: String, key: ByteArray): Int {
            val k = android.util.Base64.encodeToString(key, android.util.Base64.NO_WRAP)
            if (expected != null) return if (k in expected) { p.edit().putString(keyName, k).apply(); HostKeyRepository.OK }
                                         else HostKeyRepository.CHANGED
            val seen = p.getString(keyName, null) ?: return HostKeyRepository.NOT_INCLUDED
            return if (seen == k) HostKeyRepository.OK
                   else HostKeyRepository.CHANGED
        }
        override fun add(k: HostKey, ui: UserInfo?) { p.edit().putString(keyName, k.key).apply() }
        override fun remove(h: String?, type: String?) { p.edit().remove(keyName).apply() }
        override fun remove(h: String?, type: String?, key: ByteArray?) { p.edit().remove(keyName).apply() }
        override fun getKnownHostsRepositoryID() = "doorman"
        override fun getHostKey(): Array<HostKey> = emptyArray()
        override fun getHostKey(h: String?, type: String?): Array<HostKey> = emptyArray()
    }

    suspend fun connect(user: String, password: String) = withContext(Dispatchers.IO) {
        jsch.hostKeyRepository = Known()
        val s = jsch.getSession(user, host, port)
        s.setPassword(password)
        s.setServerAliveInterval(15_000)   // stays up while you log in to Tailscale in the browser
        // A new router's key is accepted and remembered ("no"); once one is
        // remembered, only that key is accepted ("yes"), checked before the
        // password is sent.
        val known = expected != null || ctx.getSharedPreferences("ssh_known", Context.MODE_PRIVATE).contains(keyName)
        s.setConfig("StrictHostKeyChecking", if (known) "yes" else "no")
        s.setConfig("PreferredAuthentications", "password,keyboard-interactive")
        s.userInfo = object : UserInfo, com.jcraft.jsch.UIKeyboardInteractive {
            override fun getPassphrase(): String? = null
            override fun getPassword(): String = password
            override fun promptPassword(message: String?) = true
            override fun promptPassphrase(message: String?) = false
            override fun promptYesNo(message: String?) = false
            override fun showMessage(message: String?) {}
            override fun promptKeyboardInteractive(dest: String?, name: String?, instr: String?, prompt: Array<out String>?, echo: BooleanArray?) =
                Array(prompt?.size ?: 0) { password }
        }
        // The router's WiFi may have no internet: don't let Android use mobile data for this.
        val net = Lan.networkFor(ctx, host)
        if (net != null) s.setSocketFactory(object : com.jcraft.jsch.SocketFactory {
            override fun createSocket(h: String, port: Int): java.net.Socket =
                net.socketFactory.createSocket().apply { connect(java.net.InetSocketAddress(h, port), 15_000) }
            override fun getInputStream(k: java.net.Socket): java.io.InputStream = k.getInputStream()
            override fun getOutputStream(k: java.net.Socket): java.io.OutputStream = k.getOutputStream()
        })
        try {
            s.connect(15_000)
        } catch (e: com.jcraft.jsch.JSchException) {
            val m = e.message.orEmpty()
            throw Exception(when {
                m.contains("HostKey has been changed", true) || m.contains("reject HostKey", true) ->
                    "The router at $host has a different SSH key than last time. If you didn't reset or replace it, " +
                        "something else may be pretending to be your router, so the password wasn't sent. " +
                        "If you did reset it, tap \"Forget this router's key\" and try again."
                m.contains("Auth fail", true) || m.contains("Auth cancel", true) ->
                    "Wrong username or password (or the router only allows SSH keys)."
                m.contains("timeout", true) || m.contains("refused", true) || m.contains("UnknownHost", true) ||
                    m.contains("failed to connect", true) || m.contains("unreachable", true) ->
                    "Can't reach $host on port $port. Is the phone on the router's WiFi, and is the address right?"
                else -> m
            })
        }
        fingerprint = s.hostKey.getFingerPrint(jsch)
        session = s
    }

    /** After a reset the router has a new key: forget the old one. */
    fun forgetKey() { ctx.getSharedPreferences("ssh_known", Context.MODE_PRIVATE).edit().remove(keyName).apply() }

    /** Remember this router's key under another name too. */
    fun rememberAs(name: String) {
        val p = ctx.getSharedPreferences("ssh_known", Context.MODE_PRIVATE)
        p.getString(keyName, null)?.let { p.edit().putString(name, it).apply() }
    }

    /** Run a command; each output line goes to [line]. Returns the exit code. */
    suspend fun exec(cmd: String, stdin: ByteArray? = null, line: (String) -> Unit = {}): Int = withContext(Dispatchers.IO) {
        val ch = session!!.openChannel("exec") as ChannelExec
        ch.setCommand("$cmd 2>&1")
        val input = ch.inputStream
        val out = ch.outputStream
        ch.connect(15_000)
        if (stdin != null) { out.write(stdin); out.flush() }
        out.close()
        input.bufferedReader().forEachLine { line(it) }
        while (!ch.isClosed) Thread.sleep(50)
        val code = ch.exitStatus
        ch.disconnect()
        code
    }

    suspend fun upload(path: String, data: ByteArray) {
        val r = exec("cat > '$path'", data)
        if (r != 0) throw Exception("Couldn't copy the file to the router")
    }

    override fun close() { session?.disconnect() }
}

/** The Doorman package for the router, matching this app's version. */
object RouterPackage {
    private fun fileName(ver: String, ext: String) = if (ext == "apk") "doorman-$ver-r1.apk" else "doorman_$ver-r1_all.ipk"

    /** The package carried inside this app as (file name, content), or null in builds without it. */
    fun bundled(ctx: Context, ext: String): Pair<String, ByteArray>? = fileName(Updater.appVersion(ctx), ext).let { name ->
        try { name to ctx.assets.open("router/$name").use { it.readBytes() } } catch (e: java.io.IOException) { null }
    }

    /** GitHub builds carry it inside the app; others download it from the matching release. */
    suspend fun get(ctx: Context, ext: String, progress: (String) -> Unit): ByteArray = withContext(Dispatchers.IO) {
        val ver = Updater.appVersion(ctx)
        val name = fileName(ver, ext)
        bundled(ctx, ext)?.let { return@withContext it.second }
        progress("Downloading the router package from GitHub…")
        val c = URL("https://github.com/darsaliq00/doorman/releases/download/v$ver/$name").openConnection() as HttpURLConnection
        c.connectTimeout = 15_000; c.readTimeout = 30_000
        if (c.responseCode != 200) throw Exception("Couldn't download $name (HTTP ${c.responseCode})")
        c.inputStream.use { it.readBytes() }
    }

    /** The setup script that runs on the router (assets/router-setup.sh). */
    fun script(ctx: Context): ByteArray = asset(ctx, "router-setup.sh")

    /** A shell script from the assets, with line ends a router understands. */
    fun asset(ctx: Context, name: String): ByteArray =
        ctx.assets.open(name).use { it.readBytes() }.toString(Charsets.UTF_8).replace("\r", "").toByteArray()
}
