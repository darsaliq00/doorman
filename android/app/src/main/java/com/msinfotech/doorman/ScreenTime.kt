package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.timepicker.MaterialTimePicker
import com.google.android.material.timepicker.TimeFormat
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Locale

/** Daily internet time and app limits of a family profile, its filters and alerts. */
object ScreenTime {
    /** 95 -> "1 h 35 min". */
    fun text(m: Int) = listOfNotNull((m / 60).takeIf { it > 0 }?.let { "$it h" }, (m % 60).takeIf { it > 0 || m == 0 }?.let { "$it min" }).joinToString(" ")

    /** The rows in a profile's card. Without [change] they only show. */
    fun rows(a: MainActivity, box: LinearLayout, p: JSONObject, apps: JSONObject, change: Boolean) {
        val id = p.optString("id"); val name = p.optString("name")
        val t = p.optJSONObject("time") ?: return           // needs Doorman 4.5.0 on the router
        fun set(done: String, key: String, value: Any) = a.act(done) {
            a.api.post("family_set", JSONObject().put("id", id).put("set", JSONObject().put(key, value)))
        }
        if (a.can("sites")) box.row("Timeline", if (p.optBoolean("timeline")) "Which site or app, when, and how much" else "Off. Shows which site or app was used when") {
            a.openSub(TimelinePage(a, name, null, id))
        }
        if (!change) { box.row("Time limits", limits(p)); return }
        box.row("Time limits", limits(p)) { edit(a, name, t, apps) { set("Saved", "time", it) } }
        box.switchRow("Safe search", "Google, Bing and YouTube leave out adult results", p.optBoolean("safe")) { on ->
            set(if (on) "Safe search is on" else "Safe search is off", "safe", on)
        }
        box.switchRow("Block adult sites", "Asks Cloudflare's family DNS (1.1.1.3) for the names. Ad blocking on the router doesn't work on these devices then", p.optBoolean("adult")) { on ->
            set(if (on) "Adult sites are blocked" else "Adult sites aren't blocked", "adult", on)
        }
        val from = t.optString("from"); val to = t.optString("to")
        box.switchRow("Alerts for $name", "A new app, internet between $from and $to, or a likely VPN. Adds $name to the weekly report", t.optBoolean("watch")) { on ->
            if (!on) set("Alerts are off", "watch", JSONObject().put("on", false))
            else set("Alerts are on", "watch", JSONObject().put("on", true).put("from", from).put("to", to))
        }
        if (t.optBoolean("watch")) box.row("Late hours", "Alert when $name is online from $from to $to") {
            hour(a, "Late from", from) { f -> hour(a, "Until", to) { u -> set("Saved", "watch", JSONObject().put("on", true).put("from", f).put("to", u)) } }
        }
    }

    private fun hour(a: MainActivity, title: String, hm: String, then: (String) -> Unit) {
        val (h, m) = hm.split(":").map { it.toInt() }
        MaterialTimePicker.Builder().setTimeFormat(TimeFormat.CLOCK_24H).setHour(h).setMinute(m).setTitleText(title).build().apply {
            addOnPositiveButtonClickListener { then("%02d:%02d".format(Locale.US, hour, minute)) }
            show(a.supportFragmentManager, title)
        }
    }

    /** "50 min of 3 h today", then a line for each app. */
    private fun limits(p: JSONObject): String {
        val t = p.optJSONObject("time") ?: return ""
        fun line(what: String, max: Int, o: JSONObject) = what + (if (o.has("used")) "${text(o.optInt("used"))} of " else "") + text(max) + if (o.has("used")) " today" else " a day"
        val list = buildList {
            t.optInt("minutes").takeIf { it > 0 }?.let { add(line("Internet: ", it, p)) }
            t.optJSONArray("apps")?.objects().orEmpty().forEach { add(line("${it.optString("title")}: ", it.optInt("minutes"), it)) }
        }
        return list.joinToString("\n").ifEmpty { "No limits" }
    }

    private val STEPS = intArrayOf(15, 30, 45, 60, 90, 120, 180, 240, 300, 360)

    /** Pick how long; 0 is "no limit". */
    private fun pick(a: MainActivity, title: String, now: Int, back: () -> Unit, save: (Int) -> Unit) {
        val labels = listOf("No limit") + STEPS.map { text(it) + " a day" } + "Other…"
        MaterialAlertDialogBuilder(a).setTitle(title)
            .setSingleChoiceItems(labels.toTypedArray(), if (now == 0) 0 else STEPS.indexOf(now).let { if (it < 0) labels.size - 1 else it + 1 }) { d, i ->
                d.dismiss()
                if (i < labels.size - 1) { save(if (i == 0) 0 else STEPS[i - 1]); return@setSingleChoiceItems }
                a.formDialog(title, listOf(Triple("Minutes a day", if (now > 0) "$now" else "", NUMBER))) { (m) ->
                    val n = m.toIntOrNull() ?: 0
                    if (n in 1..1439) save(n) else { a.toast("1 to 1439 minutes"); back() }
                }
            }.setNegativeButton("Cancel") { _, _ -> back() }.setOnCancelListener { back() }.show()
    }

