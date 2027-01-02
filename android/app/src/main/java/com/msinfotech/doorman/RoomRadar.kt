package com.msinfotech.doorman

import android.content.Context
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.RectF
import android.text.InputType
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

// WiFi → Room radar: in which room is a phone, and who is that stranger on the
// WiFi? The comparing happens on the router (rooms.uc), only while a page here
// is open. A room, never a spot; for the owner only.

/** One device as the router places it now. */
class Here(o: JSONObject) {
    val mac: String = o.optString("mac"); private val name: String = o.optString("name")
    val signal = o.optInt("signal"); val band = Around.band(o.optString("band")); val idle = o.optInt("idle")
    val stranger = o.optBoolean("stranger"); val firstSeen = o.optLong("first_seen")
    val room = if (o.isNull("room")) null else o.optString("room"); val or = if (o.isNull("or")) null else o.optString("or")
    val outside = o.optBoolean("outside"); val likely = o.optBoolean("likely")
    val label get() = name.ifEmpty { if (stranger) "Unknown device" else mac }
    val where get() = when { outside -> "Outside or far away"; room != null -> room; else -> "Can't tell" }
    /** With the floor, in a home with more than one. */
    fun where(p: HousePlan) = if (!outside && room != null) p.full(room) else where
    val how get() = when { room == null && !outside -> ""; likely -> "likely"; or != null -> "maybe $or"; else -> "not sure" }
}

object Rooms {
    /** For the map: the walk test's rooms and the taught ones share it. */
    fun keep(prefs: Prefs, home: String, rooms: List<JSONObject>) = prefs.setTaught(home, JSONObject().apply {
        rooms.forEach { r -> put(r.optString("name"), if (r.isNull("signal")) r.optInt("level", -70) else r.optInt("signal")) }
    }.toString())

    /** When a device is usually here, from the minutes online in each hour of the last days. */
    fun usual(days: List<IntArray>): String {
        if (days.size < 2) return "Too new to say"
        val on = BooleanArray(24) { h -> days.sumOf { it[h] } >= 20 * days.size }
        if (on.all { it }) return "All day"
        var best = 0; var from = 0
        for (s in 0 until 24) { if (!on[s] || on[(s + 23) % 24]) continue; var n = 0; while (on[(s + n) % 24]) n++; if (n > best) { best = n; from = s } }
        return if (best == 0) "No regular time" else "%02d:00 to %02d:00".format(from, (from + best) % 24)
    }

    fun warmth(alike: Double) = when { alike >= 85 -> "Hot, it sounds right here"; alike >= 65 -> "Warm"; alike >= 40 -> "Lukewarm"; else -> "Cold" }

    /** This phone asks the router over the WiFi itself, so the router knows which one it is. Null without an answer. */
    fun look(c: Context, at: JSONObject, fresh: Boolean): JSONObject? = try {
        val ip = at.optString("ip")
        val u = URL("http://$ip:${at.optInt("port", 8099)}/cgi-bin/api?a=walk_look&keep=${if (fresh) "new" else "1"}&code=${at.optString("code")}")
        (Lan.wifiFor(c, ip)?.openConnection(u) as? HttpURLConnection)?.run {
            connectTimeout = 3000; readTimeout = 5000
            try { JSONObject(inputStream.bufferedReader().use { it.readText() }).optJSONObject("heard") } finally { disconnect() }
        }
    } catch (e: java.io.IOException) { null } catch (e: org.json.JSONException) { null }

    /** The rooms on the map: measured in the walk test, taught here, or both. */
    fun names(prefs: Prefs, home: String) = HousePlan.stored(prefs, home).rooms.map { it.name }
}

class RoomRadarPage(a: MainActivity) : SubPage(a) {
    override val title = "Room radar"
    private val prefs = Prefs(a)
    private val home get() = prefs.current?.id ?: ""
    private var old = false
    private var rooms: List<JSONObject>? = null
    private var here: List<Here> = emptyList()
    private var map: RoomsView? = null
    private var more = false
    private var plan: HousePlan? = null; private var floor = -1
    private var shown = ""; private var skip = false

