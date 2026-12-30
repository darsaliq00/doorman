package com.msinfotech.doorman

import android.widget.LinearLayout
import com.google.android.material.datepicker.CalendarConstraints
import com.google.android.material.datepicker.DateValidatorPointForward
import com.google.android.material.datepicker.MaterialDatePicker
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone

const val NEEDS_4100 = "This needs Doorman 4.10.0 on the router: Router → Check for updates."

/** Router → Holiday mode: guest WiFi off, new devices blocked without asking, a report every morning. */
class HolidayPage(a: MainActivity) : SubPage(a) {
    override val title = "Holiday mode"
    private var data: JSONObject? = null
    private var until = 0L          // picked, but not on yet

    override suspend fun load() { data = a.api.get("holiday") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("on")) { root.card { row("Update the router for this", NEEDS_4100) }; return }
        val on = d.optBoolean("on"); val may = a.can("devices") && a.can("guest"); val end = if (on) d.optLong("until") else until
        if (on) root.card(a.color(R.color.waiting_bg)) {
            row("Holiday mode is on", "Since ${OutagesPage.time(d.optLong("since"))}, ${if (end > 0) "until ${day(end)}" else "until you turn it off"}", icon = R.drawable.ic_m_event)
        }
        root.sectionTitle("While it is on")
        root.card {
            row("Guest WiFi is off", "It comes back afterwards if it was on")
            row("New devices are blocked at once", "Without asking you. Devices the router already knows keep working")
            row("A short report every morning", if (d.optBoolean("report")) "Sent by the router, at 7 o'clock" else "First turn on \"Alerts sent by the router\", so that it can reach you",
                onClick = if (d.optBoolean("report") || !a.can("system")) null else ({ a.openSub(RouterAlertsPage(a)) }))
        }
        if (may) root.card {
            row("Last day", if (end > 0) day(end) else "Until I turn it off", icon = R.drawable.ic_m_today) { pick(end, on) }
            buttons((if (on) "Turn off" else "Turn on") to { set(!on, until) }, outlined = on)
        } else root.note("Turning it on needs the permissions for devices and for the guest WiFi.")
        val stopped = d.optJSONArray("stopped")?.objects().orEmpty()
        if (stopped.isNotEmpty()) {
            root.sectionTitle(if (on) "Blocked since then" else "Blocked in the last holiday")
            root.card {
                stopped.sortedByDescending { it.optLong("time") }.forEach { s ->
                    row(s.optString("name").ifEmpty { s.optString("mac") }, "${s.optString("mac")} · ${OutagesPage.time(s.optLong("time"))}", trailing = if (a.can("devices")) "Allow" else null,
                        onClick = a.may("devices") { a.confirm("Allow this device?", "${s.optString("name").ifEmpty { s.optString("mac") }} gets internet.", "Allow") {
                            a.act("Allowed") { a.api.approve(s.optString("mac")) } } })
                }
            }
        }
        root.note("Turn it off before you come home, or pick a last day: a phone that changed its MAC address looks new and would be blocked too. " +
            "Blocked devices stay blocked afterwards until you allow them.")
    }

    private fun set(on: Boolean, until: Long) = a.act(if (on) "Holiday mode is on. Have a good time!" else "Welcome home") {
        a.api.change("holiday_set", JSONObject().put("on", on).put("until", until)); this.until = 0
    }

    private fun pick(now: Long, on: Boolean) {
        val p = MaterialDatePicker.Builder.datePicker().setTitleText("Last day of the holiday")
            .setCalendarConstraints(CalendarConstraints.Builder().setValidator(DateValidatorPointForward.now()).build())
            .setSelection(if (now > 0) now * 1000 else MaterialDatePicker.todayInUtcMilliseconds() + 7 * 86400_000L).build()
        p.addOnPositiveButtonClickListener { utc ->
            // The picker answers in UTC: the end of that day here, on the clock of this phone.
            val u = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply { timeInMillis = utc }
            val c = Calendar.getInstance().apply { set(u[Calendar.YEAR], u[Calendar.MONTH], u[Calendar.DAY_OF_MONTH], 23, 59, 0) }
            take(c.timeInMillis / 1000, on)
        }
        p.addOnNegativeButtonClickListener { if (now > 0) take(0, on) }
        if (now > 0) MaterialAlertDialogBuilder(a).setTitle("Last day").setItems(arrayOf("Pick another day", "Until I turn it off")) { _, i ->
            if (i == 0) p.show(a.supportFragmentManager, "holiday") else take(0, on)
        }.show() else p.show(a.supportFragmentManager, "holiday")
    }

    private fun take(t: Long, on: Boolean) { until = t; if (on) set(true, t) else a.redraw() }

    companion object {
        fun day(t: Long): String = SimpleDateFormat("EEE d MMM", Locale.getDefault()).format(Date(t * 1000))
        fun summary(h: JSONObject?) = if (h?.optBoolean("on") != true) "Guests off, new devices blocked, daily report"
            else if (h.optLong("until") > 0) "On until ${day(h.optLong("until"))}" else "On"
    }
}