    private fun edit(a: MainActivity, name: String, t: JSONObject, apps: JSONObject, save: (JSONObject) -> Unit) {
        var total = t.optInt("minutes")
        val own = LinkedHashMap<String, Int>()
        val titles = HashMap<String, String>()
        t.optJSONArray("apps")?.objects().orEmpty().forEach { own[it.optString("what")] = it.optInt("minutes"); titles[it.optString("what")] = it.optString("title") }
        fun title(what: String) = titles[what] ?: apps.optString(what, what)
        fun show() {
            val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
            lateinit var dialog: androidx.appcompat.app.AlertDialog
            fun one(what: String) = pick(a, title(what), own[what] ?: 0, { show() }) { n -> if (n == 0) own -= what else own[what] = n; show() }
            box.row("Internet, all devices together", if (total == 0) "No limit" else "${text(total)} a day, then paused until midnight") {
                dialog.dismiss(); pick(a, "Internet for $name", total, { show() }) { total = it; show() }
            }
            (apps.keys().asSequence().toList() + own.keys.filter { !apps.has(it) }).forEach { what ->
                box.row(title(what), own[what]?.let { "${text(it)} a day, then blocked until midnight" } ?: "No limit") { dialog.dismiss(); one(what) }
            }
            box.note("Only minutes with real traffic count, so this is an estimate. Extra time lifts all limits. Mobile data and VPN apps aren't counted. " +
                "Looking up names can stop for a second when you save.")
            dialog = MaterialAlertDialogBuilder(a).setTitle("Time limits for $name").setView(ScrollView(a).apply { addView(box) })
                .setPositiveButton("Save") { _, _ ->
                    val list = JSONArray(); own.forEach { (k, v) -> list.put(JSONObject().put("what", k).put("minutes", v)) }
                    save(JSONObject().put("minutes", total).put("apps", list))
                }
                .setNeutralButton("Add site") { _, _ ->
                    a.formDialog("Limit a site", listOf(Triple("Site, for example netflix.com", "", IP)), ok = "Next") { (s) ->
                        val site = s.trim().lowercase().substringAfter("://").substringBefore('/').removePrefix("www.").trimEnd('.')
                        if (!Regex("([a-z0-9_-]+\\.)+[a-z0-9-]*[a-z][a-z0-9-]*").matches(site)) { a.toast("Not a site: $s"); show() } else one(site)
                    }
                }
                .setNegativeButton("Cancel", null).show()
        }
        show()
    }

    /** One child in the weekly report. */
    fun week(c: JSONObject): String {
        val now = c.optInt("minutes")
        val diff = if (c.isNull("before")) null else now - c.optInt("before")
        val apps = c.optJSONArray("apps")?.objects().orEmpty().take(3)
        return listOfNotNull(text(now) + " online",
            diff?.let { if (it == 0) "same as the week before" else "${text(kotlin.math.abs(it))} ${if (it > 0) "more" else "less"} than the week before" },
            if (c.isNull("busiest")) null else "busiest around %02d:00".format(Locale.US, c.optInt("busiest")),
            apps.takeIf { it.isNotEmpty() }?.joinToString { "${it.optString("name")} ${text(it.optInt("minutes"))}" }).joinToString("; ")
    }
}

/** When a device, or all devices of a family profile, used which site or app. */
class TimelinePage(a: MainActivity, private val who: String, private val mac: String?, private val profile: String?) : SubPage(a) {
    override val title = "Timeline"
    private var data: JSONObject? = null
    private var names: Map<String, String> = emptyMap()
    private var day: String? = null
    private var only: String? = null
    private var shown = STEP