    override suspend fun load() {
        look()
        // For the kind of each device. Without it, all of them are shown.
        try { a.devicesPage?.load() } catch (e: Exception) { }
    }

    private suspend fun look() {
        val d = a.api.get("rooms")
        old = d.optString("error") == "unknown action"
        if (old) return
        if (d.has("error")) throw IllegalStateException(d.optString("error"))
        rooms = d.optJSONArray("rooms")?.objects().orEmpty().also { Rooms.keep(prefs, home, it) }
        here = d.optJSONArray("devices")?.objects().orEmpty().map { Here(it) }
    }

    override suspend fun tick(): Boolean {
        skip = !skip                                  // every 6 seconds is enough
        if (skip || old || rooms == null) return false
        try { look() } catch (e: Exception) { return false }
        map?.set(onMap())
        return mark() != shown
    }

    private fun mark() = rooms.orEmpty().size.toString() + here.sortedBy { it.mac }.joinToString { it.mac + it.where + it.how + it.stranger + Level.of(it.signal) }

    /** Things that are carried around; a lamp stays where it is. */
    private fun moves(h: Here): Boolean {
        val d = a.devicesPage?.find(h.mac) ?: return true
        return DeviceTypes.of(a, d).kind in listOf(DeviceTypes.Kind.PHONE, DeviceTypes.Kind.TABLET, DeviceTypes.Kind.LAPTOP, DeviceTypes.Kind.WATCH, DeviceTypes.Kind.OTHER)
    }
    private fun onMap() = here.filter { it.stranger || moves(it) }

    override fun render(root: LinearLayout) {
        errorCard(root); map = null
        if (old) { root.card { row("Update the router for this", NEEDS_4110) }; return }
        val taught = rooms ?: run { if (error == null) root.card { row("Listening…") }; return }
        shown = mark()
        val p = HousePlan.stored(prefs, home).also { plan = it }
        if (floor !in p.floors.indices) floor = p.routerFloor
        if (taught.size < 2) root.card(a.color(R.color.waiting_bg)) {
            row(if (taught.isEmpty()) "Teach the rooms first" else "Teach one more room", "Walk around in each room once with this phone. After that the router can tell which room a phone is in.", icon = R.drawable.ic_m_info)
            buttons("Teach the rooms" to { a.openSub(TeachPage(a)) })
        }
        else floorChips(root, p.floors, floor, { f -> onMap().count { h -> !h.outside && p.on(f).any { it.name == h.room } }.let { if (it > 0) " · $it" else "" } }) { floor = it; a.redraw() }
        if (taught.size >= 2) root.card {
            setPadding(a.dp(10), a.dp(10), a.dp(10), a.dp(10))
            addView(RoomsView(a, p, floor) { open(it) }.also { map = it; it.set(onMap()) }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        }
        val strangers = here.filter { it.stranger }
        if (strangers.isNotEmpty()) root.card(a.color(R.color.blocked_bg)) {
            row(if (strangers.size == 1) "1 device you don't know" else "${strangers.size} devices you don't know",
                "No name, and new or hiding who it is. Often it is something of your own.", icon = R.drawable.ic_m_info)
            strangers.forEach { h -> row(h.label, "${h.where(p)} · ${Level.of(h.signal).word}, ${h.signal} dBm".replace(" -", " −"), "Who is it?", icon = R.drawable.ic_dev_other) { a.openSub(StrangerPage(a, h.mac)) } }
        }
        val known = here.filter { !it.stranger }; val moving = known.filter { moves(it) }; val still = known - moving.toSet()
        if (moving.isNotEmpty()) root.card { moving.forEach { device(it) } }
        if (still.isNotEmpty()) root.card {
            row(if (still.size == 1) "1 device that stays in place" else "${still.size} devices that stay in place", "TVs, cameras, smart home", if (more) "Hide" else "Show", icon = R.drawable.ic_dev_chip) { more = !more; a.redraw() }
            if (more) still.forEach { device(it) }
        }
        if (here.isEmpty()) root.note("No device is on this router's WiFi now.")
        if (taught.size >= 2) root.card { buttons("Teach the rooms" to { a.openSub(TeachPage(a)) }, "Move rooms" to { a.openSub(HouseMapPage(a)) }, outlined = true) }
        root.note("Rooms, not exact spots, and it can be the wrong one: rooms next to each other, or one above the other, can sound alike, and a phone in a pocket sounds further away. Where a dot is inside a room means nothing. Devices on another access point are not here.")
        root.note("Only you as the owner see this. The router compares only while this page is open, and doesn't keep where anyone was. Tell the people at home that you use it.")
    }

    private fun LinearLayout.device(h: Here) = signalRow(h.label, h.signal, h.how) { open(h) }.also {
        ((getChildAt(childCount - 1) as? LinearLayout)?.getChildAt(1) as? LinearLayout)?.let { t -> (t.getChildAt(1) as? TextView)?.text = "${plan?.let { p -> h.where(p) } ?: h.where} · ${h.signal} dBm".replace(" -", " −") }
    }

    private fun open(h: Here) { if (h.stranger) a.openSub(StrangerPage(a, h.mac)) else a.openDevice(h.mac) }
}

/** What there is to know about a device nobody named. */
class StrangerPage(a: MainActivity, private val mac: String) : SubPage(a) {
    override val title = "Who is it?"
    private var here: Here? = null; private var device: Device? = null
    private var loaded = false; private var taught = false
    private var today: Long? = null; private var days: List<IntArray> = emptyList()

