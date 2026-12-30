package com.msinfotech.doorman

import android.content.Context
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.URI

/**
 * Reaching a switch or access point without Tailscale of its own through the
 * main router's. The main router opens a port for it to the tailnet (relay.uc),
 * so its address in the app is the main router's with that port.
 */
object Relay {
    private val PORTS = 8101..8120

    private fun uri(url: String): URI? = try { URI(url) } catch (e: Exception) { null }

    /** The main router's port for [r], or null when it's reached in another way. */
    fun port(r: Router?): Int? = r?.takeIf { !it.direct }?.let { uri(it.url)?.port }?.takeIf { it in PORTS }

    /** The router [r] is reached through. */
    fun mainOf(p: Prefs, r: Router): Router? {
        if (port(r) == null) return null
        val host = uri(r.url)?.host
        return p.routers.firstOrNull { !it.direct && port(it) == null && uri(it.url)?.host == host }
    }

    /** Routers in the app that [r] could be reached through. */
    fun choices(p: Prefs, r: Router): List<Router> = if (!r.direct) emptyList() else p.routers.filter { it.id != r.id && !it.direct && port(it) == null }

    private fun explain(e: Exception, main: Router): Exception =
        if (e.message.orEmpty().contains("unknown action")) Exception("Update Doorman on ${main.name} first: this needs version 4.8.5 or newer.") else e

    /** From now on through [main]; put back when it doesn't answer that way. */
    suspend fun on(c: Context, r: Router, main: Router) {
        val p = Prefs(c)
        val api = Api(c, main.id)
        val a = try { api.post("relay_add", JSONObject().put("ip", uri(r.url)?.host.orEmpty()).put("name", r.name)) }
            catch (e: CancellationException) { throw e } catch (e: Exception) { throw explain(e, main) }
        val port = a.getInt("port")
        p.saveRouter(r.copy(url = "http://${uri(main.url)?.host}:$port", direct = false))
        var why = ""
        for (i in 0 until 4) {
            try { Api(c, r.id).list(); return } catch (e: CancellationException) { p.saveRouter(r); throw e } catch (e: Exception) { why = e.message.orEmpty() }
            delay(2000)
        }
        p.saveRouter(r)
        try { api.post("relay_del", JSONObject().put("port", port)) } catch (e: CancellationException) { throw e } catch (e: Exception) {}
        throw Exception("${main.name} opened the way, but ${r.name} doesn't answer through it: $why")
    }

    /** The address of [r] at home, from the router it's reached through. */
    suspend fun homeAddress(c: Context, r: Router): String {
        val main = mainOf(Prefs(c), r) ?: throw Exception("The router it is reached through is no longer in this app.")
        val all = Api(c, main.id).get("relays").optJSONArray("relays")?.objects().orEmpty()
        return all.firstOrNull { it.optInt("port") == port(r) }?.optString("ip")?.takeIf { it.isNotEmpty() }
            ?: throw Exception("${main.name} no longer passes it on. Set it up again in the list of routers.")
    }

    /**
     * Where the terminal and the router's own pages of [r] are: they aren't passed on, so only at home.
     * Null for a router that isn't reached through another one.
     */
    suspend fun near(c: Context, r: Router?): String? {
        if (r == null || port(r) == null) return null
        val ip = homeAddress(c, r)
        val net = Lan.networkFor(c, ip)
        withContext(Dispatchers.IO) {
            try { (net?.socketFactory?.createSocket() ?: java.net.Socket()).use { it.connect(InetSocketAddress(ip, 8099), 4000) } }
            catch (e: java.io.IOException) { throw IllegalStateException("this works only at home for ${r.name}, because it is reached through another router") }
        }
        return ip
    }

    /** Back to its own address, only at home. */
    suspend fun off(c: Context, r: Router) {
        val p = Prefs(c)
        val ip = homeAddress(c, r)
        close(c, r)
        p.saveRouter(r.copy(url = "http://$ip:8099", direct = true))
    }

    /** Close the port on the main router. */
    suspend fun close(c: Context, r: Router) {
        val main = mainOf(Prefs(c), r) ?: return
        Api(c, main.id).post("relay_del", JSONObject().put("port", port(r)))
    }

    /** Pick the main router (when there are more), then do it. */
    fun ask(a: MainActivity, r: Router) {
        val all = choices(Prefs(a), r)
        val go = { m: Router ->
            a.confirm("Reach ${r.name} through ${m.name}?", TEXT.format(r.name, m.name), "Turn on") {
                a.toast("Asking ${m.name}…")
                a.lifecycleScope.launch {
                    try { on(a, r, m); a.toast("${r.name} now works away from home too"); a.switchRouter() }
                    catch (e: CancellationException) { throw e } catch (e: Exception) { a.info("Didn't work", e.message.orEmpty()) }
                }
            }
        }
        if (all.size == 1) go(all[0])
        else com.google.android.material.dialog.MaterialAlertDialogBuilder(a).setTitle("Which router is it connected to?")
            .setTiles(all.map { it.name }.toTypedArray()) { _, i -> go(all[i]) }.setNegativeButton("Cancel", null).show()
    }

    const val TEXT = "%1\$s needs no Tailscale of its own then: %2\$s passes the app's questions on to it, over your private Tailscale network only. " +
        "Nothing is opened to the internet, and %1\$s still asks for its own key.\n\n" +
        "%2\$s has to be on for this. The terminal and the router's own pages of %1\$s work at home only."
}
