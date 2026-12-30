package com.msinfotech.doorman

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.LocationManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.abs
import kotlin.math.atan2

/** WiFi → WiFi radar: the own devices around the router, the way to the router, and the networks around. */
class RadarPage(a: MainActivity, private var part: Int = DEVICES) : SubPage(a) {
    override val title = "WiFi radar"
    private var devices: List<JSONObject>? = null
    private var own: Set<String> = emptySet()         // the names of the own WiFi
    private var nets: List<Around.Net> = emptyList()
    private var fromRouter = false                    // the router listened, not the phone
    private var old = false
    private var band = ""
    private var radar: RadarView? = null
    private var shown = ""
    private val finder = Finder(a)

    override suspend fun load() {
        when (part) {
            DEVICES -> devices = a.api.get("wifi_clients").let { d -> if (d.has("error")) throw IllegalStateException(d.optString("error")); d.optJSONArray("clients")?.objects().orEmpty().filter { it.has("signal") } }
            FIND -> finder.at = try { a.api.get("walk").takeIf { !it.has("error") } } catch (e: Exception) { null }
            else -> {
                if (own.isEmpty()) own = a.api.get("wifi").optJSONArray("networks")?.objects().orEmpty().map { it.optString("ssid") }.filter { it.isNotEmpty() }.toSet()
                if (!fromRouter && Around.ready(a)) { Around.listen(a); nets = Around.heard(a, own) }
            }
        }
    }

    override suspend fun tick(): Boolean {
        val before = shown
        try {
            when {
                part == DEVICES -> { load(); radar?.set(blips()) }
                part == AROUND && !fromRouter && Around.ready(a) -> { Around.listen(a); nets = Around.heard(a, own); radar?.set(blips()) }
                else -> return false
            }
        } catch (e: Exception) { return false }        // one missed look: the old one stays
        return mark() != before
    }

    /** Changes when the list below should be drawn again: a few dB up and down is no reason. */
    private fun mark() = if (part == DEVICES) devices.orEmpty().sortedBy { it.optString("mac") }.joinToString { it.optString("mac") + Level.of(it.optInt("signal")) }
        else inBand().sortedBy { it.id }.joinToString { it.id + it.channel + Level.of(it.dbm) }

    private fun name(d: JSONObject) = d.optString("name").ifEmpty { d.optString("mac") }
    private fun inBand() = nets.filter { it.band == band }
    private fun blips() = if (part == DEVICES) devices.orEmpty().map { Blip(it.optString("mac"), name(it), it.optInt("signal")) }
        else inBand().map { Blip(it.id, it.name, it.dbm, it.own) }

    override fun render(root: LinearLayout) {
        radar = null
        root.choose(listOf("Devices", "Find router", "Around you"), part) { part = it; error = null; a.redraw(); a.refresh() }
        if (part != FIND) errorCard(root)
        when (part) { DEVICES -> devices(root); FIND -> finder.show(root); else -> around(root) }
        shown = mark()
    }

    private fun radar(root: LinearLayout, routerInside: Boolean, text: String, tapped: (Blip) -> Unit) = root.card {
        pad(); radar = RadarView(a, routerInside, tapped).also { it.set(blips()); addView(it) }
        line(text, 13.5f, R.color.ink_soft, center = true).setPadding(0, a.dp(8), 0, 0)
    }

    // --- The own devices ---

    private fun devices(root: LinearLayout) {
        val list = devices ?: run { if (error == null) root.card { row("Listening…") }; return }
        radar(root, true, "Middle: your router. Near the edge: weak signal.") { a.openDevice(it.id) }
        if (list.isEmpty()) { root.note("No device is on this router's WiFi now."); return }
        val weak = list.filter { Level.of(it.optInt("signal")) == Level.WEAK }
        if (weak.isNotEmpty()) root.card(a.color(R.color.waiting_bg)) {
            row(if (weak.size == 1) "${name(weak[0])} is at the edge" else "${weak.size} devices are at the edge", "Move them or the router closer, or add an access point. The walk test helps to find the place for it.", icon = R.drawable.ic_m_info)
        }
        root.card { list.sortedBy { it.optInt("signal") }.forEach { d -> signalRow(name(d), d.optInt("signal"), Around.band(d.optString("band"))) { a.openDevice(d.optString("mac")) } } }
        root.note("Distance from the middle is the signal the router hears, so a wall counts as distance too. The side of a dot means nothing: a router can't tell where a device stands. Devices on other access points are not here.")
    }

