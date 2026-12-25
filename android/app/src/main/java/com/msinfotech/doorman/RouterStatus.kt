package com.msinfotech.doorman

import android.content.Intent
import android.content.res.ColorStateList
import android.text.Editable
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.TextWatcher
import android.text.style.ForegroundColorSpan
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import org.json.JSONObject

/** Added to what a router with an older Doorman can't answer. */
const val NEEDS_430 = "This needs Doorman 4.3.0 on the router: Router → Check for updates."

/** How the router is doing: the card at the top of the Router tab, and the page behind it. */
object RouterStatus {
    fun problems(s: JSONObject) = s.optJSONArray("problems")?.objects().orEmpty()

    /** "All good", or what's wrong; with the numbers below. */
    fun card(a: MainActivity, root: LinearLayout, s: JSONObject, open: () -> Unit) {
        val found = problems(s)
        val tint = when {
            found.isEmpty() -> R.color.approved_bg
            found.any { it.optString("level") == "bad" } -> R.color.blocked_bg
            else -> R.color.waiting_bg
        }
        root.card(a.color(tint)) {
            val title = when (found.size) { 0 -> "Router: all good"; 1 -> found[0].optString("title"); else -> "${found.size} things need a look" }
            row(title, numbers(s), trailing = "Details", icon = if (found.isEmpty()) R.drawable.ic_m_check_circle else R.drawable.ic_m_health_and_safety)
                .setOnClickListener { open() }        // keeps the card's colour, which a row with its own click has not
        }
    }

    private fun numbers(s: JSONObject) = listOfNotNull(
        "Processor ${s.optInt("cpu")}%",
        s.optJSONObject("memory")?.let { "memory ${formatBytes(it.optLong("available"))} free" },
        s.optJSONObject("storage")?.let { "storage ${formatBytes(it.optLong("free"))} free" },
        if (s.isNull("temperature")) null else "${s.optInt("temperature")} °C",
        "up ${formatDuration(s.optLong("uptime"))}").joinToString(" · ")
}

/** Router status: what needs a look, how full everything is, and what keeps the router busy. Updates by itself. */
class StatusPage(a: MainActivity) : SubPage(a) {
    override val title = RouterPage.STATUS
    private var data: JSONObject? = null

    override suspend fun load() { data = a.api.get("router_status", "full=1") }

    private var ticks = 0
    override suspend fun tick(): Boolean {
        if (data?.has("error") != false || ++ticks % 2 != 0) return false
        data = try { a.api.get("router_status", "full=1").takeIf { !it.has("error") } } catch (e: Exception) { null } ?: return false
        return true
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val s = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (s.has("error")) { root.card { row("Can't show it", NEEDS_430) }; return }

        val found = RouterStatus.problems(s)
        if (found.isEmpty()) root.card(a.color(R.color.approved_bg)) { row("All good", "Nothing needs a look right now.", icon = R.drawable.ic_m_check_circle) }
        found.forEach { p ->
            root.card(a.color(if (p.optString("level") == "bad") R.color.blocked_bg else R.color.waiting_bg)) {
                row(p.optString("title"), p.optString("detail"), icon = R.drawable.ic_m_health_and_safety)
            }
        }

        root.sectionTitle("Right now")
        root.card {
            meter("Processor", "${s.optInt("cpu")}%", s.optInt("cpu") / 100f)
            s.optJSONObject("memory")?.let { used("Memory", it.optLong("total"), it.optLong("available")) }
            s.optJSONObject("storage")?.let { used("Storage", it.optLong("total"), it.optLong("free")) }
            s.optJSONObject("connections")?.takeIf { it.optLong("max") > 0 }?.let {
                meter("Open connections", "${it.optLong("now")} of ${it.optLong("max")}", it.optLong("now").toFloat() / it.optLong("max"))
            }
            // From 30 °C (cool) to 105 °C (where chips slow down).
            if (!s.isNull("temperature")) meter("Temperature", "${s.optInt("temperature")} °C", (s.optInt("temperature") - 30) / 75f)
        }

        s.optJSONObject("programs")?.let { p ->
            val cpu = p.optJSONArray("cpu")?.objects().orEmpty()
            root.sectionTitle("Busiest programs")
            root.card {
                if (cpu.isEmpty()) row("Nothing busy", "No program uses the processor much.")
                cpu.forEach { row(it.optString("name"), trailing = "%.1f%%".format(it.optDouble("cpu"))) }
            }
            root.sectionTitle("Most memory")
            root.card { p.optJSONArray("memory")?.objects()?.forEach { row(it.optString("name"), trailing = formatBytes(it.optLong("memory"))) } }
        }

        root.sectionTitle("This router")
        root.card {
            row(s.optString("model").ifEmpty { "Router" }, s.optString("firmware"))
            row("Running for", formatDuration(s.optLong("uptime")))
            val load = s.optJSONArray("loads")
            if (load != null && load.length() == 3) row("Load", "%.2f · %.2f · %.2f (last 1, 5 and 15 minutes), %d cores"
                .format(load.optDouble(0), load.optDouble(1), load.optDouble(2), s.optInt("cores")))
        }
        root.note("Updates by itself while this page is open.")
    }

    private fun LinearLayout.used(name: String, total: Long, free: Long) {
        if (total > 0) meter(name, "${formatBytes(free)} free of ${formatBytes(total)}", (total - free).toFloat() / total)
    }

