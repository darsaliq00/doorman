package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.text.InputType
import android.widget.LinearLayout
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
    private var busy: String? = null
    private val past = mutableListOf<Int>()   // the signal of the last minute
    @Volatile private var progress: Walk.Progress? = null
    @Volatile private var stop = false
    private var measuring: MeasureView? = null
    private val prefs = Prefs(a)
    private val id get() = prefs.current?.id ?: ""

    override suspend fun load() {
        val d = a.api.get("walk")
        old = d.has("error"); at = d.takeIf { !old }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        measuring = null
        if (old) { root.card { row("Update the router for this", NEEDS_4100) }; return }
        busy?.let { room ->
            measuring = MeasureView(root, room) { stop = true }.apply { show(); progress?.let { set(it) } }
            return
        }
        val rooms = rooms()
        LiveMeter(root, past).show()
        root.card { buttons("Measure this room" to { name() }) }
        root.note("Go to a room, stand where you use the WiFi, and measure. It takes about 5 seconds and uses no internet data.")
        if (rooms.isNotEmpty()) {
            root.sectionTitle("Your rooms")
            root.roomsSummary(rooms.map { it.optString("name") to it.optInt("signal") })
            rooms.forEach { r -> room(root, r) }
            advice(root, rooms)
            root.card { row("House map", "Your rooms as a picture, and where an access point fits") { a.openSub(HouseMapPage(a)) } }
            root.card {
                buttons("Share" to { share(rooms) }, "Start over" to { a.confirm("Forget these rooms?", "All ${rooms.size} results are deleted on this phone.", "Forget") { save(emptyList()); a.redraw() } }, outlined = true)
            }
        }
        root.note("The speed is between this phone and the router, not your internet speed. A slow router or phone limits it too. What the signal is enough for is judged from the signal alone.")
    }

    private fun room(root: LinearLayout, r: JSONObject) {
        val more = r.optString("band") + if (r.optBoolean("other")) " · through another access point" else ""
        root.roomCard(r.optString("name"), r.optInt("signal"), r.optDouble("mbps", 0.0), more, r.optJSONObject("before")?.optInt("signal")) {
            MaterialAlertDialogBuilder(a).setTitle(r.optString("name")).setTiles(arrayOf("Measure again", "Remove")) { _, i ->
                if (i == 0) measure(r.optString("name")) else { save(rooms().filter { it.optString("name") != r.optString("name") }); a.redraw() }
            }.setNegativeButton("Close", null).show()
        }
    }

    private fun advice(root: LinearLayout, rooms: List<JSONObject>) {
        val weak = rooms.filter { it.optInt("signal") < FAIR }.sortedBy { it.optInt("signal") }; val slow = rooms.filter { it.optInt("signal") >= FAIR && it.optDouble("mbps") in 0.1..15.0 }
        // The house map knows better, once the rooms and the router are in their places.
        val best = HousePlan.stored(prefs, id).best()?.name
        val good = rooms.firstOrNull { it.optString("name") == best } ?: rooms.filter { it.optInt("signal") >= FAIR }.minByOrNull { it.optInt("signal") }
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
        busy = room; progress = null; stop = false; a.redraw(); a.toTop()
        a.act {
            try {
                val r = withContext(Dispatchers.IO) { Walk.measure(a, w.optString("ip"), w.optInt("port", 8099), w.optString("code"), { stop }) { p -> progress = p; a.runOnUiThread { measuring?.set(p) } } }
                if (r == null) return@act
                val before = rooms().firstOrNull { it.optString("name") == room }?.apply { remove("before") }
                save(rooms().filter { it.optString("name") != room } + r.put("name", room).put("time", System.currentTimeMillis() / 1000).apply { if (before != null) put("before", before) })
            } finally { busy = null }
        }
    }

    private fun rooms() = try { JSONArray(prefs.walk(id)).objects() } catch (e: org.json.JSONException) { emptyList() }
    private fun save(l: List<JSONObject>) = prefs.setWalk(id, JSONArray(l).toString())

    private fun text(r: JSONObject) = "${r.optInt("signal")} dBm · ${"%.0f".format(r.optDouble("mbps"))} Mbps · ${r.optString("band")}" + if (r.optBoolean("other")) " · through another access point" else ""

    private fun share(rooms: List<JSONObject>) = a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
        .putExtra(Intent.EXTRA_TEXT, "WiFi walk test\n\n" + rooms.joinToString("\n") { "${it.optString("name")}: ${word(it.optInt("signal"))}, ${text(it)}" }), "Share"))

    companion object {
        private val FAIR = Level.STEPS[0]
        internal val ROOMS = listOf("Living room", "Bedroom", "Kitchen", "Bathroom", "Office", "Children's room", "Hall", "Upstairs", "Balcony", "Garden")
        fun word(s: Int) = Level.of(s).word
    }
}