    // --- The networks around ---

    private fun around(root: LinearLayout) {
        if (!fromRouter && !Around.allowed(a)) { ask(root); return }
        if (!fromRouter && !Around.locationOn(a)) {
            root.card {
                row("Location is off", "Android only shows the WiFi networks around you while Location is on. Doorman doesn't use where you are.", icon = R.drawable.ic_m_info)
                buttons("Turn on" to { a.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)) })
            }
            routerInstead(root); return
        }
        if (old) { root.card { row("Update the router for this", NEEDS_4110) }; root.card { buttons("Listen with the phone" to { old = false; fromRouter = false; a.refresh() }) }; return }
        val bands = Around.BANDS.filter { b -> nets.any { it.band == b } }
        if (bands.isEmpty()) { root.card { row("Listening…", if (fromRouter) null else "This can take a few seconds.") }; return }
        if (band !in bands) band = nets.filter { it.own }.maxByOrNull { it.dbm }?.band ?: bands[0]
        if (bands.size > 1) root.choose(bands, bands.indexOf(band)) { band = bands[it]; a.redraw() }
        val list = inBand().sortedByDescending { it.dbm }
        radar(root, fromRouter, if (fromRouter) "Middle: your router. Near the edge: weak signal." else "Middle: you. Near the edge: weak signal.") { b -> list.firstOrNull { it.id == b.id }?.let { info(it) } }
        val mine = list.firstOrNull { it.own }; val near = mine?.let { m -> list.filter { !it.own && Around.near(it, m) } }.orEmpty()
        if (mine != null) root.card(if (near.isEmpty()) null else a.color(R.color.waiting_bg)) {
            if (near.isEmpty()) row("Your channel is free", "No other network heard on or next to channel ${mine.channel}.", icon = R.drawable.ic_m_check_circle)
            else {
                val who = near.filter { it.name != Around.HIDDEN }.take(2).map { it.name }
                row(if (who.isEmpty() || near.size > 2) "${near.size} networks share your channel" else "${who.joinToString(" and ")} ${if (who.size == 1) "shares" else "share"} your channel",
                    "On or next to channel ${mine.channel}. Everyone there takes turns, so your WiFi gets slower while they use theirs.", icon = R.drawable.ic_m_info)
                if (a.can("wifi")) buttons("Look for a quieter channel" to { WifiDoctor.scan(a) }, outlined = true)
            }
        }
        root.card { list.take(40).forEach { n -> signalRow(n.name + if (n.own) " (yours)" else "", n.dbm, "channel ${n.channel}") { info(n) } } }
        if (list.size > RadarView.MOST) root.note("The radar shows the ${RadarView.MOST} strongest.")
        root.note((if (fromRouter) "Heard by your router, where it stands." else "Heard by this phone, where you are. Android lets an app listen only a few times a minute, so walk slowly.") +
            " Distance from the middle is the signal. The side of a dot means nothing: nobody can tell where a network comes from.")
        root.card { if (fromRouter) buttons("Listen again" to { routerScan() }, "Use the phone" to { fromRouter = false; nets = emptyList(); a.redraw(); a.refresh() }) else if (a.can("wifi")) buttons("Let the router listen" to { routerScan() }, outlined = true) }
    }

    private fun ask(root: LinearLayout) {
        root.card {
            row("See the networks around you", "Android calls this \"location\", because a list of networks can tell where you are. Doorman shows the list and forgets it: nothing is kept or sent.", icon = R.drawable.ic_m_info)
            buttons("Allow" to {
                if (asked && !a.shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_FINE_LOCATION))
                    a.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", a.packageName, null)))
                else { asked = true; a.requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION), 2) }
            })
        }
        routerInstead(root)
    }

    private fun routerInstead(root: LinearLayout) { if (a.can("wifi")) { root.card { buttons("Let the router listen" to { routerScan() }, outlined = true) }; root.note("Works without that permission. Shows what your router hears, where it stands.") } }

    private fun routerScan() = a.confirm("Let the router listen?", "It listens to the networks around it for a few seconds. WiFi can pause briefly while it does.", "Listen") {
        a.toast("Listening…")
        a.act {
            val radios = a.api.post("wifi_scan").optJSONArray("radios")?.objects().orEmpty()
            fromRouter = true; old = radios.isNotEmpty() && radios.none { it.has("nets") }; nets = Around.fromRouter(radios)
        }
    }

    private fun info(n: Around.Net) = a.info(n.name, "${Level.of(n.dbm).word}, ${n.dbm} dBm\n${n.band}, channel ${n.channel}".replace(" -", " −") + if (n.own) "\nYour own WiFi" else "")

    companion object {
        const val DEVICES = 0; const val FIND = 1; const val AROUND = 2
        private var asked = false
    }
}