    override suspend fun load() {
        val r = a.api.get("rooms")
        if (r.has("error")) throw IllegalStateException(r.optString("error"))
        here = r.optJSONArray("devices")?.objects().orEmpty().map { Here(it) }.firstOrNull { it.mac == mac }
        taught = (r.optJSONArray("rooms")?.length() ?: 0) >= 2
        a.devicesPage?.load(); device = a.devicesPage?.find(mac)
        today = try { a.api.get("history", "mac=$mac&days=1").optJSONArray("days")?.objects()?.lastOrNull()?.let { it.optLong("down") + it.optLong("up") } } catch (e: Exception) { null }
        days = try { a.api.get("online", "mac=$mac").optJSONArray("days")?.objects().orEmpty().mapNotNull { d -> d.optJSONArray("hours")?.takeIf { it.length() == 24 }?.let { h -> IntArray(24) { h.optInt(it) } } } } catch (e: Exception) { emptyList() }
        // Days before it came say nothing about when it is usually here.
        days = days.dropWhile { d -> d.all { it == 0 } }
        loaded = true
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        if (!loaded) { if (error == null) root.card { row("Looking…") }; return }
        val h = here; val d = device
        val guess = d?.let { DeviceTypes.of(a, it) }?.takeIf { it.kind != DeviceTypes.Kind.OTHER }
        root.card { row(d?.label ?: h?.label ?: mac, guess?.let { "Looks like: ${it.text}" } ?: "It doesn't tell what it is", icon = guess?.kind?.icon ?: R.drawable.ic_dev_other) }
        root.card {
            fact("Where", if (h == null) "Not on this router's WiFi now" else if (!taught) "Teach your rooms to see this" else h.where(HousePlan.stored(Prefs(a), Prefs(a).current?.id ?: "")) + if (h.how.isEmpty()) "" else ", ${h.how}")
            if (h != null) fact("Signal", "${Level.of(h.signal).word}, ${h.signal} dBm, ${h.band}".replace(" -", " −"))
            (d?.firstSeen ?: h?.firstSeen)?.takeIf { it > 0 }?.let { fact("First seen", OutagesPage.time(it)) }
            fact("Usually here", Rooms.usual(days))
            today?.let { fact("Used today", formatBytes(it)) }
            fact("Maker", if (MacFilter.isRandom(mac)) "Hidden: it uses a private address, like most phones" else Vendors.of(a, mac) ?: "Unknown")
            fact("MAC address", mac)
        }
        if (h?.outside == true) root.card(a.color(R.color.waiting_bg)) {
            row("Maybe not in your home", "Weaker than in every room you taught. A phone in a far corner or in a pocket can look the same. If it is nobody's of yours, someone nearby may know your WiFi password.", icon = R.drawable.ic_m_info)
        }
        root.card {
            if (h != null) buttons("Find it with my phone" to { a.openSub(FindPage(a, mac, d?.label ?: h.label)) })
            buttons("I know it: give it a name" to { name(d) }, outlined = true)
            if (d?.state != "blocked") buttons("Block it" to { block() }, outlined = true)
        }
        root.note("Nobody can see a person's name from WiFi. The hours, the signal and walking after it help to work out whose it is. Ask at home before you block: a new phone, a guest or a smart plug looks just like this.")
    }

