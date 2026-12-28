package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.View
import android.widget.LinearLayout
import com.google.android.material.timepicker.MaterialTimePicker
import com.google.android.material.timepicker.TimeFormat
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Router → DNS: who looks up the names of websites, and whether that is encrypted. */
class DnsPage(a: MainActivity) : SubPage(a) {
    override val title = "DNS"
    private var data: JSONObject? = null
    private var busy = false

    override suspend fun load() { data = a.api.get("dns") }

    private fun set(provider: String, encrypted: Boolean, done: String) {
        if (busy) return
        busy = true
        a.toast(if (encrypted) "Setting up, this can take a minute…" else "Changing…")
        a.act { try {
            a.api.post("dns_set", JSONObject().put("set", JSONObject().put("provider", provider).put("encrypted", encrypted)))
            a.toast(done)
        } catch (e: Exception) { a.runOnUiThread { a.info("DNS was not changed", e.message?.replaceFirstChar { it.uppercase() } ?: "No answer") } }
        finally { busy = false } }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("providers")) { root.card { row("Update the router for this", NEEDS_470) }; return }
        when (d.optString("via")) {
            "main" -> { root.card { row("The main router does this", "Devices ask it for the names of websites. Change DNS there.") }; return }
            "none" -> { root.card { row("Not possible here", "This router has no dnsmasq.") }; return }
        }
        if (d.optBoolean("login")) { root.card { row("Connect AdGuard Home first", "It looks up the names on this router. Router → Ad blocking.") }; return }
        if (!d.isNull("error")) root.card(a.color(R.color.blocked_bg)) { row("No answer from AdGuard Home", d.optString("error")) }
        val now = d.optString("provider"); val enc = d.optBoolean("encrypted"); val list = d.optJSONArray("providers")?.objects().orEmpty()
        val agh = d.optString("via") == "adguard"
        fun title(id: String) = list.firstOrNull { it.optString("id") == id }?.optString("title") ?: id

        if (d.optBoolean("fallback")) root.card(a.color(R.color.waiting_bg)) {
            row("Not encrypted right now", "${title(now)} didn't answer over HTTPS, so the router asks it the normal way. It goes back by itself.", icon = R.drawable.ic_m_info)
        }
        root.sectionTitle("Who looks up website names")
        root.card {
            val mark: (Boolean) -> String? = { if (it) "In use" else null }
            row("Automatic", if (agh) "What was set in AdGuard Home before" else "Your internet provider" +
                (d.optJSONArray("isp")?.strings().orEmpty().takeIf { it.isNotEmpty() }?.let { " (${it.joinToString()})" } ?: ""),
                trailing = mark(now == "auto"), icon = R.drawable.ic_m_router, onClick = if (now == "auto") null else a.may("internet") { set("auto", false, "Back to automatic") })
            list.forEach { p ->
                val id = p.optString("id")
                row(p.optString("title"), p.optString("text"), trailing = mark(now == id), icon = R.drawable.ic_m_dns, onClick = if (now == id) null else a.may("internet") {
                    set(id, enc || agh, "${p.optString("title")} looks up names now")
                })
            }
            if (now == "custom") row("Your own servers", d.optJSONArray("servers")?.strings().orEmpty().joinToString("\n"), trailing = "In use", icon = R.drawable.ic_m_tune)
        }
        if (now in list.map { it.optString("id") }) root.card {
            if (a.can("internet")) switchRow("Encrypted", "Your provider can't read which names are looked up", enc) { on ->
                if (!on || agh || d.optBoolean("installed")) set(now, on, if (on) "Lookups are encrypted" else "Not encrypted any more")
                else a.confirm("Install https-dns-proxy?", "The router needs this small package for it. It comes from OpenWrt's own package list.", "Install") { set(now, true, "Lookups are encrypted") }
                a.redraw()
            } else row("Encrypted", if (enc) "Yes" else "No")
        }
        root.note((if (agh) "AdGuard Home looks up the names on this router, so its servers are changed. Ad blocking stays on. " else "") +
            "Blocked sites and safe search keep working. Every change is tested with a real lookup and taken back if it fails. " +
            "The company you pick sees which names your home looks up. Your provider still sees which addresses you connect to.")
    }

    companion object {
        fun summary(d: JSONObject?): String = when {
            d == null -> "Cloudflare, Google or AdGuard, encrypted"
            d.optString("via") == "adguard" -> "Through AdGuard Home"
            d.optString("via") == "main" -> "The main router does this"
            else -> when (val p = d.optString("provider")) { "auto" -> "Automatic"; "custom" -> "Your own servers"; "cloudflare" -> "Cloudflare"; "google" -> "Google"; "adguard" -> "AdGuard"; else -> p } +
                if (d.optBoolean("encrypted")) ", encrypted" else ""
        }
    }
}