/** The WiFi networks this phone or the router hears. */
@Suppress("DEPRECATION")
object Around {
    class Net(val id: String, val name: String, val dbm: Int, val band: String, val channel: Int, val own: Boolean)
    const val HIDDEN = "Hidden network"
    val BANDS = listOf("2.4 GHz", "5 GHz", "6 GHz")
    private var last = 0L

    fun band(b: String) = when (b) { "6g" -> BANDS[2]; "5g" -> BANDS[1]; else -> BANDS[0] }
    private fun wifi(c: Context) = c.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    fun allowed(c: Context) = ContextCompat.checkSelfPermission(c, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
    fun locationOn(c: Context) = LocationManagerCompat.isLocationEnabled(c.getSystemService(Context.LOCATION_SERVICE) as LocationManager)
    fun ready(c: Context) = allowed(c) && locationOn(c)

    /** Android allows four in two minutes. */
    fun listen(c: Context) { val t = SystemClock.elapsedRealtime(); if (last == 0L || t - last > 31_000) { last = t; try { wifi(c).startScan() } catch (e: SecurityException) { } } }

    @SuppressLint("MissingPermission")
    fun heard(c: Context, own: Set<String>): List<Net> = one(wifi(c).scanResults.orEmpty().map { r ->
        val f = r.frequency; val b = if (f >= 5925) BANDS[2] else if (f >= 4900) BANDS[1] else BANDS[0]; val s = r.SSID.orEmpty()
        Net(if (s.isEmpty()) r.BSSID.orEmpty() else "$s $b", s.ifEmpty { HIDDEN }, r.level, b, Walk.channel(f), s.isNotEmpty() && s in own)
    })

    fun fromRouter(radios: List<JSONObject>): List<Net> = one(radios.flatMap { r ->
        val b = band(r.optString("band"))
        r.optJSONArray("nets")?.objects().orEmpty().mapIndexed { i, n -> val s = n.optString("ssid"); Net(if (s.isEmpty()) "hidden $b $i" else "$s $b", s.ifEmpty { HIDDEN }, n.optInt("signal"), b, n.optInt("channel"), n.optBoolean("own")) }
    })

    /** A name that several access points send is one network: the strongest of them. */
    private fun one(l: List<Net>) = l.sortedByDescending { it.dbm }.distinctBy { it.id }

    /** Do these two get in each other's way? On 2.4 GHz channels overlap; above it 80 MHz blocks are the usual width. */
    fun near(x: Net, y: Net) = x.band == y.band && if (x.band == BANDS[0]) abs(x.channel - y.channel) <= 4 else block(x) == block(y)
    private fun block(n: Net) = when { n.band == BANDS[2] -> (n.channel - 1) / 16; n.channel < 100 -> (n.channel - 36) / 16; n.channel < 149 -> 10 + (n.channel - 100) / 16; else -> 20 + (n.channel - 149) / 16 }
}

/**
 * The way to the router: the body of the person holding the phone blocks some
 * of the signal, so it is strongest when they face the router. How the router
 * hears the phone changes at once; the phone's own number only every few
 * seconds, so it is used only when another access point has the phone.
 */
class Finder(private val a: MainActivity) {
    var at: JSONObject? = null
    private var turn: Turn? = null; private var found: Turn.Found? = null
    private var heading: Double? = null
    private var running: Job? = null
    private var view: TurnView? = null; private var title: TextView? = null; private var sub: TextView? = null
    private val sensors = a.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    // The first one needs no compass, so metal nearby doesn't turn it.
    private val sensor = sensors.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR) ?: sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)

    private val listener = object : SensorEventListener {
        private val m = FloatArray(9)
        override fun onAccuracyChanged(s: Sensor?, n: Int) {}
        override fun onSensorChanged(e: SensorEvent) { SensorManager.getRotationMatrixFromVector(m, e.values); heading = ahead(m); draw() }
    }

    fun show(root: LinearLayout) {
        if (sensor == null) { root.card { row("This phone can't do this", "It has no sensor that tells which way it turns.", icon = R.drawable.ic_m_info) }; return }
        val v = TurnView(a); view = v
        root.card { pad(); addView(v) }
        root.card { pad(); title = line("", 22f, bold = true, center = true); sub = line("", 14f, R.color.ink_soft, center = true) }
        root.card { buttons((if (running != null) "Stop" else if (found != null) "Turn again" else "Start") to { if (running != null) stop() else start(); a.redraw() }) }
        root.card { pad(); line("How it works", 15f, bold = true); line("Hold the phone in front of you and turn around once, slowly, on the spot. Your body blocks some of the signal, so it is strongest when you face the router. Walls and mirrors can fool it, so take it as a rough direction. If another access point has this phone, it finds that one.", 13.5f, R.color.ink_soft) }
        v.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(x: View) { sensors.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI) }
            // Drawn again: a moment later the new picture is there and listens itself.
            override fun onViewDetachedFromWindow(x: View) { a.window.decorView.post { if (view === x) { sensors.unregisterListener(listener); stop(); view = null } } }
        })
        if (v.isAttachedToWindow) { sensors.unregisterListener(listener); sensors.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI) }
        draw()
    }

    private fun stop() { running?.cancel(); running = null; if (found == null) turn = null; a.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }

    private fun start() {
        found = null; turn = null
        a.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        running = a.lifecycleScope.launch {
            val byRouter = withContext(Dispatchers.IO) { asRouter() } != null
            if (!byRouter && Walk.radio(a) == null) { running = null; a.toast("Connect this phone to your WiFi"); stop(); a.redraw(); return@launch }
            val t = Turn(if (byRouter) 2 else 3); turn = t
            var missed = 0
            while (isActive && t.found() == null) {
                val from = heading
                val dbm = if (byRouter) withContext(Dispatchers.IO) { asRouter() } else Walk.radio(a)?.signal
                val to = heading
                if (dbm == null) { if (++missed > 8) { a.toast("The router doesn't hear this phone any more"); break } }
                else if (from != null && to != null) { missed = 0; val by = Turn.between(from, to); if (abs(by) < 40) t.add(from + by / 2, dbm) }
                draw(); delay(if (byRouter) 150 else 1000)
            }
            found = t.found(); running = null; stop(); a.redraw()
        }
    }

    /** How the router hears this phone, in dBm; null when it doesn't. */
    private fun asRouter(): Int? = try {
        val w = at
        if (w == null) null else {
            val ip = w.optString("ip"); val u = URL("http://$ip:${w.optInt("port", 8099)}/cgi-bin/api?a=walk_look&code=${w.optString("code")}")
            (Lan.wifiFor(a, ip)?.openConnection(u) as? HttpURLConnection)?.run {
                connectTimeout = 3000; readTimeout = 4000
                try { JSONObject(inputStream.bufferedReader().use { it.readText() }).optJSONObject("heard")?.optInt("signal")?.takeIf { it < 0 } } finally { disconnect() }
            }
        }
    } catch (e: java.io.IOException) { null } catch (e: org.json.JSONException) { null }

    private fun draw() {
        val h = heading ?: 0.0; val f = found; val t = turn
        view?.set(t, f, h)
        val big: String; val small: String
        when {
            f != null && f.clear -> { big = Turn.words(Turn.between(h, f.deg)); small = "Strongest that way: ${f.best} dBm. On the other side: ${f.worst} dBm." }
            f != null -> { big = "No clear direction"; small = "Every side is about the same (${f.best} to ${f.worst} dBm). The router may be right here, above or below you. Try another spot." }
            running != null && t != null -> { big = "Turn slowly… ${(t.share * 100).toInt()}%"; small = "Green edge: this side is done. Go on until the circle is full." }
            running != null -> { big = "Getting ready…"; small = "Hold the phone in front of you." }
            else -> { big = "Where is the router?"; small = "Tap Start, then turn around once." }
        }
        if (title?.text != big) title?.text = big
        small.replace(" -", " −").let { if (sub?.text != it) sub?.text = it }
    }

    companion object {
        /** Where the phone points, in degrees, clockwise. Its top and its back together, so it works lying flat and held up. */
        fun ahead(m: FloatArray) = (Math.toDegrees(atan2((m[1] - m[2]).toDouble(), (m[4] - m[5]).toDouble())) + 360) % 360
    }
}
