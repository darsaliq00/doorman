package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.timepicker.MaterialTimePicker
import com.google.android.material.timepicker.TimeFormat
import org.json.JSONArray
import org.json.JSONObject

/** Devices → Family: a child's devices as one group, paused, scheduled and limited together. */
class FamilyPage(a: MainActivity) : SubPage(a) {
    override val title = "Family"
    private var data: JSONObject? = null
    private var devices: List<Device> = emptyList()
    private var offloading = false

    override suspend fun load() {
        data = a.api.get("family")
        a.api.list().let { devices = it.devices; offloading = it.offloading }
    }

    private var ticks = 0
    /** Requests and the end of extra time show up while the page is open. */
    override suspend fun tick(): Boolean {
        if (++ticks % 4 != 0) return false
        val d = try { a.api.get("family") } catch (e: Exception) { return false }
        return (d.toString() != data?.toString()).also { data = d }
    }

    private fun nameOf(mac: String) = devices.firstOrNull { it.mac == mac }?.label ?: mac

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (d.has("error")) { root.card { row("Update the router for family profiles", NEEDS_410) }; return }
        val change = a.can("limits")

        d.optJSONArray("requests")?.objects().orEmpty().forEach { r ->
            val mac = r.optString("mac")
            root.card(a.color(R.color.waiting_bg)) {
                row("${nameOf(mac)} asks for ${Family.minutes(r.optInt("minutes"))} more", "Since ${OutagesPage.hm(r.optLong("time"))}")
                if (change) buttons("Allow" to { answer(mac, true) }, "No" to { answer(mac, false) })
            }
        }