/** Router → Speed tests: the results over time, and a test every night. */
class SpeedsPage(a: MainActivity) : SubPage(a) {
    override val title = "Speed tests"
    private var data: JSONObject? = null
    private var running = false

    override suspend fun load() { data = a.api.get("speeds") }

    private fun save(done: String, vararg v: Pair<String, Any>) = a.act(done) {
        a.api.post("speeds_set", JSONObject().put("set", JSONObject().apply { v.forEach { (k, x) -> put(k, x) } }))
    }

    private fun test() {
        if (running) return
        running = true; a.redraw()
        a.act { try { a.api.post("speedtest") } finally { running = false } }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("entries")) { root.card { row("Update the router for this", NEEDS_470) }; return }
        if (!d.optBoolean("can")) root.card { row("Not measured here", "Either the main router has the internet connection, or this router's processor is too slow for a true result.") }
        val list = d.optJSONArray("entries")?.objects().orEmpty(); val test = a.can("tests")

        root.card {
            if (list.size >= 2) {
                addView(SpeedGraph(context, list.takeLast(60)), LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, a.dp(170)).apply { setMargins(a.dp(14), a.dp(12), a.dp(14), 0) })
                note("Blue: download. Orange: upload. " + average(list))
            } else row(if (list.isEmpty()) "No results yet" else "One result so far", "The graph starts with the second test.")
            if (test && d.optBoolean("can")) buttons((if (running) "Running, about 30 seconds…" else "Test now") to { test() })
        }
        if (d.optBoolean("can") || d.optBoolean("on")) root.card {
            val sub = "At ${d.optString("time")}. Uses about ${d.optInt("megabytes")} MB each time, ${"%.1f".format(d.optInt("megabytes") * 30 / 1000.0)} GB a month"
            if (test) switchRow("Test every night", sub, d.optBoolean("on")) { on -> save(if (on) "Every night at ${d.optString("time")}" else "Off", "on" to on) }
            else row("Test every night", if (d.optBoolean("on")) sub else "Off")
            if (test && d.optBoolean("on")) row("At ${d.optString("time")}", "Change the time", icon = R.drawable.ic_m_timer) { time(d.optString("time")) }
            if (d.optString("upload_needs") == "curl" && !d.isNull("upload_needs") && a.can("software")) row("Upload isn't measured", "Tap to install curl on the router", icon = R.drawable.ic_m_info) {
                a.act("curl installed") { a.api.post("install", JSONObject().put("package", "curl")) }
            }
        }
        if (list.isNotEmpty()) {
            root.sectionTitle("Results")
            root.card {
                val day = SimpleDateFormat("EEE d MMM, HH:mm", Locale.getDefault())
                list.reversed().take(30).forEach { e ->
                    row("↓ ${formatBits(e.optLong("down"))}" + (if (e.isNull("up")) "" else "   ↑ ${formatBits(e.optLong("up"))}"),
                        day.format(Date(e.optLong("time") * 1000)) + (if (e.isNull("ping")) "" else " · ping %.0f ms".format(e.optDouble("ping"))) + if (e.optBoolean("auto")) " · by itself" else "")
                }
                if (test) buttons("Clear" to { a.confirm("Clear the results?", "They can't be brought back.", "Clear") { save("Cleared", "clear" to true) } }, outlined = true)
            }
        }
        root.note("Measured on the router itself, so WiFi doesn't matter. If someone uses the internet during the test, the result is lower. Results stay on the router: the last 200.")
    }

    private fun time(now: String) {
        val (h, m) = now.split(":").mapNotNull { it.toIntOrNull() }.let { if (it.size == 2) it else listOf(4, 10) }
        MaterialTimePicker.Builder().setTimeFormat(TimeFormat.CLOCK_24H).setHour(h).setMinute(m).setTitleText("At what time?").build().apply {
            addOnPositiveButtonClickListener { val t = "%02d:%02d".format(Locale.US, hour, minute); save("Every night at $t", "on" to true, "time" to t) }
            show(a.supportFragmentManager, "speeds")
        }
    }

    companion object {
        fun average(l: List<JSONObject>): String {
            val v = l.map { it.optLong("down") }.filter { it > 0 }
            return if (v.isEmpty()) "" else "Download on average ${formatBits(v.average().toLong())}, lowest ${formatBits(v.min())}."
        }

        fun summary(s: JSONObject?): String {
            if (s == null) return "Results over time, a test every night"
            val last = s.optJSONObject("last")
            return (if (last == null) "No results yet" else "Last: ${formatBits(last.optLong("down"))}") + if (s.optBoolean("on")) " · every night" else ""
        }
    }
}

