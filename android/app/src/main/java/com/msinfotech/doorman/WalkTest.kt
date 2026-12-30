package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.text.InputType
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * WiFi → Walk test: walk through the house with the phone and measure every
 * room: signal, and how fast data really comes from the router over the WiFi.
 * The results stay on this phone. The measuring goes straight over the WiFi
 * with a code from the router (router: walk.uc), also when the app is
 * connected through Tailscale.
 */
class WalkPage(a: MainActivity) : SubPage(a) {
    override val title = "WiFi walk test"
    private var old = false
    private var at: JSONObject? = null        // address and code
    private var live: TextView? = null
    private var busy: String? = null
    private val prefs = Prefs(a)
    private val id get() = prefs.current?.id ?: ""

    override suspend fun load() {
        val d = a.api.get("walk")
        old = d.has("error"); at = d.takeIf { !old }
    }

    override suspend fun tick(): Boolean { live?.text = now(); return false }

    override fun render(root: LinearLayout) {
        errorCard(root)
        live = null
        if (old) { root.card { row("Update the router for this", NEEDS_4100) }; return }
        val rooms = rooms()
        root.card {
            val r = row("Signal here", now(), icon = R.drawable.ic_wifi)
            live = (r.getChildAt(1) as? LinearLayout)?.getChildAt(1) as? TextView
            note("Go to a room, stand where you use the WiFi, and measure. It takes about 5 seconds and uses no internet data.")
            buttons((busy?.let { "Measuring $it…" } ?: "Measure this room") to { if (busy == null) name() })
        }
        if (rooms.isNotEmpty()) {
            root.sectionTitle("Rooms")
            root.card { rooms.forEach { r -> room(r) } }
            advice(root, rooms)
            root.card {
                buttons("Share" to { share(rooms) }, "Start over" to { a.confirm("Forget these rooms?", "All ${rooms.size} results are deleted on this phone.", "Forget") { save(emptyList()); a.redraw() } }, outlined = true)
            }
        }
        root.note("The speed is between this phone and the router, not your internet speed. A slow router or phone limits it too. Keep the phone on WiFi and stand still while it measures.")
    }

    private fun LinearLayout.room(r: JSONObject) {
        val before = r.optJSONObject("before")
        row("${dot(r.optInt("signal"))} ${r.optString("name")}", text(r) + (before?.let { "\nBefore: ${text(it)}" } ?: ""), trailing = word(r.optInt("signal"))) {
            MaterialAlertDialogBuilder(a).setTitle(r.optString("name")).setTiles(arrayOf("Measure again", "Remove")) { _, i ->
                if (i == 0) measure(r.optString("name")) else { save(rooms().filter { it.optString("name") != r.optString("name") }); a.redraw() }
            }.setNegativeButton("Close", null).show()
        }
    }

    private fun advice(root: LinearLayout, rooms: List<JSONObject>) {
        val weak = rooms.filter { it.optInt("signal") < FAIR }.sortedBy { it.optInt("signal") }; val slow = rooms.filter { it.optInt("signal") >= FAIR && it.optDouble("mbps") in 0.1..15.0 }
        val good = rooms.filter { it.optInt("signal") >= FAIR }.minByOrNull { it.optInt("signal") }
        root.card(if (weak.isEmpty() && slow.isEmpty()) null else a.color(R.color.waiting_bg)) {
            when {
                weak.isNotEmpty() -> row("Weak: ${weak.joinToString { it.optString("name") }}", "An access point or mesh router helps. Put it about halfway, where the signal is still good" +
                    (good?.let { ", for example near ${it.optString("name")} (${it.optInt("signal")} dBm)" } ?: "") + ". Not in the weak room itself: there it has no good signal to pass on.", icon = R.drawable.ic_m_info)
                slow.isNotEmpty() -> row("Good signal, but slow: ${slow.joinToString { it.optString("name") }}", "Often a crowded channel, or the phone is on 2.4 GHz. Try Best channel, or 5 GHz.", icon = R.drawable.ic_m_info)
                rooms.size == 1 -> row("Good here", "Measure the other rooms too, the far ones first.", icon = R.drawable.ic_m_check_circle)
                else -> row("Good everywhere you measured", "No access point needed for these rooms.", icon = R.drawable.ic_m_check_circle)
            }
        }
    }