        val list = d.optJSONArray("profiles")?.objects().orEmpty()
        if (list.isEmpty()) root.card {
            note("A profile groups one child's devices, so you can pause or schedule them together, block sites on them, and give extra time.")
                .setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(10))
        }
        list.forEach { profile(root, it, change) }
        if (change) root.buttons("Add profile" to { add() })

        root.sectionTitle("Asking for more time")
        root.card {
            val sub = "A paused device that opens a web page sees a button to ask you. You get a notification with Allow and No"
            if (change) switchRow("Ask for more time", sub, d.optBoolean("ask")) { on ->
                a.act(if (on) "Children can ask for more time" else "Asking is off") { a.api.post("ask_set", JSONObject().put("on", on)) }
            } else row("Ask for more time", if (d.optBoolean("ask")) "On" else "Off")
            note("Phones show the page by themselves when they join the WiFi. Most sites use https, which can't be replaced by this page: " +
                "there the page just doesn't load. Opening neverssl.com always shows it.")
        }
    }

    private fun profile(root: LinearLayout, p: JSONObject, change: Boolean) {
        val id = p.optString("id"); val name = p.optString("name")
        val macs = p.optJSONArray("macs")?.strings().orEmpty()
        val sched = Family.schedule(p.optJSONObject("schedule"))
        val until = p.optLong("bonus_until"); val paused = p.optBoolean("paused_now")
        val state = when {
            until > 0 -> "Extra time until ${OutagesPage.hm(until)}"
            p.optBoolean("paused") -> if (p.optLong("pause_until") > 0) "Paused until ${OutagesPage.hm(p.optLong("pause_until"))}" else "Paused"
            p.optJSONObject("over")?.optBoolean("time") == true -> "Paused until midnight, today's time is used up"
            paused -> "Paused by the schedule"
            p.optLong("homework_until") > 0 -> "Homework until ${OutagesPage.hm(p.optLong("homework_until"))}: no games, videos or social media"
            else -> "Internet on"
        }
        fun set(done: String, key: String, value: Any) = a.act(done) {
            a.api.post("family_set", JSONObject().put("id", id).put("set", JSONObject().put(key, value)))
        }
        root.sectionTitle(name)
        root.card {
            row("$name, ${macs.size} device${if (macs.size == 1) "" else "s"}", state +
                (if (macs.isEmpty()) "" else "\n" + macs.joinToString { nameOf(it) }), icon = R.drawable.ic_m_group)
            if (!change) { ScreenTime.rows(a, this, p, data?.optJSONObject("apps") ?: JSONObject(), false); return@card }
            if (p.optBoolean("paused")) buttons("Resume" to { set("$name can use the internet", "paused", false) })
            else buttons("Pause" to { set("$name is paused", "paused", true) })
            if (paused) buttons("+30 min" to { Family.bonus(a, id = id, minutes = 30) }, "+1 hour" to { Family.bonus(a, id = id, minutes = 60) }, outlined = true)
            else if (p.optJSONObject("over")?.optJSONArray("apps")?.length() ?: 0 > 0) buttons("+30 min for everything" to { Family.bonus(a, id = id, minutes = 30) }, outlined = true)
            else if (until > 0) buttons("End extra time" to { Family.bonus(a, id = id, minutes = 0) }, outlined = true)
            if (p.has("homework_until")) {
                val busy = p.optLong("homework_until") > 0; val tube = p.optBoolean("homework_youtube")
                row("Homework mode", if (busy) "On until ${OutagesPage.hm(p.optLong("homework_until"))}. Tap to end or change it" else "Blocks games, videos and social media for a while. School sites stay on") {
                    Family.homework(a, name, busy, tube) { done, h -> set(done, "homework", h) }
                }
            }
            row("Schedule", sched?.let { "Off ${it.from} to ${it.to}, ${Family.days(it.days)}" } ?: "No set times") {
                Family.pickSchedule(a, name, sched) { s -> set(if (s == null) "Schedule removed" else "Schedule saved", "schedule", s?.let { Family.json(it) } ?: JSONObject.NULL) }
            }
            if (p.has("speed")) {
                val cap = SpeedCap.of(p.optJSONObject("speed"))
                row("Speed limit", cap?.let { SpeedLimit.text(it) + ", shared by its devices" } ?: "No limit") {
                    SpeedLimit.edit(a, name, cap, offloading, shared = true) { s ->
                        a.api.post("family_set", JSONObject().put("id", id).put("set", JSONObject().put("speed", s)))
                    }
                }
            }
            row("Blocked sites", Family.blockText(p.optJSONObject("blocks"), data?.optJSONObject("apps"))) {
                Family.editBlocks(a, name, p.optJSONObject("blocks"), data?.optJSONObject("apps") ?: JSONObject()) { set("Saved", "blocks", it) }
            }
            ScreenTime.rows(a, this, p, data?.optJSONObject("apps") ?: JSONObject(), true)
            row("Devices", "Choose which devices belong to $name") { pickDevices("Devices of $name", id, macs.toSet()) { set("Saved", "macs", JSONArray(it)) } }
            row("Edit profile", "Rename or remove it") { edit(id, name) }
        }
    }

    private fun answer(mac: String, ok: Boolean) =
        a.act(if (ok) "Allowed" else "Refused") { a.api.post("ask_answer", JSONObject().put("mac", mac).put("ok", ok)) }

    private fun add() = a.formDialog("Add profile", listOf(Triple("Name, for example Sara", "", TEXT)), ok = "Next") { (name) ->
        if (name.isBlank()) { a.toast("Give a name"); return@formDialog }
        pickDevices("Devices of $name", "", emptySet()) { macs ->
            a.act("$name added") { a.api.post("family_add", JSONObject().put("name", name).put("macs", JSONArray(macs))) }
        }
    }

    private fun edit(id: String, name: String) {
        MaterialAlertDialogBuilder(a).setTitle(name).setTiles(arrayOf("Rename", "Remove profile\nIts devices stay, without the pause, schedule and blocks of the profile")) { _, i ->
            if (i == 0) a.formDialog("Rename profile", listOf(Triple("Name", name, TEXT))) { (n) ->
                a.act("Renamed") { a.api.post("family_set", JSONObject().put("id", id).put("set", JSONObject().put("name", n))) }
            } else a.confirm("Remove $name?", "Its devices get their internet back, unless they are paused by themselves.", "Remove") {
                a.act("Removed") { a.api.post("family_del", JSONObject().put("id", id)) }
            }
        }.setNegativeButton("Cancel", null).show()
    }

    private fun pickDevices(title: String, id: String, now: Set<String>, save: (List<String>) -> Unit) {
        val devs = devices.filter { it.state != "blocked" }.sortedWith(compareBy({ it.mac !in now }, { !it.online }, { it.label.lowercase() }))
        if (devs.isEmpty()) { a.toast("No devices yet"); return }
        val checked = devs.map { it.mac in now }.toBooleanArray()
        val labels = devs.map { d -> d.label + (d.profileName?.takeIf { d.profile != id }?.let { " (now with $it)" } ?: "") }.toTypedArray()
        MaterialAlertDialogBuilder(a).setTitle(title)
            .setMultiChoiceItems(labels, checked) { _, i, on -> checked[i] = on }
            .setPositiveButton("Save") { _, _ -> save(devs.filterIndexed { i, _ -> checked[i] }.map { it.mac }) }
            .setNegativeButton("Cancel", null).show()
    }
}