    private fun LinearLayout.fact(what: String, value: String) = addView(LinearLayout(context).apply {
        setPadding(context.dp(16), context.dp(9), context.dp(16), context.dp(9))
        fun text(t: String, color: Int, weight: Float, right: Boolean) = addView(TextView(context).apply {
            text = t; textSize = 14f; setTextColor(context.color(color)); if (right) { gravity = android.view.Gravity.END; typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL) }
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, weight))
        text(what, R.color.ink_soft, 2f, false); text(value, R.color.ink, 3f, true)
    })

    private fun name(d: Device?) = a.formDialog("Whose is it?", listOf(Triple("Name, like Sara's phone", d?.hostname.orEmpty(), InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES))) { (n) ->
        if (n.isNotBlank()) { a.closeSub(); a.act("Saved") { a.api.rename(mac, n.trim()) } }
    }

    private fun block() = a.confirm("Block this device?", "It loses the internet at once. Whoever uses it still knows your WiFi password, and a phone can come back with a new address. So change the WiFi password too: your own devices then need the new one.", "Block") {
        a.act("Blocked") { a.api.block(mac) }
    }
}

/** Warmer, colder: how alike the router hears this phone and the one that is searched. */
class FindPage(a: MainActivity, private val mac: String, private val label: String) : SubPage(a) {
    override val title = "Find it"
    private var at: JSONObject? = null
    private var running: Job? = null
    private var shown: View? = null
    private var value: Double? = null; private val past = mutableListOf<Double>()

    override suspend fun load() { if (at == null) at = a.api.get("walk").also { if (it.has("error")) throw IllegalStateException(NEEDS_4110) } }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val ring = HeatRing(a); val trace = Trace(a, "1 min ago", "now", 0.0 to 100.0)
        lateinit var word: TextView; lateinit var sub: TextView; lateinit var them: TextView; lateinit var me: TextView
        root.card { pad(); high(ring, 230); word = line("Getting ready…", 21f, bold = true, center = true).apply { setPadding(0, a.dp(8), 0, 0) }; sub = line("Walk slowly through your home.", 14f, R.color.ink_soft, center = true) }
        root.card { pad(); line("How the router hears both", 15f, bold = true); them = line("$label: …", 14f); me = line("This phone: …", 14f) }
        root.card { pad(); line("Last minute", 14.5f, bold = true); high(trace, 120, 4) }
        root.note("At 100% the router hears both phones the same, as if they were side by side. A spot on the other side of the router can sound the same too, and other phones send louder or quieter than yours. So it narrows the place down; it doesn't point at a door. Don't follow anyone, and stay on your own ground: blocking the device and changing the WiFi password solves it too.")

