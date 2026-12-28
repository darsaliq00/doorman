package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Router → Weekly report: the last 7 days in a few numbers; also sent every Sunday evening. */
object Weekly {
    fun open(a: MainActivity) = a.act {
        val r = a.api.get("weekly")
        a.runOnUiThread { if (r.has("error")) a.info("Weekly report", NEEDS_410) else show(a, r) }
    }

    /** The notification's text: only what there is to say. */
    fun text(r: JSONObject): String = lines(r).joinToString("\n") { "${it.first}: ${it.second}" }

    private fun lines(r: JSONObject): List<Pair<String, String>> = buildList {
        if (r.optBoolean("counted")) {
            add("Data used" to "↓ ${formatBytes(r.optLong("down"))} ↑ ${formatBytes(r.optLong("up"))}")
            val top = r.optJSONArray("top")?.objects().orEmpty().take(3)
            if (top.isNotEmpty()) add("Most by" to top.joinToString { "${it.optString("name")} (${formatBytes(it.optLong("bytes"))})" })
        }
        r.optJSONObject("outages")?.takeIf { it.optBoolean("on") }?.let { o ->
            val n = o.optInt("count"); val off = o.optInt("off_count")
            add("Outages" to (if (n == 0) "none" else "$n, ${OutagesPage.length(o.optLong("seconds"))} in all") +
                if (off > 0) "; router off $off time${if (off == 1) "" else "s"}" else "")
        }
        val fresh = r.optJSONArray("new_devices")?.strings().orEmpty()
        add("New devices" to if (fresh.isEmpty()) "none" else fresh.take(5).joinToString() + if (fresh.size > 5) " and ${fresh.size - 5} more" else "")
        r.optJSONArray("children")?.objects().orEmpty().forEach { add(it.optString("name") to ScreenTime.week(it)) }
        if (!r.isNull("avg_ping")) add("Average ping" to "%.0f ms".format(r.optDouble("avg_ping")))
    }

    private fun show(a: MainActivity, r: JSONObject) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        lines(r).forEach { box.row(it.first, it.second.replaceFirstChar { c -> c.uppercase() }) }
        if (!r.optBoolean("counted")) box.note("Data use isn't counted on this router. Tap the data tile on Home to turn it on.")
        box.note("You get this every Sunday evening as a notification. Router → Alerts turns it off.")
        MaterialAlertDialogBuilder(a).setTitle("Last 7 days").setView(ScrollView(a).apply { addView(box) }).setPositiveButton("Close", null).show()
    }
}

/** Router → Open port check: risky services on the devices at home, and ports open to the internet. */
object Ports {
    fun open(a: MainActivity) = a.act {
        val r = a.api.get("ports")
        a.runOnUiThread {
            if (r.has("error")) a.info("Open port check", if (r.optString("error") == "unknown action") NEEDS_410 else r.optString("error"))
            else if (r.optLong("time") > 0) show(a, r) else ask(a)
        }
    }

    private fun ask(a: MainActivity) = a.confirm("Check for open ports?", "The router tries to connect to 14 well-known risky ports on every device " +
        "that is online at home. It only connects, it doesn't log in or change anything. This takes up to half a minute.", "Check") {
        a.toast("Checking the devices…")
        a.act { val r = a.api.post("ports_scan"); a.runOnUiThread { show(a, r) } }
    }

    private fun show(a: MainActivity, r: JSONObject) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        val devs = r.optJSONArray("devices")?.objects().orEmpty()
        val fw = r.optJSONArray("forwards")?.objects().orEmpty()
        box.note("Checked ${r.optInt("checked")} devices on ${OutagesPage.time(r.optLong("time"))}.").setPadding(a.dp(24), a.dp(8), a.dp(24), a.dp(4))
        if (fw.isNotEmpty()) {
            box.sectionTitle("Open to the whole internet").setPadding(a.dp(24), a.dp(8), a.dp(24), a.dp(4))
            fw.forEach { f ->
                val risky = f.optString("risky").takeIf { !f.isNull("risky") }
                box.row("Port ${f.optString("port")} to ${f.optString("device")}", (risky?.let { "$it: risky, better remove this port forward" } ?:
                    "A port forward you or someone else made") + "\nRouter → Port forwarding",
                    icon = if (risky != null) R.drawable.ic_m_block else R.drawable.ic_m_public)
            }
        }
        box.sectionTitle("Devices at home").setPadding(a.dp(24), a.dp(8), a.dp(24), a.dp(4))
        if (devs.isEmpty()) box.row("Nothing risky found", "None of the well-known risky ports answered", icon = R.drawable.ic_m_check_circle)
        devs.forEach { d ->
            val ports = d.optJSONArray("ports")?.objects().orEmpty()
            box.row(d.optString("name"), ports.joinToString("\n") { "${it.optString("name")} (port ${it.optInt("port")}): ${it.optString("why")}" },
                icon = if (ports.any { it.optBoolean("high") }) R.drawable.ic_m_block else R.drawable.ic_m_info)
        }
        box.note("Devices that were off, or that hide from the router, aren't in this list.")
        MaterialAlertDialogBuilder(a).setTitle("Open port check").setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Close", null).apply { if (a.can("tests")) setNeutralButton("Check again") { _, _ -> ask(a) } }.show()
    }
}