/** What family profiles and single devices share: extra time, schedules, blocked sites. */
object Family {
    private val DAYS = arrayOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

    fun days(s: String) = if (s.length == 7) "every day" else s.map { DAYS[it - '1'] }.joinToString(", ")
    fun minutes(m: Int) = if (m == 60) "1 hour" else "$m minutes"

    fun schedule(o: JSONObject?) = o?.let { Schedule(it.optString("from"), it.optString("to"), it.optString("days", "1234567")) }
    fun json(s: Schedule): JSONObject = JSONObject().put("from", s.from).put("to", s.to).put("days", s.days)

    /** Internet for so long although paused; 0 ends it. */
    fun bonus(a: MainActivity, mac: String? = null, id: String? = null, minutes: Int) =
        a.act(if (minutes == 0) "Extra time ended" else "${minutes(minutes)} more, then the pause returns") {
            a.api.post("bonus", JSONObject().put("mac", mac).put("id", id).put("minutes", minutes))
        }

    /** Start, change or end homework mode. [save] gets the message to show and what to send. */
    fun homework(a: MainActivity, who: String, busy: Boolean, tube: Boolean, save: (String, JSONObject) -> Unit) {
        val now = java.util.Calendar.getInstance()
        val midnight = 24 * 60 - now.get(java.util.Calendar.HOUR_OF_DAY) * 60 - now.get(java.util.Calendar.MINUTE)
        val times = listOf("1 hour" to 60, "2 hours" to 120, "3 hours" to 180, "Until midnight" to midnight)
        val rows = times.map { it.first } + (if (busy) listOf("End homework mode") else emptyList()) +
            (if (tube) "Block YouTube too\nIt's allowed during homework now" else "Allow YouTube during homework\nFor lessons on YouTube. It's blocked now")
        MaterialAlertDialogBuilder(a).setTitle("Homework for $who").setTiles(rows.toTypedArray()) { _, i ->
            when {
                i < times.size -> save("Homework mode is on", JSONObject().put("minutes", times[i].second))
                i == rows.size - 1 -> save(if (tube) "YouTube is blocked during homework" else "YouTube is allowed during homework", JSONObject().put("youtube", !tube))
                else -> save("Homework mode has ended", JSONObject().put("minutes", 0))
            }
        }.setNegativeButton("Cancel", null).show()
    }

    /** Pick two times of the day, then the days. */
    fun pickTimes(a: MainActivity, first: String, second: String, cur: Schedule, save: (Schedule) -> Unit) {
        fun pick(title: String, hm: String, then: (String) -> Unit) {
            val (h, m) = hm.split(":").map { it.toInt() }
            MaterialTimePicker.Builder().setTimeFormat(TimeFormat.CLOCK_24H).setHour(h).setMinute(m).setTitleText(title)
                .build().apply {
                    addOnPositiveButtonClickListener { then("%02d:%02d".format(java.util.Locale.US, hour, minute)) }
                    show(a.supportFragmentManager, title)
                }
        }
        pick(first, cur.from) { from ->
            pick(second, cur.to) { to ->
                val checked = BooleanArray(7) { cur.days.contains("${it + 1}") }
                MaterialAlertDialogBuilder(a).setTitle("On these days")
                    .setMultiChoiceItems(DAYS, checked) { _, i, on -> checked[i] = on }
                    .setPositiveButton("Save") { _, _ ->
                        save(Schedule(from, to, (1..7).filter { checked[it - 1] }.joinToString("").ifEmpty { "1234567" }))
                    }.setNegativeButton("Cancel", null).show()
            }
        }
    }

