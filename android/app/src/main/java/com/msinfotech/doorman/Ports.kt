package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject

/** One socket of the router or switch, from its "jacks". */
class Jack(val o: JSONObject) {
    val id: String = o.optString("id")
    val title: String = o.optString("title")
    val name: String = o.optString("name")
    val on = o.optBoolean("on"); val up = o.optBoolean("up")
    val wan = o.optBoolean("wan"); val uplink = o.optBoolean("uplink")
    val speed: Int? = if (o.isNull("speed")) null else o.optInt("speed")
    val job: String? = if (o.isNull("job")) null else o.optString("job")
    val vlan: Int? = if (o.isNull("vlan")) null else o.optInt("vlan")
    val limitDown = o.optJSONObject("limit")?.optInt("down") ?: 0
    val limitUp = o.optJSONObject("limit")?.optInt("up") ?: 0
    val trouble: JSONObject? = o.optJSONObject("trouble")
    val warns get() = trouble != null && trouble.optString("level") != "info"
    /** Null when this switch can't tell. */
    val devices: List<String>? = if (o.isNull("devices")) null else o.optJSONArray("devices")?.strings().orEmpty().map { it.lowercase() }
    // Seen from the router: what it receives is the device's upload.
    val bytesDown = o.optLong("tx"); val bytesUp = o.optLong("rx")
}

/**
 * Router → Ports and cables: every socket on the back, what is in it and how
 * well it is linked, with settings per port. On a switch, also the switch's
 * own settings.
 */
class PortsPage(a: MainActivity) : SubPage(a) {
    override val title = "Ports and cables"
    private var data: JSONObject? = null
    private var names: Map<String, String> = emptyMap()
    private var rates: Map<String, Rate> = emptyMap()
    private var ticks = 0

    private val jacks get() = data?.optJSONArray("ports")?.objects().orEmpty().map { Jack(it) }

    override suspend fun load() {
        take(a.api.get("jacks"))
        // A switch doesn't know its devices' names; the router does.
        names = try { a.api.list().devices.associate { it.mac.lowercase() to DeviceTypes.label(a, it) } } catch (e: Exception) { emptyMap() }
    }

    private fun take(now: JSONObject) {
        val old = data
        data = now
        if (old == null) return
        val secs = now.optDouble("time") - old.optDouble("time")
        if (secs < 0.5) return
        val before = old.optJSONArray("ports")?.objects().orEmpty().map { Jack(it) }.associateBy { it.id }
        rates = jacks.mapNotNull { j ->
            val b = before[j.id] ?: return@mapNotNull null
            if (j.bytesDown < b.bytesDown || j.bytesUp < b.bytesUp) null
            else j.id to Rate(((j.bytesDown - b.bytesDown) * 8 / secs).toLong(), ((j.bytesUp - b.bytesUp) * 8 / secs).toLong())
        }.toMap()
    }

    override suspend fun tick(): Boolean {
        if (data?.has("ports") != true) return false
        // A switch's small processor needs a second for this.
        if (data?.optString("kind") == "swconfig" && ticks++ % 2 == 1) return false
        try { take(a.api.get("jacks", "fast=1")) } catch (e: Exception) { return false }
        return true
    }

    private fun set(j: Jack, done: String, vararg v: Pair<String, Any>) = a.act(done) {
        a.api.change("jack_set", JSONObject().put("id", j.id).put("set", JSONObject().apply { v.forEach { (k, x) -> put(k, x) } }))
    }

    private fun switchSet(done: String, key: String, v: Any) = a.act(done) {
        a.api.change("switch_set", JSONObject().put("set", JSONObject().put(key, v)))
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("ports")) { root.card { row("Update the router for this", NEEDS_470) }; return }
        val list = jacks
        if (list.isEmpty()) { root.card { row("No ports found", "Doorman doesn't know this router's ports. Diagnostics from Router → Diagnostics help to add it.") }; return }
        val change = a.can("internet"); val isSwitch = d.optString("mode") == "switch"

        root.card {
            addView(JacksView(context, list) { open(it) }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
                .apply { setMargins(a.dp(10), a.dp(10), a.dp(10), 0) })
            note("${list.count { it.up }} of ${list.size} in use. Green: 1 Gbps or more. Orange: slower. Red mark: needs a look. Tap a port for its settings.")
        }