    override suspend fun load() {
        val q = (if (mac != null) "mac=$mac" else "id=$profile") + (day?.let { "&day=$it" } ?: "")
        data = a.api.get("timeline", q)
        names = a.api.list().devices.associate { it.mac to it.label }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (d.has("error")) {
            root.card { if (d.optString("error") == "unknown action") row("Update the router for the timeline", NEEDS_450) else row("No timeline", d.optString("error").replaceFirstChar { it.uppercase() }) }
            return
        }
        val items = d.optJSONArray("items")?.objects().orEmpty()
        val days = d.optJSONArray("days")?.strings().orEmpty()
        val on = d.optBoolean("on")
        if (!on && items.isEmpty() && days.isEmpty()) { off(root, d); return }

        root.card {
            row("Day", label(d.optString("day"), d.optString("today")), icon = R.drawable.ic_m_today) { pickDay(d, days) }
            row("Site or app", only ?: "All", icon = R.drawable.ic_m_data_usage) { pickSite(items) }
        }
        val list = items.filter { only == null || it.optString("site") == only }
        root.sectionTitle(who + if (list.isEmpty()) "" else ", ${formatBytes(list.sumOf { it.optLong("down") + it.optLong("up") })}")
        root.card {
            if (list.isEmpty()) note(if (d.optString("day") == d.optString("today")) "Nothing yet. An entry appears about a minute after a site or app is used." else "Nothing on this day.")
                .setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(12))
            list.take(shown).forEach { o ->
                val s = o.optLong("start"); val e = o.optLong("end")
                row(o.optString("site"), "${OutagesPage.hm(s)} to ${OutagesPage.hm(e)}, ${ScreenTime.text(((e - s) / 60).toInt())}" +
                    if (mac == null) "\n${names[o.optString("mac")] ?: o.optString("mac")}" else "", trailing = formatBytes(o.optLong("down") + o.optLong("up")))
            }
            if (list.size > shown) buttons("Show more" to { shown += STEP; a.redraw() }, outlined = true)
        }
        root.card {
            note("Times are approximate. Apps also load things by themselves, so an entry doesn't prove that somebody was using the device. " +
                "\"Other\" is traffic the router can't name, for example with Private DNS or a VPN. Kept for 7 days, and gone after the router restarts.")
                .setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(10))
            if (!d.optBoolean("all")) buttons("Turn on" to { turnOn() })
            if (on) buttons("Turn off and delete" to {
                a.confirm("Turn off the timeline?", "The router stops noting when $who uses sites, and deletes what it has.", "Turn off") { set(false) }
            }, outlined = true)
        }
    }

    private fun off(root: LinearLayout, d: JSONObject) = root.card {
        note("See which site or app $who used, when, and how much data. Off until you turn it on.").setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(8))
        if (d.optBoolean("small")) note("This router has too little memory for it (small-router mode).")
        else buttons("Turn on" to { turnOn() })
    }

    private fun turnOn() = a.confirm("Turn on the timeline for $who?",
        "The router notes the name of each site or app, from when to when, and how much data. Not the pages, videos, searches or messages.\n\n" +
            "• Only the owner sees it, and people the owner allows to.\n" +
            "• It stays on the router for 7 days and is gone after a restart.\n" +
            "• Tell the person who uses the device. For another adult, ask first: in many places you have to.\n\n" +
            "Looking up names stops for about a second while it turns on.", "Turn on") { set(true) }

    private fun set(on: Boolean) = a.act(if (on) "Timeline is on" else "Timeline is off") {
        a.api.post("timeline_set", JSONObject().put("mac", mac).put("id", profile).put("on", on))
        day = null; only = null
    }

    private fun label(day: String, today: String): String = try {
        val f = SimpleDateFormat("yyyy-MM-dd", Locale.US)
        val t = f.parse(day)!!
        when (Math.round((f.parse(today)!!.time - t.time) / 86400000.0).toInt()) {
            0 -> "Today"; 1 -> "Yesterday"; else -> SimpleDateFormat("EEEE, d MMMM", Locale.getDefault()).format(t)
        }
    } catch (e: Exception) { day }

    private fun pickDay(d: JSONObject, days: List<String>) {
        val today = d.optString("today"); val all = (listOf(today) + days).distinct()
        MaterialAlertDialogBuilder(a).setTitle("Day")
            .setSingleChoiceItems(all.map { label(it, today) }.toTypedArray(), all.indexOf(d.optString("day"))) { dlg, i ->
                dlg.dismiss(); day = all[i]; only = null; shown = STEP; a.act { }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun pickSite(items: List<JSONObject>) {
        val sums = items.groupBy { it.optString("site") }.mapValues { (_, l) -> l.sumOf { it.optLong("down") + it.optLong("up") } }.toList().sortedByDescending { it.second }
        val all = listOf<String?>(null) + sums.map { it.first }
        MaterialAlertDialogBuilder(a).setTitle("Site or app")
            .setSingleChoiceItems((listOf("All") + sums.map { "${it.first}, ${formatBytes(it.second)}" }).toTypedArray(), all.indexOf(only)) { dlg, i ->
                dlg.dismiss(); only = all[i]; shown = STEP; a.redraw()
            }.setNegativeButton("Cancel", null).show()
    }

    private companion object { const val STEP = 60 }
}