        fun draw(r: JSONObject) {
            val x = r.optJSONObject("them"); val y = r.optJSONObject("me")
            if (!r.isNull("alike") && r.has("alike")) {
                val v = r.optDouble("alike"); value = value?.let { it * 0.65 + v * 0.35 } ?: v
                past += value!!; while (past.size > 45) past.removeAt(0)
            }
            fun tell(o: JSONObject?) = o?.let { "${it.optInt("signal")} dBm, ${Around.band(it.optString("band"))}".replace("-", "−") } ?: "not heard"
            them.text = "$label: ${tell(x)}"; me.text = "This phone: ${tell(y)}"
            val v = value
            val by = if (past.size < 6) 0.0 else past.takeLast(3).average() - past.takeLast(6).take(3).average()
            when {
                r.optBoolean("self") -> { ring.set(null); word.text = "That is this phone"; sub.text = "Give it a name, then it isn't a stranger any more." }
                y == null -> { ring.set(null); word.text = "Connect this phone to your WiFi"; sub.text = "It has to be on this router, not on another access point." }
                x == null -> { ring.set(null); word.text = "Not heard now"; sub.text = "It left, or it is on another access point. This page keeps listening." }
                v != null -> {
                    ring.set(v); trace.set(past)
                    word.text = Rooms.warmth(v) + if (by > 4) ", getting closer" else if (by < -4) ", getting further away" else ""
                    sub.text = when { x.optInt("idle") > 20 -> "It sleeps: the last sign is ${x.optInt("idle")} seconds old. Wait here a moment."
                        r.optBoolean("rough") -> "One is on 2.4 GHz and one on 5 GHz, so this is only a rough guide."; else -> "Walk on slowly. Turn back when it drops." }
                }
            }
        }
        val beat = {
            stop(); a.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            running = a.lifecycleScope.launch {
                var first = true; var missed = 0
                while (isActive) {
                    val w = at
                    if (w == null) { delay(500); continue }
                    try {
                        withContext(Dispatchers.IO) { Rooms.look(a, w, first) }; first = false
                        draw(a.api.get("room_find", "mac=$mac").also { if (it.has("error")) throw IllegalStateException(it.optString("error")) }); missed = 0
                    } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                        if (++missed == 3) { word.text = "No answer from the router"; sub.text = e.message?.take(160) }
                    }
                    delay(900)
                }
            }
        }
        shown = ring
        ring.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) = beat()
            // Drawn again: the new picture listens itself.
            override fun onViewDetachedFromWindow(v: View) { if (shown === ring) stop() }
        })
        if (ring.isAttachedToWindow) beat()
    }

    private fun stop() { running?.cancel(); running = null; a.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
}

/** Walk around in every room once, so the router learns how it sounds. */
class TeachPage(a: MainActivity) : SubPage(a) {
    override val title = "Teach the rooms"
    private val prefs = Prefs(a)
    private val home get() = prefs.current?.id ?: ""
    private var taught: List<JSONObject>? = null; private var at: JSONObject? = null; private var old = false
    private var busy: String? = null; private var job: Job? = null
    private var ring: HeatRing? = null; private var info: TextView? = null

    override suspend fun load() {
        val d = a.api.get("rooms")
        old = d.optString("error") == "unknown action"; if (old) return
        if (d.has("error")) throw IllegalStateException(d.optString("error"))
        taught = d.optJSONArray("rooms")?.objects().orEmpty().also { Rooms.keep(prefs, home, it) }
        at = a.api.get("walk").takeIf { !it.has("error") }
    }

    override fun render(root: LinearLayout) {
        errorCard(root); ring = null
        if (old) { root.card { row("Update the router for this", NEEDS_4110) }; return }
        val done = taught ?: run { if (error == null) root.card { row("Loading…") }; return }
        busy?.let { room -> teaching(root, room); return }
        val names = done.map { it.optString("name") }; val left = Rooms.names(prefs, home).filter { it !in names }
        root.card {
            pad(); line("${done.size} of ${done.size + left.size} rooms", 19f, bold = true)
            line("Go to a room, tap it, and walk around in it for $SECONDS seconds. Hold the phone like you always do. The router learns how it hears you there.", 13.5f, R.color.ink_soft).setPadding(0, a.dp(4), 0, 0)
        }
        root.card {
            done.forEach { r ->
                val mixed = r.optJSONArray("mixed")?.strings().orEmpty()
                val bands = r.optJSONArray("bands")?.strings().orEmpty().joinToString(" and ") { Around.band(it) }
                row(r.optString("name"), (if (mixed.isEmpty()) "Easy to tell apart" else "Can be mixed up with ${mixed.joinToString()}") + "\nTaught on $bands, ${OutagesPage.time(r.optLong("time"))}", icon = R.drawable.ic_m_check_circle) { pick(r.optString("name")) }
            }
            left.forEach { n -> row(n, "Not taught yet", "Teach", icon = R.drawable.ic_m_route) { teach(n) } }
            buttons("Add a room" to { add(names + left) }, outlined = true)
        }
        root.note("Two rooms are the least; all of them work best, also the hall and the garden. Teach again after you move the router or big furniture. If your phones use 2.4 and 5 GHz, teach a room on both when you can.")
    }