/** Router → Network guard: odd uploads from cameras and smart devices, and a second router that hands out addresses. */
class GuardPage(a: MainActivity, private val devices: DevicesPage) : SubPage(a) {
    override val title = "Network guard"
    private var data: JSONObject? = null

    override suspend fun load() { devices.load(); data = a.api.get("watch") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        val odd = d.optJSONObject("odd"); val dhcp = d.optJSONObject("dhcp")
        if (odd == null || dhcp == null) { root.card { row("Update the router for this", NEEDS_4100) }; return }
        uploads(root, odd)
        second(root, dhcp)
    }

    private fun uploads(root: LinearLayout, o: JSONObject) {
        root.sectionTitle("Strange uploads")
        val on = o.optBoolean("on"); val macs = o.optJSONArray("macs")?.strings().orEmpty(); val may = a.can("devices")
        if (!o.optBoolean("can")) {
            root.card { row("Not possible here", if (o.optBoolean("small")) "This router has too little memory to count data (small-router mode)." else "Tap the data tile on Home to install nlbwmon, which counts data.") }
            return
        }
        root.card {
            if (!may) row("Watch cameras and smart devices", if (on) "On" else "Off")
            else switchRow("Watch cameras and smart devices", "An alert when one uploads far more than it ever does", on) { v ->
                if (!v) a.act("Off") { a.api.post("odd_set", JSONObject().put("on", false)) }
                else if (macs.isNotEmpty()) save(macs, true)
                else choose(smart().map { it.mac }) { save(it, true) }
            }
            if (on || macs.isNotEmpty()) row("Watched devices", "${macs.size} picked", icon = R.drawable.ic_dev_camera, onClick = a.may("devices") { choose(macs) { save(it, on) } })
        }
        val state = o.optJSONObject("devices"); val need = o.optInt("need", 3)
        if (on && macs.isNotEmpty()) root.card {
            macs.forEach { m ->
                val s = state?.optJSONObject(m); val dev = devices.find(m); val days = s?.optInt("days") ?: 0
                row(dev?.label ?: m, if (s == null) "No numbers yet" else "Uploaded today: ${formatBytes(s.optLong("today"))}\n" +
                    if (days < need) "Still learning: $days of $need days" else "Biggest day in two weeks: ${formatBytes(s.optLong("usual"))}",
                    trailing = if (s?.optBoolean("odd") == true) "Strange" else null, icon = dev?.let { devices.iconFor(it) } ?: R.drawable.ic_dev_other,
                    onClick = if (dev == null) null else ({ a.openSub(DataPage(a, m, devices)) }))
            }
        }
        root.note("Strange means three times its biggest day of the last two weeks, and at least 50 MB. It can be wrong, for example after a camera got a new recording setting. " +
            "Phones and computers upload a lot now and then (photos, backups), so leave them out.")
    }

    private fun smart() = devices.known.filter { it.state == "approved" && DeviceTypes.of(a, it).kind in listOf(DeviceTypes.Kind.CAMERA, DeviceTypes.Kind.IOT, DeviceTypes.Kind.SPEAKER, DeviceTypes.Kind.PRINTER, DeviceTypes.Kind.TV) }

    private fun save(macs: List<String>, on: Boolean) = a.act(if (on) "Watching ${macs.size} device${if (macs.size == 1) "" else "s"}" else "Saved") {
        a.api.post("odd_set", JSONObject().put("on", on && macs.isNotEmpty()).put("macs", JSONArray(macs)))
    }

    private fun choose(now: List<String>, done: (List<String>) -> Unit) {
        val list = devices.known.filter { it.state == "approved" }.sortedWith(compareBy({ it.mac !in now }, { it.label.lowercase() }))
        if (list.isEmpty()) { a.toast("No devices yet"); return }
        val picked = now.toMutableSet()
        MaterialAlertDialogBuilder(a).setTitle("Which devices?")
            .setMultiChoiceItems(list.map { it.label }.toTypedArray(), list.map { it.mac in picked }.toBooleanArray()) { _, i, v -> if (v) picked += list[i].mac else picked -= list[i].mac }
            .setPositiveButton("Save") { _, _ -> done(picked.toList()) }
            .setNegativeButton("Cancel") { _, _ -> a.redraw() }.setOnCancelListener { a.redraw() }.show()
    }