    /** Pick "off from", "back at" and the days. [save] gets null to remove the schedule. */
    fun pickSchedule(a: MainActivity, who: String, now: Schedule?, save: (Schedule?) -> Unit) {
        val cur = now ?: Schedule("23:00", "07:00", "1234567")
        MaterialAlertDialogBuilder(a)
            .setTitle("Bedtime for $who")
            .setMessage(if (now != null) "No internet ${cur.from}–${cur.to} (${days(cur.days)})." else "Turn the internet off every night.")
            .setPositiveButton("Set times") { _, _ ->
                pickTimes(a, "Internet off from", "Internet back at", cur, save)
            }
            .apply { if (now != null) setNeutralButton("Remove") { _, _ -> save(null) } }
            .setNegativeButton("Cancel", null)
            .show()
    }

    /** "YouTube, Games and 2 sites", or that nothing is blocked. */
    fun blockText(b: JSONObject?, apps: JSONObject?): String {
        val names = b?.optJSONArray("apps")?.strings().orEmpty().map { apps?.optString(it, it) ?: it.replaceFirstChar { c -> c.uppercase() } }
        val n = b?.optJSONArray("sites")?.length() ?: 0
        val parts = names + if (n > 0) listOf("$n site${if (n == 1) "" else "s"}") else emptyList()
        return parts.joinToString().ifEmpty { "Nothing blocked" }
    }

    fun editBlocks(a: MainActivity, who: String, b: JSONObject?, apps: JSONObject, save: (JSONObject) -> Unit) {
        val on = b?.optJSONArray("apps")?.strings().orEmpty().toMutableSet()
        val sites = b?.optJSONArray("sites")?.strings().orEmpty().toMutableList()
        fun show() {
            val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
            lateinit var dialog: androidx.appcompat.app.AlertDialog
            apps.keys().forEach { id ->
                box.switchRow(apps.optString(id), if (id == "games") "Roblox, Fortnite, Steam, Minecraft, consoles and more" else null, id in on) { v -> if (v) on += id else on -= id }
            }
            sites.toList().forEach { s -> box.row(s, null, trailing = "Remove", icon = R.drawable.ic_m_block) { sites -= s; dialog.dismiss(); show() } }
            box.note("It takes a few minutes until open apps notice. Mobile data, a VPN app or the browser's own secure DNS still get around it.")
            dialog = MaterialAlertDialogBuilder(a).setTitle("Blocked sites for $who")
                .setView(ScrollView(a).apply { addView(box) })
                .setPositiveButton("Save") { _, _ -> save(JSONObject().put("apps", JSONArray(on.toList())).put("sites", JSONArray(sites))) }
                .setNeutralButton("Add site") { _, _ ->
                    a.formDialog("Block a site", listOf(Triple("Site, for example reddit.com", "", IP)), ok = "Add",
                        message = "Everything under this name is blocked too.") { (s) ->
                        val site = s.trim().lowercase().substringAfter("://").substringBefore('/').removePrefix("www.").trimEnd('.')
                        if (!Regex("([a-z0-9_-]+\\.)+[a-z0-9-]*[a-z][a-z0-9-]*").matches(site)) a.toast("Not a site: $s")
                        else if (site !in sites) sites += site
                        show()
                    }
                }
                .setNegativeButton("Cancel", null).show()
        }
        show()
    }

    /** Pick the profile a device belongs to. */
    fun pickProfile(a: MainActivity, d: Device) = a.act {
        val list = a.api.get("family").optJSONArray("profiles")?.objects().orEmpty()
        a.runOnUiThread {
            if (list.isEmpty()) {
                a.confirm("No profiles yet", "Make a profile for a child first, then add ${d.label} to it.", "Open Family") { a.openSub(FamilyPage(a)) }
                return@runOnUiThread
            }
            val ids = list.map { it.optString("id") } + ""
            MaterialAlertDialogBuilder(a).setTitle("Profile for ${d.label}")
                .setSingleChoiceItems((list.map { it.optString("name") } + "None").toTypedArray(), ids.indexOf(d.profile ?: "")) { dlg, i ->
                    dlg.dismiss()
                    a.act("Saved") { a.api.post("device_set", JSONObject().put("mac", d.mac).put("profile", ids[i].ifEmpty { JSONObject.NULL })) }
                }.setNegativeButton("Cancel", null).show()
        }
    }

    fun editDeviceBlocks(a: MainActivity, d: Device) = a.act {
        val apps = a.api.get("family").optJSONObject("apps") ?: JSONObject()
        a.runOnUiThread {
            editBlocks(a, d.label, d.blocks, apps) { b -> a.act("Saved") { a.api.post("device_set", JSONObject().put("mac", d.mac).put("blocks", b)) } }
        }
    }
}