/** Router → Dynamic DNS: a name that follows the router's changing internet address. */
object Ddns {
    fun open(a: MainActivity) = a.act {
        val s = a.api.get("ddns")
        a.runOnUiThread { if (s.has("error") && !s.has("providers")) a.info("Dynamic DNS", NEEDS_410) else show(a, s) }
    }

    private fun title(s: JSONObject, id: String) = s.optJSONArray("providers")?.objects().orEmpty().firstOrNull { it.optString("id") == id }?.optString("title") ?: id

    private fun show(a: MainActivity, s: JSONObject) {
        val change = a.can("internet")
        val shared = s.optString("shared").takeIf { !s.isNull("shared") }
        val ip = s.optString("wan_ip")
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        lateinit var dlg: androidx.appcompat.app.AlertDialog
        when {
            shared == "cgnat" -> box.row("It can't work on this line", "Your provider shares one internet address between many homes (CGNAT): yours is $ip. " +
                "A name can't lead to your home then. Ask the provider for a public address, or use Tailscale, which works anyway.", icon = R.drawable.ic_m_block)
            shared != null -> box.row("Another router is in between", "This router's address is $ip, a private one. " +
                "Set dynamic DNS up on the router or modem in front, or put that one in bridge mode.", icon = R.drawable.ic_m_block)
            ip.isEmpty() -> box.row("No internet address", "The router is offline right now.", icon = R.drawable.ic_m_info)
            else -> box.row("This line has its own address", "$ip, so a name can lead to it.", icon = R.drawable.ic_m_check_circle)
        }
        if (s.optBoolean("on")) {
            val err = s.optString("error").takeIf { !s.isNull("error") }
            box.row(s.optString("host"), title(s, s.optString("provider")) + "\n" + (err?.let { "Problem: $it" } ?:
                "Points to ${s.optString("ip")} since ${OutagesPage.time(s.optLong("time"))}"), icon = R.drawable.ic_m_public)
        }
        if (!s.optBoolean("on")) box.note("Dynamic DNS keeps a name like myhome.duckdns.org pointing at your home when the address changes. " +
            "You need a free account at one of the services. The name alone opens nothing: that takes a port forward or a VPN server.")
        dlg = MaterialAlertDialogBuilder(a).setTitle("Dynamic DNS").setView(ScrollView(a).apply { addView(box) })
            .setNegativeButton("Close", null).apply {
                if (change && shared == null && ip.isNotEmpty()) setPositiveButton(if (s.optBoolean("on")) "Change" else "Set up") { _, _ -> pick(a, s) }
                if (change && s.optBoolean("on")) setNeutralButton("Turn off") { _, _ ->
                    a.act("Dynamic DNS is off") { a.api.post("ddns_set", JSONObject().put("set", JSONObject().put("on", false))) }
                }
            }.show()
    }

    private fun pick(a: MainActivity, s: JSONObject) {
        val list = s.optJSONArray("providers")?.objects().orEmpty()
        MaterialAlertDialogBuilder(a).setTitle("Which service?")
            .setTiles(list.map { it.optString("title") }.toTypedArray()) { _, i -> form(a, s, list[i]) }
            .setNegativeButton("Cancel", null).show()
    }