    private fun pick(name: String) = MaterialAlertDialogBuilder(a).setTitle(name).setTiles(arrayOf("Teach again", "Remove")) { _, i ->
        if (i == 0) teach(name) else a.act("Removed") { a.api.post("room_forget", JSONObject().put("name", name)) }
    }.setNegativeButton("Close", null).show()

    private fun add(have: List<String>) {
        val list = WalkPage.ROOMS.filter { it !in have }
        MaterialAlertDialogBuilder(a).setTitle("Which room is this?").setItems((list + "Another name…").toTypedArray()) { _, i ->
            if (i < list.size) teach(list[i])
            else a.formDialog("Name of the room", listOf(Triple("Name", "", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES)), ok = "Teach") { (n) -> if (n.isNotBlank()) teach(n.trim().take(30)) }
        }.setNegativeButton("Cancel", null).show()
    }

    private fun teaching(root: LinearLayout, room: String) {
        root.card { pad(); line(room, 19f, bold = true, center = true); high(HeatRing(a, true).also { r -> ring = r; r.set(0.0); r.addOnAttachStateChangeListener(gone) }, 230, 10); line("Walk around in this room", 17f, bold = true, center = true).setPadding(0, a.dp(10), 0, 0); info = line("Getting ready…", 13.5f, R.color.ink_soft, center = true) }
        root.card { buttons("Cancel" to { job?.cancel() }, outlined = true) }
        root.note("Go to the corners and the middle, and stay in this room until the circle is full.")
    }

    /** Whoever leaves the page has stopped walking. */
    private val gone = object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(v: View) {}
        override fun onViewDetachedFromWindow(v: View) { a.window.decorView.post { if (ring?.isAttachedToWindow != true) job?.cancel() } }
    }

    private fun teach(room: String) {
        if (busy != null) return
        val w = at ?: run { a.toast("No answer from the router yet"); return }
        busy = room; a.redraw(); a.toTop(); a.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        job = a.lifecycleScope.launch {
            var why: String? = null
            try {
                val mine = mutableListOf<Int>(); var heard = 0; var missed = 0
                val from = android.os.SystemClock.elapsedRealtime()
                while (true) {
                    val t = android.os.SystemClock.elapsedRealtime() - from
                    if (t >= SECONDS * 1000L) break
                    val r = withContext(Dispatchers.IO) { Rooms.look(a, w, heard == 0 && missed == 0) }
                    if (r != null) { heard++; missed = 0; Walk.radio(a)?.let { mine += it.signal } }
                    else if (++missed >= 5) throw IllegalStateException("the router doesn't hear this phone. Connect it to this router's WiFi, not another access point")
                    ring?.set(100.0 * (android.os.SystemClock.elapsedRealtime() - from) / (SECONDS * 1000))
                    info?.text = if (r == null) "Not heard, trying again…" else "Heard $heard times, ${r.optInt("signal")} dBm".replace("-", "−")
                    delay(700)
                }
                ring?.set(100.0); info?.text = "Saving…"
                a.api.post("room_teach", JSONObject().put("name", room).apply { if (mine.isNotEmpty()) put("signal", mine.sorted()[mine.size / 2]) })
                a.toast("$room: done")
            } catch (e: kotlinx.coroutines.CancellationException) { } catch (e: Exception) { why = e.message }
            finally { busy = null; job = null; a.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); a.redraw(); a.refresh() }
            why?.let { a.info("Not taught", it.replaceFirstChar { c -> c.uppercase() } + ".") }
        }
    }

    companion object { const val SECONDS = 20 }
}