/** The measuring itself. */
object Walk {
    class Radio(val signal: Int, val band: String, val channel: Int)
    /** How far a measurement is: 0 to 1, the speeds so far in Mbps, and the last signal. */
    class Progress(val part: Float, val speeds: List<Double>, val signal: Int?)
    const val SECONDS = 4

    /** How this phone hears the WiFi, or null when it isn't on one. */
    @Suppress("DEPRECATION")
    fun radio(c: Context): Radio? {
        val i = (c.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager).connectionInfo ?: return null
        if (i.rssi !in -110..-1 || i.networkId == -1 && i.frequency <= 0) return null
        return Radio(i.rssi, when { i.frequency >= 5925 -> "6 GHz"; i.frequency >= 4900 -> "5 GHz"; else -> "2.4 GHz" }, channel(i.frequency))
    }

    fun channel(mhz: Int) = when { mhz == 2484 -> 14; mhz < 4900 -> (mhz - 2407) / 5; mhz >= 5925 -> (mhz - 5950) / 5; else -> (mhz - 5000) / 5 }

    /** Null when it was stopped on the way. [tell] hears how it goes, on this thread. */
    fun measure(c: Context, ip: String, port: Int, code: String, stopped: () -> Boolean, tell: (Progress) -> Unit): JSONObject? {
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
        // The speed of each quarter second, for the picture on screen only.
        val speeds = mutableListOf<Double>(); var part = 0L; var partFrom = 0L
        open("a=walk_data&mb=60").run {
            connectTimeout = 4000; readTimeout = 4000
            try {
                val s = inputStream; val buf = ByteArray(65536); val start = System.nanoTime(); var heard = start; partFrom = start
                while (true) {
                    val n = s.read(buf); val t = System.nanoTime()
                    if (n < 0 || t - start > SECONDS * 1_000_000_000L || stopped()) break
                    part += n
                    if (t - partFrom > 250_000_000L) { speeds += part * 8000.0 / (t - partFrom); part = 0; partFrom = t; tell(Progress((t - start) / (SECONDS * 1e9f), speeds.toList(), signals.lastOrNull())) }
                    // The first half second only warms up.
                    if (t - start > 500_000_000L) { if (from == 0L) from = t else bytes += n; to = t }
                    if (t - heard > 700_000_000L) { heard = t; hear() }
                }
            } catch (e: java.io.IOException) { if (bytes == 0L) throw IllegalStateException("the WiFi is too weak here to measure, or it was lost") } finally { disconnect() }
        }
        if (stopped()) return null
        hear()
        val r = radio(c)
        if (signals.isEmpty() || r == null) throw IllegalStateException("this phone isn't on WiFi")
        return JSONObject().put("signal", signals.sorted()[signals.size / 2]).put("band", r.band)
            .put("mbps", if (to > from) bytes * 8000.0 / (to - from) else 0.0).put("other", look.isNull("heard"))
    }
}