        val bad = list.filter { it.warns }
        if (bad.isNotEmpty()) root.card(a.color(R.color.waiting_bg)) {
            bad.forEach { j -> row("${j.title}: ${j.trouble!!.optString("title")}", j.trouble.optString("text"), icon = R.drawable.ic_m_info) }
        }

        if (isSwitch && d.isNull("uplink")) root.card {
            row("Which port leads to the main router?", "Doorman couldn't find out. Pick it, so it can't be turned off by mistake.", onClick = a.may("internet") { pickUplink(list) })
        }

        root.sectionTitle("Ports")
        root.card { list.forEach { j -> row(j.title, line(j, d), icon = R.drawable.ic_m_settings_ethernet) { open(j) } } }

        val s = d.optJSONObject("switch"); val can = d.optJSONObject("can") ?: JSONObject()
        if (s != null && isSwitch) wholeSwitch(root, s, can, list, change)
        root.note(if (isSwitch) "Changes undo themselves after 90 seconds if the switch can't be reached any more."
            else "Changes undo themselves after 90 seconds if the router can't be reached any more. The internet port can't be turned off here.")
    }

    private fun who(j: Jack): String? = j.devices?.let { l ->
        when { l.isEmpty() -> null; l.size == 1 -> names[l[0]] ?: l[0]; else -> "${l.size} devices" }
    }

    private fun jobTitle(d: JSONObject, id: String?) = d.optJSONArray("jobs")?.objects().orEmpty().firstOrNull { it.optString("id") == id }?.optString("title")

    private fun line(j: Jack, d: JSONObject): String {
        if (!j.on) return "Turned off"
        val first = if (!j.up) "Nothing plugged in" else listOfNotNull(j.speed?.let { NetMap.speedName(it) } ?: "Linked",
            if (j.uplink) (if (j.wan) "internet" else "to the main router") else who(j)).joinToString(" · ")
        val r = rates[j.id]
        val more = listOfNotNull(
            if (j.up && r != null && (r.down > 1000 || r.up > 1000)) "↓ ${formatBits(r.down)}  ↑ ${formatBits(r.up)}" else null,
            j.job?.takeIf { it != "lan" && it.isNotEmpty() }?.let { jobTitle(d, it) ?: it }, if (j.job == "") "Several VLANs" else null,
            j.vlan?.takeIf { it > 1 }?.let { "VLAN $it" }, limit(j)?.let { "max $it" },
        )
        return (listOf(first) + more.joinToString(" · ").ifEmpty { null }.let { listOfNotNull(it) }).joinToString("\n")
    }

    private fun kbit(k: Int) = if (k <= 0) "no limit" else formatBits(k * 1000L)
    private fun limit(j: Jack) = if (j.limitDown + j.limitUp == 0) null else "↓ ${kbit(j.limitDown)}  ↑ ${kbit(j.limitUp)}"

    private var dialog: AlertDialog? = null

    /** One port: what is known about it, and what can be done with it. */
    private fun open(j: Jack) {
        val d = data ?: return; val can = d.optJSONObject("can") ?: JSONObject()
        val change = a.can("internet")
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        fun does(title: String, sub: String?, icon: Int, run: () -> Unit) = box.row(title, sub, icon = icon) { dialog?.dismiss(); run() }

        box.row(if (!j.on) "Turned off" else if (!j.up) "Nothing plugged in" else "Linked at ${j.speed?.let { NetMap.speedName(it) } ?: "an unknown speed"}",
            listOfNotNull(j.trouble?.optString("text"),
                if (j.up) "Since the start: ↓ ${formatBytes(j.bytesDown)}, ↑ ${formatBytes(j.bytesUp)}" + (j.o.optInt("errors").let { if (it > 0) ", $it damaged packets" else ", no cable errors" }) else null,
                j.o.optInt("drops").takeIf { it > 0 }?.let { "Link lost $it time${if (it == 1) "" else "s"} in the last hour" }).joinToString("\n").ifEmpty { null })
        j.devices?.takeIf { it.isNotEmpty() && !j.uplink }?.let { l ->
            box.row(if (l.size == 1) "Device" else "${l.size} devices", l.take(12).joinToString("\n") { names[it] ?: it } + if (l.size > 12) "\n…" else "")
        }
        if (change) {
            does("Rename", "For example \"TV\" or \"Office\"", R.drawable.ic_m_edit) {
                a.formDialog("Name of ${j.title}", listOf(Triple("Name (empty = none)", j.name, TEXT))) { (n) -> set(j, "Saved", "name" to n) }
            }
            if (can.optBoolean("jobs") && !j.wan && !j.uplink) does("Used for: " + (if (j.job == "") "several VLANs" else jobTitle(d, j.job) ?: j.job ?: "nothing"),
                "The home network, guests, or cameras without internet", R.drawable.ic_m_lan) { jobs(j, d) }
            if (can.optBoolean("vlan") && !j.uplink) does("VLAN ${j.vlan ?: "?"}", "Only when your main router sends this VLAN to the switch", R.drawable.ic_m_lan) { vlan(j) }
            if (can.optBoolean("limits")) does("Speed limit", limit(j) ?: "None", R.drawable.ic_m_speed) { limits(j) }
            if (can.optBoolean("restart") && j.on) does("Restart the link", "Like unplugging the cable for 3 seconds", R.drawable.ic_refresh) {
                a.confirm("Restart ${j.title}?", if (j.uplink) "This port leads to the ${if (j.wan) "internet" else "main router"}: the connection is gone for up to a minute." else "What is plugged in loses its connection for a few seconds.", "Restart") {
                    a.act("Restarting the link") { a.api.post("jack_restart", JSONObject().put("id", j.id)) }
                }
            }
            if (j.o.optBoolean("can_blink")) does("Blink its light", "For 30 seconds, to find this port", R.drawable.ic_m_lightbulb) {
                a.act("${j.title} blinks for 30 seconds") { a.api.post("jack_blink", JSONObject().put("id", j.id).put("on", true)) }
            }
            if (can.optBoolean("off") && !j.uplink) does(if (j.on) "Turn off" else "Turn on", if (j.on) "Nothing plugged in here works then" else null, R.drawable.ic_m_power_settings_new) {
                if (!j.on) set(j, "${j.title} is on", "on" to true)
                else a.confirm("Turn off ${j.title}?", (who(j)?.let { "$it loses its connection. " } ?: "") + "It stays off, also after a restart, until you turn it on again.", "Turn off") { set(j, "${j.title} is off", "on" to false) }
            }
        }
        dialog = MaterialAlertDialogBuilder(a).setTitle(j.title + if (j.name.isNotEmpty() && j.name == j.title) " (${NetMap.portName(j.id)})" else "")
            .setView(ScrollView(a).apply { addView(box) }).setNegativeButton("Close", null).show()
    }

    private fun jobs(j: Jack, d: JSONObject) {
        if (j.job == "") { a.info("Several VLANs", "This port carries more than one network. Change it in Router → Interfaces, under VLANs."); return }
        val l = d.optJSONArray("jobs")?.objects().orEmpty()
        MaterialAlertDialogBuilder(a).setTitle("What is ${j.title} for?")
            .setTiles(l.map { (if (it.optString("id") == j.job) "✓ " else "") + it.optString("title") + "\n" + it.optString("text") }.toTypedArray()) { _, i ->
                val x = l[i]
                when {
                    x.optString("id") == j.job -> {}
                    x.optBoolean("missing") -> a.info("Guest", "Set up guest WiFi first, in the WiFi tab. After that this port can join it.")
                    else -> a.confirm("${x.optString("title")} on ${j.title}?", x.optString("text") + ". What is plugged in reconnects and gets a new address. Fixed addresses and port forwards for it don't work there.", "Change") {
                        set(j, "${j.title}: ${x.optString("title")}", "job" to x.optString("id"))
                    }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun vlan(j: Jack) = a.formDialog("VLAN of ${j.title}", listOf(Triple("VLAN number (1 = normal)", "${j.vlan ?: 1}", NUMBER)),
        message = "What is plugged in joins this VLAN. The cable to the main router carries it with its number (tagged), so the main router must have the same VLAN on that port. Otherwise the device has no connection.") { (v) ->
        val n = v.toIntOrNull()
        if (n == null || n !in 1..4094) a.toast("A number from 1 to 4094") else set(j, "${j.title} is in VLAN $n", "vlan" to n)
    }

    private fun limits(j: Jack) {
        val dec = NUMBER or android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL
        fun mb(k: Int) = if (k <= 0) "" else "%.1f".format(java.util.Locale.US, k / 1000.0).removeSuffix(".0")
        a.formDialog("Speed limit of ${j.title}", listOf(Triple("Download, Mbps (empty = none)", mb(j.limitDown), dec), Triple("Upload, Mbps (empty = none)", mb(j.limitUp), dec)),
            message = "For everything plugged in here together.") { (down, up) ->
            val v = listOf(down, up).map { t -> if (t.isBlank()) 0 else ((t.replace(',', '.').toDoubleOrNull() ?: -1.0) * 1000).toInt() }
            if (v.any { it < 0 || it in 1..63 || it > 1_000_000 }) a.toast("From 0.1 to 1000 Mbps")
            else set(j, "Saved", "limit" to JSONObject().put("down", v[0]).put("up", v[1]))
        }
    }

    private fun pickUplink(list: List<Jack>) {
        val l = list.filter { it.up }
        MaterialAlertDialogBuilder(a).setTitle("Port to the main router")
            .setTiles((l.map { it.title } + "Find it by itself").toTypedArray()) { _, i ->
                a.act("Saved") { a.api.post("switch_set", JSONObject().put("set", JSONObject().put("uplink", l.getOrNull(i)?.id ?: ""))) }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun wholeSwitch(root: LinearLayout, s: JSONObject, can: JSONObject, list: List<Jack>, change: Boolean) {
        fun title(id: String?) = list.firstOrNull { it.id == id }?.title ?: id ?: "?"
        root.sectionTitle("The whole switch")
        root.card {
            if (can.optBoolean("loop")) {
                val text = "Warns when a cable leads back to the switch, which slows down the whole network"
                if (change) switchRow("Loop detection", text, s.optBoolean("loop")) { switchSet(if (it) "Loop detection is on" else "Loop detection is off", "loop", it) }
                else row("Loop detection", if (s.optBoolean("loop")) "On" else "Off")
            }
            if (can.optBoolean("igmp") && change) switchRow("IPTV and streams only where wanted", "IGMP snooping: such streams don't go to every port", s.optBoolean("igmp")) {
                switchSet("Saved", "igmp", it)
            }
            if (can.optBoolean("mirror")) {
                val m = s.optJSONObject("mirror")
                row("Copy a port", if (m == null) "Off. Sends all traffic of one port to another as well, to look at it with a computer"
                    else "${title(m.optString("from"))} is copied to ${title(m.optString("to"))}", icon = R.drawable.ic_copy, onClick = a.may("internet") { mirror(list, m != null) })
            }
            if (can.optBoolean("trunk")) s.optJSONArray("trunks")?.objects().orEmpty().forEach { t ->
                val on = t.optJSONArray("members")?.strings().orEmpty(); val from = t.optJSONArray("ports")?.strings().orEmpty()
                row("Join ports ${title(from.firstOrNull())} to ${title(from.lastOrNull())}", if (on.isEmpty()) "Off. Two or more cables to the same device, as one faster link" else "Joined: " + on.joinToString { title(it) },
                    icon = R.drawable.ic_m_lan, onClick = a.may("internet") { trunk(t.optString("id"), from.mapNotNull { id -> list.firstOrNull { it.id == id && !it.uplink } }, on) })
            }
            row("Port to the main router", list.firstOrNull { it.uplink }?.title?.plus(if (data?.optBoolean("uplink_set") == true) ", picked by you" else ", found by itself") ?: "Not known",
                icon = R.drawable.ic_m_router, onClick = a.may("internet") { pickUplink(list) })
        }
    }

    private fun mirror(list: List<Jack>, on: Boolean) {
        if (on) { switchSet("Stopped", "mirror", JSONObject.NULL); return }
        fun pick(title: String, l: List<Jack>, then: (Jack) -> Unit) = MaterialAlertDialogBuilder(a).setTitle(title)
            .setTiles(l.map { it.title }.toTypedArray()) { _, i -> then(l[i]) }.setNegativeButton("Cancel", null).show()
        pick("Copy the traffic of", list) { from ->
            pick("To", list.filter { it.id != from.id && !it.uplink }) { to ->
                a.confirm("Copy ${from.title} to ${to.title}?", "Everything ${from.title} sends and receives also goes to ${to.title}, where a computer can read what isn't encrypted. Only do this on your own network.", "Copy") {
                    switchSet("${from.title} is copied to ${to.title}", "mirror", JSONObject().put("from", from.id).put("to", to.id))
                }
            }
        }
    }

    private fun trunk(id: String, from: List<Jack>, on: List<String>) {
        val picked = from.map { it.id in on }.toBooleanArray()
        MaterialAlertDialogBuilder(a).setTitle("Join which ports?")
            .setMultiChoiceItems(from.map { it.title }.toTypedArray(), picked) { _, i, yes -> picked[i] = yes }
            .setPositiveButton("Save") { _, _ ->
                val ids = from.filterIndexed { i, _ -> picked[i] }.map { it.id }
                if (ids.size == 1) a.toast("Pick at least two, or none")
                else switchSet(if (ids.isEmpty()) "Not joined any more" else "Joined. Set up the other end the same way", "trunks", JSONObject().put(id, JSONArray(ids)))
            }.setNegativeButton("Cancel", null).show()
    }

    companion object {
        /** For the row in the Router tab. */
        fun summary(p: JSONObject?): String {
            if (p == null) return "What is plugged in where, and how fast"
            val bad = p.optInt("trouble")
            return "${p.optInt("up")} of ${p.optInt("count")} in use" + if (bad > 0) " · $bad need${if (bad == 1) "s" else ""} a look" else ""
        }
    }
}

/** The sockets, side by side as on the back of the router. */
@SuppressLint("ViewConstructor")
class JacksView(context: Context, private val jacks: List<Jack>, private val onTap: (Jack) -> Unit) : View(context) {
    private val dp = resources.displayMetrics.density
    private val perRow = when { jacks.size <= 6 -> jacks.size; jacks.size <= 16 -> (jacks.size + 1) / 2; else -> 8 }.coerceIn(1, 8)
    private val rows = (jacks.size + perRow - 1) / perRow
    private val cellH = 78 * dp
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 2 * dp; strokeJoin = Paint.Join.ROUND }
    private val sp = resources.displayMetrics.scaledDensity
    private val label = android.text.TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.ink); textAlign = Paint.Align.CENTER; textSize = 11 * sp }
    private val inner = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER; textSize = 10.5f * sp; isFakeBoldText = true }

    init {
        contentDescription = "Ports: " + jacks.joinToString { "${it.title} " + if (!it.on) "off" else if (it.up) "in use" else "empty" }
    }

    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension(MeasureSpec.getSize(w), (rows * cellH).toInt())

    private fun colorOf(j: Jack) = context.color(when {
        !j.on || !j.up -> R.color.offline
        (j.speed ?: 1000) >= 1000 -> R.color.online
        else -> R.color.waiting
    })

    override fun onDraw(canvas: Canvas) {
        val cellW = width.toFloat() / perRow
        val s = minOf(cellW - 8 * dp, 50 * dp)
        jacks.forEachIndexed { i, j ->
            val cx = cellW * (i % perRow) + cellW / 2; val top = cellH * (i / perRow) + 6 * dp
            val c = colorOf(j); val l = cx - s / 2; val r = cx + s / 2; val b = top + s * 0.86f; val step = s * 0.14f
            // A socket: wide, with the notch for the plug's clip below.
            val p = Path().apply {
                moveTo(l, top); lineTo(r, top); lineTo(r, b - 2 * step); lineTo(r - step, b - 2 * step); lineTo(r - step, b - step); lineTo(r - 2 * step, b - step)
                lineTo(r - 2 * step, b); lineTo(l + 2 * step, b); lineTo(l + 2 * step, b - step); lineTo(l + step, b - step); lineTo(l + step, b - 2 * step); lineTo(l, b - 2 * step); close()
            }
            fill.color = androidx.core.graphics.ColorUtils.setAlphaComponent(c, if (j.up && j.on) 60 else 20)
            edge.color = c
            canvas.drawPath(p, fill); canvas.drawPath(p, edge)
            inner.color = context.color(if (j.up && j.on) R.color.ink else R.color.ink_soft)
            val text = if (!j.on) "off" else if (!j.up) "" else j.speed?.let { if (it >= 1000) "${NetMap.speedName(it).removeSuffix(" Gbps")}G" else "$it" } ?: "on"
            canvas.drawText(text, cx, top + s * 0.42f, inner)
            if (j.warns) { fill.color = context.color(R.color.blocked); canvas.drawCircle(r - dp, top + dp, 5 * dp, fill) }
            canvas.drawText(TextUtils.ellipsize(j.title, label, cellW - 4 * dp, TextUtils.TruncateAt.END).toString(), cx, b + 15 * dp, label)
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (e.actionMasked == MotionEvent.ACTION_UP && e.eventTime - e.downTime < 500) {
            val i = (e.y / cellH).toInt() * perRow + (e.x / (width.toFloat() / perRow)).toInt()
            jacks.getOrNull(i)?.let { playSoundEffect(android.view.SoundEffectConstants.CLICK); onTap(it) }
        }
        return true
    }
}