/** A ring from 0 to 100. [plain]: one colour, for how far something is. */
internal class HeatRing(c: Context, private val plain: Boolean = false) : Drawn(c) {
    private var v: Double? = null
    private val back = pen(R.color.soft, 16f); private val front = pen(R.color.brand, 16f)
    private val big = type(R.color.ink, 48f, true); private val small = type(R.color.ink_soft, 14f)

    fun set(x: Double?) { v = x; contentDescription = x?.let { "${it.toInt()} percent" } ?: "Nothing yet"; invalidate() }

    override fun onDraw(canvas: Canvas) {
        val r = min(width, height) / 2f - 11 * dp; val cx = width / 2f; val cy = height / 2f; val x = v
        canvas.drawCircle(cx, cy, r, back)
        if (x != null) {
            front.color = context.color(when { plain || x < 40 -> R.color.brand; x < 65 -> R.color.i_orange; x < 85 -> R.color.waiting; else -> R.color.blocked })
            canvas.drawArc(cx - r, cy - r, cx + r, cy + r, -90f, (3.6 * x.coerceIn(0.0, 100.0)).toFloat(), false, front)
        }
        canvas.drawText(x?.let { "%.0f%%".format(it) } ?: "…", cx, cy + (if (plain) 16 else 10) * dp, big)
        if (!plain) canvas.drawText("alike", cx, cy + 36 * dp, small)
    }
}

/** The house map with the devices in their rooms, and a strip for the ones outside. */
class RoomsView(c: Context, private val plan: HousePlan, private val floor: Int, private val tapped: (Here) -> Unit) : Drawn(c) {
    private class Dot(val h: Here?, val x: Float, val y: Float, val more: Int)
    private var list: List<Here> = emptyList(); private var dots: List<Dot> = emptyList()
    private val back = fill(R.color.soft); private val name = type(R.color.ink, 14f, true); private val soft = type(R.color.ink_soft, 14f, true)
    private val label = type(R.color.ink, 11f); private val letter = type(R.color.on_brand, 13f, true)
    private val dot = fill(R.color.brand); private val rim = fill(R.color.tile)
    private val dash = pen(R.color.ink_soft, 1.2f).apply { pathEffect = DashPathEffect(floatArrayOf(6 * dp, 4 * dp), 0f) }
    private val alarm = pen(R.color.blocked, 2f)
    private val icon = androidx.appcompat.content.res.AppCompatResources.getDrawable(c, R.drawable.ic_router)?.mutate()
    private val cell get() = width / HousePlan.COLS.toFloat()
    private val mapHeight get() = cell * plan.bottom(floor)
    private val strip = 86 * dp

    fun set(l: List<Here>) { if (l !== list) { list = l; dots = emptyList(); describe(); invalidate() } }
    private fun describe() { contentDescription = "Room radar. " + list.joinToString(". ") { "${it.label}: ${it.where}${if (it.how.isEmpty()) "" else ", ${it.how}"}" } }