    private fun form(a: MainActivity, s: JSONObject, p: JSONObject) {
        val id = p.optString("id"); val same = s.optString("provider") == id
        val needs = p.optJSONArray("needs")?.strings().orEmpty()
        val keep = if (same && s.optBoolean("has_secret")) " (empty = keep)" else ""
        val fields = needs.map { k -> when (k) {
            "host" -> Triple(if (id == "duckdns") "Name, for example myhome.duckdns.org" else "Name", if (same) s.optString("host") else "", IP)
            "user" -> Triple("User name", if (same) s.optString("user") else "", TEXT)
            "token" -> Triple("Token$keep", "", PASSWORD)
            "pass" -> Triple("Password$keep", "", PASSWORD)
            else -> Triple("Update link, with {ip} for the address$keep", "", IP)
        } }
        a.formDialog(p.optString("title"), fields, ok = "Save", message = "The router tries it right away. The login is kept on the router only.") { v ->
            val set = JSONObject().put("on", true).put("provider", id)
            needs.forEachIndexed { i, k -> set.put(k, v[i]) }
            a.act("Dynamic DNS is on") { a.api.post("ddns_set", JSONObject().put("set", set)) }
        }
    }
}

/** WiFi → New guest password: by itself every week or month, or right now. */
object GuestPassword {
    fun text(g: JSONObject) = when (g.optString("rotate")) {
        "week" -> "Every week"; "month" -> "Every month"; else -> "Only when you change it"
    } + if (g.optLong("rotate_at") > 0) ", next on ${OutagesPage.time(g.optLong("rotate_at"))}" else ""

    fun open(a: MainActivity, showQr: () -> Unit) {
        MaterialAlertDialogBuilder(a).setTitle("New guest password")
            .setTiles(arrayOf("Every week\nAt 4 in the morning", "Every month\nOn the 1st at 4 in the morning", "Never by itself", "Make a new one now\nGuests have to join again")) { _, i ->
                if (i == 3) a.act {
                    a.api.post("guest_rotate", JSONObject().put("now", true))
                    a.runOnUiThread { a.toast("New password, here is its QR code"); showQr() }
                } else a.act("Saved") { a.api.post("guest_rotate", JSONObject().put("every", listOf("week", "month", "")[i])) }
            }.setNegativeButton("Cancel", null).show()
    }
}

/** Seven days by 24 hours: the darker a box, the more of that hour the device was online. */
@SuppressLint("ViewConstructor")
class HoursGrid(context: Context, private val days: List<JSONObject>) : View(context) {
    private val box = Paint(Paint.ANTI_ALIAS_FLAG)
    private val on = context.color(R.color.chart_down); private val off = context.color(R.color.line)
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.color(R.color.ink_soft)
        textSize = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 11f, resources.displayMetrics)
    }
    private val names = days.map { SimpleDateFormat("EEE", Locale.getDefault()).format(Date(it.optLong("t") * 1000)) }

    init { contentDescription = days.indices.joinToString(". ") { "${names[it]}: ${text(days[it])}" } }

    override fun onDraw(canvas: Canvas) {
        val left = (names.maxOfOrNull { ink.measureText(it) } ?: 0f) + context.dp(8)
        val foot = ink.textSize * 1.8f
        val w = (width - left) / 24; val h = (height - foot) / days.size; val gap = context.dp(1).toFloat()
        days.forEachIndexed { d, o ->
            val y = d * h
            canvas.drawText(names[d], 0f, y + h / 2 + ink.textSize / 3, ink)
            val hours = o.optJSONArray("hours")
            for (i in 0 until 24) {
                val m = hours?.optInt(i) ?: 0
                box.color = if (m == 0) off else androidx.core.graphics.ColorUtils.blendARGB(off, on, 0.35f + 0.65f * m / 60f)
                if (hours == null) box.alpha = 70          // that day wasn't counted
                canvas.drawRoundRect(left + i * w + gap, y + gap, left + (i + 1) * w - gap, y + h - gap, gap * 2, gap * 2, box)
            }
        }
        for (i in 0 until 24 step 6) canvas.drawText("%02d".format(Locale.US, i), left + i * w, height - ink.textSize * 0.4f, ink)
    }

    companion object {
        private fun minutes(o: JSONObject): Int? = o.optJSONArray("hours")?.let { h -> (0 until h.length()).sumOf { h.optInt(it) } }

        /** "5 h 20 min", or that there's nothing for that day. */
        fun text(o: JSONObject): String = minutes(o)?.let { if (it == 0) "not online" else if (it < 60) "$it min" else "${it / 60} h ${it % 60} min" } ?: "not counted"
    }
}
