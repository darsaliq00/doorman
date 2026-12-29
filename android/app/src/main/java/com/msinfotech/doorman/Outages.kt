package com.msinfotech.doorman

import android.content.Intent
import android.widget.LinearLayout
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Home → Outages: when the internet was down, for how long and why, to show the provider. */
class OutagesPage(a: MainActivity) : SubPage(a) {
    override val title = "Outages"
    private var data: JSONObject? = null

    override suspend fun load() { data = a.api.get("outages") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (d.has("error")) { root.card { row("Update the router for the outage log", NEEDS_410) }; return }
        val list = d.optJSONArray("entries")?.objects().orEmpty()

        d.optJSONObject("current")?.let { o ->
            root.card(a.color(R.color.blocked_bg)) {
                row("Internet is down now", "Since ${time(o.optLong("start"))} · ${cause(o.optString("cause"))}")
            }
        }
        d.optJSONObject("cycle")?.let { cycle(root, it) }
        root.sectionTitle("In total")
        root.card {
            row("Last 7 days", total(d.optJSONObject("week")))
            row("Last 30 days", total(d.optJSONObject("month")))
        }
        root.sectionTitle("Outages")
        root.card {
            if (list.isEmpty()) row("None recorded", if (d.optBoolean("on")) "Outages show up here once the internet is back." else "Recording is off.")
            list.take(SHOWN).forEach { e ->
                row(cause(e.optString("cause")), span(e), trailing = length(e.optLong("end") - e.optLong("start")))
            }
            if (list.size > SHOWN) note("${list.size - SHOWN} older ones are in the shared report.")
            if (list.isNotEmpty()) buttons("Share with ISP" to { share(d, list) }, outlined = true)
        }
        root.sectionTitle("Recording")
        root.card {
            if (!a.can("system")) row("Record outages", if (d.optBoolean("on")) "On" else "Off")
            else {
                switchRow("Record outages", "Also how long the router itself was off, for example in a power cut", d.optBoolean("on")) { on ->
                    a.act(if (on) "Recording outages" else "Stopped recording. The list stays") { a.api.post("outages_set", JSONObject().put("on", on)) }
                }
                if (list.isNotEmpty()) row("Clear log", "Deletes every entry on the router") {
                    a.confirm("Clear the outage log?", "All ${list.size} entries are deleted on the router. This can't be undone.", "Clear") {
                        a.act("Log cleared") { a.api.post("outages_clear") }
                    }
                }
            }
        }
        root.note("Times are exact to about a minute. \"Router was off\" can be a power cut or a pulled plug: the router can't tell which. " +
            "Its start can be up to 5 minutes early (15 on small routers).")
    }

    /** The provider hangs up a fixed time after every dial. Dialling at night moves that to the night. */
    private fun cycle(root: LinearLayout, c: JSONObject) = root.card(a.color(R.color.waiting_bg)) {
        val every = c.optLong("every"); val next = if (c.isNull("next")) 0 else c.optLong("next")
        val planned = c.optBoolean("scheduled")
        row("Your provider seems to reset the connection every ${hours(every)}",
            "The last ${c.optInt("count")} connections that ended by themselves lasted equally long. Last time ${time(c.optLong("last"))}" +
                (if (next > 0) ", next probably ${time(next)}" else "") + "." +
                if (planned) " A reconnect is scheduled, so it should stop soon." else " Reconnecting at night moves it to when nobody notices.",
            icon = R.drawable.ic_m_history)
        if (!planned && a.can("system")) buttons("Schedule a reconnect" to { Schedules.time(a, "wan_reconnect") })
    }

    private fun hours(s: Long) = ((s + 900) / 1800).let { h -> if (h % 2 == 0L) "${h / 2} hours" else "${h / 2}.5 hours" }

    private fun total(t: JSONObject?): String {
        val n = t?.optInt("count") ?: 0; val off = t?.optInt("off_count") ?: 0
        val net = if (n == 0) "No outages" else "$n outage${if (n == 1) "" else "s"}, ${length(t!!.optLong("seconds"))} without internet"
        return net + if (off > 0) "\nRouter off $off time${if (off == 1) "" else "s"}, ${length(t!!.optLong("off_seconds"))}" else ""
    }

    private fun share(d: JSONObject, all: List<JSONObject>) {
        // A power cut at home isn't the provider's fault: only their outages go in.
        val list = all.filter { it.optString("cause") != "off" }
        if (list.isEmpty()) { a.toast("Nothing to report: the router was only switched off"); return }
        val m = d.optJSONObject("month")
        val text = buildString {
            appendLine("Internet outages recorded by my router:")
            appendLine("Last 30 days: ${m?.optInt("count") ?: 0} outages, ${length(m?.optLong("seconds") ?: 0)} without internet.")
            appendLine()
            list.forEach { e -> appendLine("- ${span(e)} (${length(e.optLong("end") - e.optLong("start"))}): ${cause(e.optString("cause")).lowercase()}") }
            appendLine()
            appendLine("My router was switched on during all of these. Please check my line and the equipment it connects to.")
        }
        a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_SUBJECT, "Internet outages on my connection").putExtra(Intent.EXTRA_TEXT, text), "Share with ISP"))
    }

    companion object {
        private const val SHOWN = 50

        fun time(t: Long): String = SimpleDateFormat("d MMM HH:mm", Locale.getDefault()).format(Date(t * 1000))

        fun hm(t: Long): String = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(t * 1000))

        private fun sameDay(x: Long, y: Long) = SimpleDateFormat("yyyyMMdd", Locale.US).let { it.format(Date(x * 1000)) == it.format(Date(y * 1000)) }

        /** "3 Jan 14:10 to 14:52", with the date again when it ended on another day. */
        fun span(from: Long, to: Long) = "${time(from)} to ${if (sameDay(from, to)) hm(to) else time(to)}"
        private fun span(e: JSONObject) = span(e.optLong("start"), e.optLong("end"))

        fun length(s: Long): String = when {
            s < 60 -> "$s s"
            s < 3600 -> "${(s + 30) / 60} min"
            s < 86400 -> "${s / 3600} h ${s % 3600 / 60} min"
            else -> "${s / 86400} d ${s % 86400 / 3600} h"
        }

        fun cause(c: String) = when (c) {
            "line" -> "No connection to the provider"
            "internet" -> "Connected, but no internet"
            "off" -> "Router was off"
            else -> c
        }
    }
}

const val NEEDS_480 = "This needs Doorman 4.8.0 on the router: Router → Check for updates."
const val NEEDS_470 = "This needs Doorman 4.7.0 on the router: Router → Check for updates."
const val NEEDS_460 = "This needs Doorman 4.6.0 on the router: Router → Check for updates."
const val NEEDS_450 = "This needs Doorman 4.5.0 on the router: Router → Check for updates."
const val NEEDS_410 = "This needs Doorman 4.1.0 on the router: Router → Check for updates."