    override fun onMeasure(w: Int, h: Int) { val width = MeasureSpec.getSize(w); setMeasuredDimension(width, (width / HousePlan.COLS.toFloat() * plan.bottom(floor) + strip + 4 * dp).toInt()) }
    override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) { dots = emptyList() }

    private fun box(r: MapRoom) = RectF(r.x * cell + 1.5f * dp, r.y * cell + 1.5f * dp, (r.x + r.w) * cell - 1.5f * dp, (r.y + r.h) * cell - 1.5f * dp)
    private fun router() = plan.router?.takeIf { plan.routerFloor == floor }?.let { it.first * cell to it.second * cell }

    /** Places in a box, row by row, not on the router; the last one says how many more there are. */
    private fun fill(b: RectF, who: List<Here>, out: MutableList<Dot>) {
        if (who.isEmpty()) return
        val top = b.top + 28 * dp; val cols = max(1, ((b.width() - 6 * dp) / (62 * dp)).toInt()); val rows = max(1, ((b.bottom - top) / (50 * dp)).toInt())
        val w = b.width() / cols; val r = router()
        val spots = (0 until rows).flatMap { y -> (0 until cols).map { x -> b.left + w * (x + 0.5f) to top + 16 * dp + y * 50 * dp } }
        val free = spots.filter { s -> r == null || kotlin.math.abs(r.first - s.first) > 46 * dp || r.second - s.second !in -32 * dp..46 * dp }.ifEmpty { spots }
        val fits = if (who.size <= free.size) who.size else free.size - 1
        for (i in 0 until fits) out += Dot(who[i], free[i].first, free[i].second, 0)
        if (fits < who.size) out += Dot(null, free[fits].first, free[fits].second, who.size - fits)
    }

    private fun outsideBox() = RectF(1.5f * dp, mapHeight + 5 * dp, width - 1.5f * dp, mapHeight + strip)

    private fun lay(): List<Dot> {
        if (dots.isEmpty() && width > 0) {
            val order = list.sortedWith(compareByDescending<Here> { it.stranger }.thenBy { it.mac })
            dots = mutableListOf<Dot>().also { d -> plan.on(floor).forEach { r -> fill(box(r), order.filter { it.room == r.name }, d) }; fill(outsideBox(), order.filter { it.outside }, d) }
        }
        return dots
    }

    override fun onDraw(canvas: Canvas) {
        val round = 10 * dp
        for (r in plan.on(floor)) {
            val b = box(r); back.color = context.color(Level.of(r.dbm).fill); canvas.drawRoundRect(b, round, round, back)
            left(canvas, r.name, name, b.left + 9 * dp, b.top + 20 * dp, b.width() - 16 * dp)
        }
        val o = outsideBox(); canvas.drawRoundRect(o, round, round, dash); left(canvas, "Outside or far away", soft, o.left + 9 * dp, o.top + 20 * dp, o.width())
        router()?.let { (x, y) ->
            dot.color = context.color(R.color.brand); canvas.drawCircle(x, y, 15 * dp, dot); val i = (9 * dp).toInt()
            icon?.setTint(context.color(R.color.on_brand)); icon?.setBounds(x.toInt() - i, y.toInt() - i, x.toInt() + i, y.toInt() + i); icon?.draw(canvas)
        }
        for (d in lay()) {
            val h = d.h
            if (h?.stranger == true) canvas.drawCircle(d.x, d.y, 17 * dp, alarm)
            canvas.drawCircle(d.x, d.y, 14.5f * dp, rim)
            dot.color = context.color(if (h == null) R.color.ink_soft else if (h.stranger) R.color.blocked else COLORS[(h.mac.hashCode() and 0x7fffffff) % COLORS.size])
            canvas.drawCircle(d.x, d.y, 13 * dp, dot)
            canvas.drawText(if (h == null) "+${d.more}" else if (h.stranger) "?" else h.label.firstOrNull { it.isLetterOrDigit() }?.uppercase() ?: "•", d.x, d.y + letter.textSize * 0.36f, letter)
            val text = if (h == null) "more" else if (h.stranger) "" else h.label + if (h.likely) "" else " ?"
            if (text.isNotEmpty()) canvas.drawText(TextUtils.ellipsize(text, android.text.TextPaint(label), 60 * dp, TextUtils.TruncateAt.END).toString(), d.x, d.y + 27 * dp, label)
        }
    }

    private fun left(canvas: Canvas, t: String, p: android.graphics.Paint, x: Float, y: Float, wide: Float) {
        p.textAlign = android.graphics.Paint.Align.LEFT; canvas.drawText(TextUtils.ellipsize(t, android.text.TextPaint(p), wide, TextUtils.TruncateAt.END).toString(), x, y, p)
    }

    @android.annotation.SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val hit = lay().filter { it.h != null }.minByOrNull { hypot(it.x - e.x, it.y - e.y) }?.takeIf { hypot(it.x - e.x, it.y - e.y) < 30 * dp } ?: return false
        if (e.actionMasked == MotionEvent.ACTION_UP) { playSoundEffect(android.view.SoundEffectConstants.CLICK); tapped(hit.h!!) }
        return true
    }

    private companion object { val COLORS = listOf(R.color.i_violet, R.color.i_teal, R.color.i_orange, R.color.i_blue, R.color.i_green) }
}