    /** A name and its value over a bar that turns orange, then red, as it fills up. */
    private fun LinearLayout.meter(name: String, value: String, part: Float) {
        val share = part.coerceIn(0.01f, 1f)
        row(name, trailing = value).setPadding(context.dp(16), context.dp(12), context.dp(16), context.dp(6))
        addView(LinearLayout(context).apply {
            addView(View(context).apply {
                setBackgroundResource(R.drawable.bg_pill)
                backgroundTintList = ColorStateList.valueOf(context.color(if (share > 0.92f) R.color.blocked else if (share > 0.8f) R.color.waiting else R.color.chart_down))
            }, LinearLayout.LayoutParams(0, context.dp(6), share))
            addView(View(context), LinearLayout.LayoutParams(0, context.dp(6), 1f - share))
        }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
            .apply { setMargins(context.dp(16), 0, context.dp(16), context.dp(10)) })
    }
}

/** The router's system log, newest first, with a search and only the problems if wanted. */
class LogPage(a: MainActivity) : SubPage(a) {
    override val title = RouterPage.LOG
    private class Line(val time: String, val text: String, val problem: Boolean, val raw: String)

    private var lines: List<Line>? = null
    private var failed: String? = null
    private var query = ""
    private var onlyProblems = false
    private var list: TextView? = null
    private var count: TextView? = null

    override suspend fun load() {
        val r = a.api.get("syslog", "n=1000")
        failed = r.optString("error").takeIf { it.isNotEmpty() }?.let { if (it == "unknown action") NEEDS_430 else it }
        lines = r.optString("text").lines().filter { it.isNotBlank() }.map(::parse).reversed()
    }

    // "Fri Dec 25 00:28:11 2026 daemon.info dnsmasq[123]: text"
    private val form = Regex("^\\w{3} (\\w{3} +\\d+ \\d\\d:\\d\\d:\\d\\d) \\d{4} \\w+\\.(\\w+) (.*)$")
    private fun parse(s: String): Line {
        val (time, level, text) = form.find(s)?.destructured ?: return Line("", s, false, s)
        return Line(time, text, level in setOf("warn", "warning", "err", "error", "crit", "alert", "emerg"), s)
    }

    private fun wanted(): List<Line> {
        val words = query.lowercase().split(' ').filter { it.isNotEmpty() }
        return lines.orEmpty().filter { l -> (!onlyProblems || l.problem) && words.all { it in l.raw.lowercase() } }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        list = null
        if (lines == null) { if (error == null) root.card { row("Loading…") }; return }
        failed?.let { why -> root.card { row("No log to show", why) }; return }

        val box = TextInputLayout(a, null, com.google.android.material.R.attr.textInputOutlinedStyle).apply {
            hint = "Search the log"
            endIconMode = TextInputLayout.END_ICON_CLEAR_TEXT
            setPadding(a.dp(4), a.dp(4), a.dp(4), a.dp(4))
        }
        box.addView(TextInputEditText(box.context).apply {
            setText(query); isSingleLine = true
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, st: Int, c: Int, af: Int) {}
                override fun onTextChanged(s: CharSequence?, st: Int, b: Int, c: Int) {}
                // Only the list, not the page: the keyboard stays open.
                override fun afterTextChanged(s: Editable?) { query = s?.toString().orEmpty(); show() }
            })
        })
        root.addView(box)
        root.card {
            toggle("Everything", "Problems", onlyProblems) { onlyProblems = it; show() }
            buttons("Refresh" to { a.refresh() }, "Share" to { share() }, outlined = true)
            count = note("")
            list = mono("")
        }
        show()
    }

    private fun show() {
        val found = wanted()
        val text = SpannableStringBuilder()
        found.take(SHOWN).forEach { l ->
            val at = text.length
            if (l.time.isNotEmpty()) text.append(l.time).append("  ")
            text.setSpan(ForegroundColorSpan(a.color(R.color.ink_soft)), at, text.length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
            val from = text.length
            text.append(l.text)
            if (l.problem) text.setSpan(ForegroundColorSpan(a.color(R.color.waiting)), from, text.length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
            text.append("\n\n")
        }
        list?.text = text
        count?.text = when {
            found.isEmpty() -> if (onlyProblems && query.isBlank()) "No warnings or errors in the last ${lines.orEmpty().size} lines." else "Nothing found."
            found.size > SHOWN -> "The newest $SHOWN of ${found.size} lines, newest first."
            else -> "${found.size} line${if (found.size == 1) "" else "s"}, newest first."
        }
    }

    private fun share() {
        val found = wanted()
        if (found.isEmpty()) { a.toast("Nothing to share"); return }
        a.confirm("Share these ${found.size} lines?", "Passwords and keys are taken out, but names and addresses of your devices are in it. Look through it before you post it somewhere.", "Share") {
            // Oldest first, as logs are read. Android refuses to pass on much more than this.
            val text = found.reversed().joinToString("\n") { it.raw }.takeLast(200_000)
            a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
                .putExtra(Intent.EXTRA_SUBJECT, "Router system log").putExtra(Intent.EXTRA_TEXT, text), "Share the log"))
        }
    }

    private companion object { const val SHOWN = 300 }
}
