package com.msinfotech.doorman

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import tsbridge.Tsbridge
import java.io.File
import java.net.NetworkInterface

/** The app's own built-in Tailscale node (see tsbridge/tsbridge.go). */
object Tailnet {
    private val lock = Mutex()

    /**
     * Android hides the network list from native code, so hand Tailscale the
     * interfaces as Java sees them. Format matches tsbridge.SetInterfaces.
     */
    fun pushInterfaces() {
        val lines = try {
            NetworkInterface.getNetworkInterfaces()?.toList().orEmpty().mapNotNull { ni ->
                val addrs = ni.interfaceAddresses.mapNotNull { ia ->
                    val host = ia.address?.hostAddress?.substringBefore('%') ?: return@mapNotNull null
                    "$host/${ia.networkPrefixLength}"
                }
                if (addrs.isEmpty()) return@mapNotNull null
                val flags = buildString {
                    if (ni.isUp) append('u')
                    if (ni.isLoopback) append('l')
                    if (ni.isPointToPoint) append('p')
                    if (ni.supportsMulticast()) append('m')
                    if (!ni.isLoopback && !ni.isPointToPoint) append('b')
                }
                "${ni.name}|${ni.index}|${ni.mtu}|$flags|${addrs.joinToString(",")}"
            }
        } catch (e: Exception) {
            emptyList()
        }
        Tsbridge.setInterfaces(lines.joinToString("\n"))
    }

    suspend fun ensureUp(context: Context) = lock.withLock {
        pushInterfaces()
        if (Tsbridge.running()) return@withLock
        val prefs = Prefs(context)
        if (!prefs.joined && prefs.authKey.isEmpty())
            throw IllegalStateException("Sign in with Tailscale first (App settings)")
        val dir = File(context.filesDir, "tailscale").apply { mkdirs() }
        withContext(Dispatchers.IO) {
            Tsbridge.start(dir.absolutePath, if (prefs.joined) "" else prefs.authKey, HOSTNAME)
        }
        if (!prefs.joined) {
            // Joined: the node keeps its identity in `dir`, so drop the key.
            prefs.joined = true
            prefs.authKey = ""
        }
    }

    // The library in this build may be older than this: found by name until every build has it.
    private val forward by lazy { Tsbridge::class.java.methods.firstOrNull { it.name == "startForward" } }
    val canForward: Boolean get() = forward != null

    /** A port on this phone that leads to [target] (host:port) on the tailnet, for one connection. */
    suspend fun forward(target: String): Int = withContext(Dispatchers.IO) {
        try { (forward!!.invoke(null, target) as String).toInt() } catch (e: java.lang.reflect.InvocationTargetException) { throw e.targetException }
    }

    fun address(): String = if (Tsbridge.running()) Tsbridge.address() else ""

    const val HOSTNAME = "device-guard-phone"

    /**
     * Sign in with Tailscale instead of an auth key: returns the login page to
     * open in the browser, or "" when this phone is already signed in.
     */
    suspend fun beginLogin(context: Context): String = lock.withLock {
        pushInterfaces()
        if (Tsbridge.running()) return@withLock ""
        val dir = File(context.filesDir, "tailscale").apply { mkdirs() }
        val url = withContext(Dispatchers.IO) { Tsbridge.beginLogin(dir.absolutePath, HOSTNAME) }
        if (url.isEmpty()) Prefs(context).joined = true
        url
    }

    /** True once the login in the browser has finished. */
    suspend fun loginDone(context: Context): Boolean {
        val done = withContext(Dispatchers.IO) { Tsbridge.loginStatus() } == "running"
        if (done) Prefs(context).apply { joined = true; authKey = "" }
        return done
    }

    /** Disconnect to save battery; keeps the identity, so the next request reconnects. */
    fun stop() {
        if (Tsbridge.running()) Tsbridge.stop()
    }

    /** Forget this phone's tailnet identity (needs a new auth key afterwards). */
    fun reset(context: Context) {
        Tsbridge.stop()
        File(context.filesDir, "tailscale").deleteRecursively()
        Prefs(context).joined = false
    }
}