    private fun name() {
        val have = rooms().map { it.optString("name") }
        val list = have + ROOMS.filter { it !in have }
        MaterialAlertDialogBuilder(a).setTitle("Which room is this?")
            .setItems((list + "Another name…").toTypedArray()) { _, i ->
                if (i < list.size) measure(list[i])
                else a.formDialog("Name of the room", listOf(Triple("Name", "", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES)), ok = "Measure") { (n) -> if (n.isNotBlank()) measure(n.take(30)) }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun measure(room: String) {
        if (busy != null) return
        val w = at ?: return
        busy = room; a.redraw()
        a.act {
            try {
                val r = withContext(Dispatchers.IO) { Walk.measure(a, w.optString("ip"), w.optInt("port", 8099), w.optString("code")) }
                val before = rooms().firstOrNull { it.optString("name") == room }?.apply { remove("before") }
                save(rooms().filter { it.optString("name") != room } + r.put("name", room).put("time", System.currentTimeMillis() / 1000).apply { if (before != null) put("before", before) })
            } finally { busy = null }
        }
    }

    private fun rooms() = try { JSONArray(prefs.walk(id)).objects() } catch (e: org.json.JSONException) { emptyList() }
    private fun save(l: List<JSONObject>) = prefs.setWalk(id, JSONArray(l).toString())

    private fun now() = Walk.radio(a)?.let { "${it.signal} dBm, ${word(it.signal).lowercase()} · ${it.band}" } ?: "Not on WiFi"

    private fun text(r: JSONObject) = "${r.optInt("signal")} dBm · ${"%.0f".format(r.optDouble("mbps"))} Mbps · ${r.optString("band")}" + if (r.optBoolean("other")) " · through another access point" else ""

    private fun share(rooms: List<JSONObject>) = a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
        .putExtra(Intent.EXTRA_TEXT, "WiFi walk test\n\n" + rooms.joinToString("\n") { "${it.optString("name")}: ${word(it.optInt("signal"))}, ${text(it)}" }), "Share"))

    companion object {
        private const val FAIR = -72
        private val ROOMS = listOf("Living room", "Bedroom", "Kitchen", "Bathroom", "Office", "Children's room", "Hall", "Upstairs", "Balcony", "Garden")
        fun word(s: Int) = when { s >= -58 -> "Very good"; s >= -66 -> "Good"; s >= FAIR -> "Fair"; else -> "Weak" }
        private fun dot(s: Int) = when { s >= -66 -> "🟢"; s >= FAIR -> "🟡"; else -> "🔴" }
    }
}

/** The measuring itself. */
object Walk {
    class Radio(val signal: Int, val band: String)

    /** How this phone hears the WiFi, or null when it isn't on one. */
    @Suppress("DEPRECATION")
    fun radio(c: Context): Radio? {
        val i = (c.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager).connectionInfo ?: return null
        if (i.rssi !in -110..-1 || i.networkId == -1 && i.frequency <= 0) return null
        return Radio(i.rssi, when { i.frequency >= 5925 -> "6 GHz"; i.frequency >= 4900 -> "5 GHz"; else -> "2.4 GHz" })
    }

    fun measure(c: Context, ip: String, port: Int, code: String): JSONObject {
        fun open(q: String): HttpURLConnection {
            val u = URL("http://$ip:$port/cgi-bin/api?$q&code=$code")
            return (Lan.wifiFor(c, ip)?.openConnection(u) ?: throw IllegalStateException("this phone isn't on the router's WiFi")) as HttpURLConnection
        }
        val look = open("a=walk_look").run {
            connectTimeout = 4000; readTimeout = 8000
            try { JSONObject((if (responseCode >= 400) errorStream else inputStream).bufferedReader().use { it.readText() }) }
            catch (e: java.io.IOException) { throw IllegalStateException("no answer from the router over this WiFi") } finally { disconnect() }
        }
        if (look.has("error")) throw IllegalStateException(look.getString("error") + ". Open this page again")
        val signals = mutableListOf<Int>()
        fun hear() { radio(c)?.let { signals += it.signal } }
        hear()
        var bytes = 0L; var from = 0L; var to = 0L
        open("a=walk_data&mb=60").run {
            connectTimeout = 4000; readTimeout = 4000
            try {
                val s = inputStream; val buf = ByteArray(65536); val start = System.nanoTime(); var heard = start
                while (true) {
                    val n = s.read(buf); val t = System.nanoTime()
                    if (n < 0 || t - start > 4_000_000_000L) break
                    // The first half second only warms up.
                    if (t - start > 500_000_000L) { if (from == 0L) from = t else bytes += n; to = t }
                    if (t - heard > 700_000_000L) { heard = t; hear() }
                }
            } catch (e: java.io.IOException) { if (bytes == 0L) throw IllegalStateException("the WiFi is too weak here to measure, or it was lost") } finally { disconnect() }
        }
        hear()
        val r = radio(c)
        if (signals.isEmpty() || r == null) throw IllegalStateException("this phone isn't on WiFi")
        return JSONObject().put("signal", signals.sorted()[signals.size / 2]).put("band", r.band)
            .put("mbps", if (to > from) bytes * 8000.0 / (to - from) else 0.0).put("other", look.isNull("heard"))
    }
}