/** Download and upload of the last tests as two lines. */
@SuppressLint("ViewConstructor")
class SpeedGraph(context: Context, private val list: List<JSONObject>) : View(context) {
    private val dp = resources.displayMetrics.density
    private fun pen(c: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(c); style = Paint.Style.STROKE; strokeWidth = 2 * dp; strokeJoin = Paint.Join.ROUND; strokeCap = Paint.Cap.ROUND }
    private val down = pen(R.color.chart_down); private val up = pen(R.color.chart_up)
    private val grid = Paint().apply { color = context.color(R.color.line); strokeWidth = dp }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.ink_soft); textSize = 10 * resources.displayMetrics.scaledDensity }

    init { contentDescription = "Speed over time. " + SpeedsPage.average(list) }

    /** The next round number above the fastest result: 1, 2 or 5 times a power of ten. */
    private fun top(max: Double): Double {
        val p = Math.pow(10.0, Math.floor(Math.log10(max)))
        return listOf(1.0, 2.0, 5.0, 10.0).first { it * p >= max } * p
    }

    private fun short(bps: Double) = formatBits(bps.toLong()).replace(".0 ", " ")

    override fun onDraw(canvas: Canvas) {
        val max = list.maxOf { maxOf(it.optLong("down"), if (it.isNull("up")) 0 else it.optLong("up")) }.toDouble()
        if (max <= 0) return
        val top = top(max); val foot = ink.textSize * 1.7f; val head = ink.textSize; val left = ink.measureText(short(top)) + 6 * dp
        val h = height - foot - head; val w = width - left - 4 * dp
        for (k in 0..2) {
            val y = head + h * k / 2
            canvas.drawLine(left, y, width.toFloat(), y, grid)
            canvas.drawText(if (k == 2) "0" else short(top * (2 - k) / 2), 0f, y + ink.textSize / 3, ink)
        }
        fun x(i: Int) = left + w * i / (list.size - 1).coerceAtLeast(1)
        for ((key, pen) in listOf("down" to down, "up" to up)) {
            val path = Path(); var open = false
            list.forEachIndexed { i, e ->
                if (e.isNull(key)) { open = false; return@forEachIndexed }
                val y = head + (h * (1 - e.optLong(key) / top)).toFloat()
                if (open) path.lineTo(x(i), y) else path.moveTo(x(i), y)
                open = true
                if (list.size <= 20) canvas.drawCircle(x(i), y, 1.5f * dp, pen)
            }
            canvas.drawPath(path, pen)
        }
        val day = SimpleDateFormat("d MMM", Locale.getDefault())
        val a = day.format(Date(list.first().optLong("time") * 1000)); val b = day.format(Date(list.last().optLong("time") * 1000))
        canvas.drawText(a, left, height - 3 * dp, ink)
        if (a != b) canvas.drawText(b, width - ink.measureText(b) - 2 * dp, height - 3 * dp, ink)
    }
}