    private fun second(root: LinearLayout, d: JSONObject) {
        root.sectionTitle("A second router")
        val may = a.can("devices"); val found = d.optJSONArray("found")?.objects().orEmpty()
        if (!d.optBoolean("can")) {
            root.card { row("Not checked here", if (d.optString("why") == "package") "The router needs the small package ucode-mod-socket. You can install it from the Store." else "Another router gives devices their addresses, so this one can't tell which is right.") }
            return
        }
        found.filter { !it.optBoolean("ok") }.forEach { f ->
            root.card(a.color(R.color.blocked_bg)) {
                row("${f.optString("name").ifEmpty { f.optString("ip") }} hands out addresses", "${f.optString("ip")} · ${f.optString("mac")}" + (if (f.isNull("port")) "" else "\nOn ${f.optString("port")}") +
                    "\nDevices that join may get no internet. Unplug it, or put its cable in a LAN port and turn off its DHCP server.", icon = R.drawable.ic_router)
                if (may) buttons("This is meant to be there" to { ok(f, true) }, outlined = true)
            }
        }
        root.card {
            if (!may) row("Look for a second router", if (d.optBoolean("on")) "On" else "Off")
            else switchRow("Look for a second router", "One that hands out addresses too, plugged in the wrong way round", d.optBoolean("on")) { v ->
                a.act(if (v) "Looking every 15 minutes" else "Off") { a.api.post("dhcp_watch_set", JSONObject().put("on", v)) }
            }
            if (!d.isNull("error")) row("The last look didn't work", d.optString("error"))
            else if (d.optLong("time") > 0 && found.none { !it.optBoolean("ok") }) row("All good", "Only this router answers. Looked ${ago(d.optLong("time"))}", icon = R.drawable.ic_m_check_circle)
            found.filter { it.optBoolean("ok") }.forEach { f -> row(f.optString("name").ifEmpty { f.optString("ip") }, "Allowed to hand out addresses", trailing = if (may) "Undo" else null, onClick = a.may("devices") { ok(f, false) }) }
            if (may) buttons("Look now" to { a.toast("Looking…"); a.act { a.api.post("dhcp_look") } }, outlined = true)
        }
    }

    private fun ok(f: JSONObject, v: Boolean) = a.act("Saved") { a.api.post("dhcp_watch_set", JSONObject().put("mac", f.optString("mac")).put("ok", v)) }

    companion object {
        fun summary(w: JSONObject?) = when {
            w == null -> "Strange uploads, a second router"
            w.optInt("second") > 0 -> "A second router hands out addresses"
            else -> listOfNotNull(if (w.optBoolean("odd")) "uploads" else null, if (w.optBoolean("dhcp")) "second router" else null).let { if (it.isEmpty()) "Off" else "Watching: " + it.joinToString(", ") }
        }
    }
}

/** Router → Programs: what runs on the router, and start, stop or restart it. */
class ProgramsPage(a: MainActivity) : SubPage(a) {
    override val title = "Programs"
    private var data: JSONObject? = null
    private var busy = false

    override suspend fun load() { data = a.api.get("services") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("services")) { root.card { row("Update the router for this", NEEDS_4100) }; return }
        val all = d.optJSONArray("services")?.objects().orEmpty(); val (needed, own) = all.partition { it.optBoolean("needed") }
        root.sectionTitle("Extra programs")
        root.card { if (own.isEmpty()) row("None"); own.forEach { item(it) } }
        root.sectionTitle("Needed by the router")
        root.card { needed.forEach { item(it) } }
        root.note("OpenWrt calls these services. What the router needs can only be restarted here.")
    }

    private fun state(s: JSONObject) = when { s.isNull("running") -> if (s.optBoolean("start")) "Starts with the router" else "Off"; s.optBoolean("running") -> "Running"; else -> "Stopped" }

    private fun LinearLayout.item(s: JSONObject) = row(s.optString("title"), if (s.isNull("text")) null else s.optString("text"), trailing = state(s),
        icon = if (s.optBoolean("running")) R.drawable.ic_m_check_circle else R.drawable.ic_m_settings) { menu(s) }

    private fun menu(s: JSONObject) {
        val runs = s.optBoolean("running"); val start = s.optBoolean("start"); val unknown = s.isNull("running")
        val can = buildList {
            if (!s.optBoolean("needed")) { if (runs || unknown) add("Stop" to "stop"); if (!runs) add("Start" to "start") }
            add("Restart" to "restart")
            if (!s.optBoolean("needed")) add(if (start) "Don't start with the router" to "disable" else "Start with the router" to "enable")
        }
        MaterialAlertDialogBuilder(a).setTitle(s.optString("title"))
            .setTiles(can.map { it.first }.toTypedArray()) { _, i -> ask(s, can[i].first, can[i].second) }
            .setNegativeButton("Close", null).show()
    }

    private fun ask(s: JSONObject, label: String, what: String) {
        val id = s.optString("id")
        val why = when {
            what == "restart" && id == "network" -> "Internet and WiFi are gone for about half a minute, for everyone."
            what == "restart" && id == "wpad" -> "Everyone loses the WiFi for a moment."
            what in listOf("stop", "disable") && !s.isNull("warn") -> s.optString("warn")
            what == "stop" -> if (s.optBoolean("start")) "It comes back when the router restarts, unless you also turn that off." else "What it does stops right away."
            else -> null
        }
        if (why == null) go(id, what) else a.confirm("$label: ${s.optString("title")}?", why, label) { go(id, what) }
    }

    private fun go(id: String, what: String) {
        if (busy) return
        busy = true
        a.toast("One moment…")
        a.act { try { a.api.post("service_act", JSONObject().put("id", id).put("action", what)); a.toast("Done") } finally { busy = false } }
    }
}
