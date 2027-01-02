package com.msinfotech.doorman

import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.timepicker.MaterialTimePicker
import com.google.android.material.timepicker.TimeFormat
import org.json.JSONArray
import org.json.JSONObject

/** Router → Smart plugs and lights: Tasmota, Shelly and WLED, asked by the router at home, without a cloud (router: smart.uc). */
class SmartPage(a: MainActivity) : SubPage(a) {
    override val title = "Smart plugs and lights"
    private var data: JSONObject? = null
    private var looking = false

    override suspend fun load() { data = a.api.get("smart") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("devices")) { root.card { row("Update the router for this", NEEDS_4120) }; return }
        val may = a.can("devices"); val all = d.optJSONArray("devices")?.objects().orEmpty(); val rules = d.optJSONArray("rules")?.objects().orEmpty()
        if (all.isEmpty()) root.card {
            note("Turn plugs and lights at home on and off from here, also from away. The router talks to them itself: no account, no cloud, and it works without internet.\n\n" +
                "Works with Tasmota, Shelly and WLED.").setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(12))
        }
        all.forEach { x -> device(root, x, rules.filter { it.optString("mac") == x.optString("mac") }, d.optLong("now"), may) }
        if (may) root.card { buttons((if (looking) "Looking, up to a minute…" else if (all.isEmpty()) "Look for plugs and lights" else "Look for more") to { find() }) }
        root.note("Set times are kept on the router, so they also run when no phone is at home.")
    }

    private fun device(root: LinearLayout, x: JSONObject, rules: List<JSONObject>, now: Long, may: Boolean) {
        val mac = x.optString("mac"); val name = x.optString("name"); val parts = x.optJSONArray("parts")?.objects().orEmpty()
        root.sectionTitle(name)
        root.card {
            if (parts.isEmpty()) row("Doesn't answer", "No power, or it left the WiFi", icon = R.drawable.ic_m_power_settings_new)
            parts.forEachIndexed { i, p ->
                val light = p.optString("type") == "light"; val id = p.optString("id"); val on = p.optBoolean("on")
                val what = (if (light) "Light" else "Plug") + if (parts.size > 1) " ${i + 1}" else ""
                val timer = p.optJSONObject("timer")
                val sub = listOfNotNull(if (on) "On" else "Off", if (p.isNull("watts")) null else "%.0f W".format(p.optDouble("watts")),
                    timer?.let { "turns ${if (it.optBoolean("on")) "on" else "off"} in ${((it.optLong("until") - now + 59) / 60).coerceAtLeast(1)} min" }).joinToString(" · ")
                switchRow(what, sub, on) { v -> turn(mac, id, v, null) }.isEnabled = may
                if (light && on && !p.isNull("level")) row("Brightness", "${p.optInt("level")}%", onClick = a.may("devices") { bright(mac, id) })
            }
            val names = parts.mapIndexed { i, p -> p.optString("id") to if (parts.size > 1) " (${i + 1})" else "" }.toMap()
            rules.forEach { r ->
                val days = r.optJSONArray("days") ?: JSONArray()
                row("${if (r.optBoolean("on")) "On" else "Off"} at ${r.optString("time")}${names[r.optString("part")].orEmpty()}", days(days), icon = R.drawable.ic_m_event,
                    onClick = a.may("devices") { a.confirm("Remove this time?", "$name no longer turns ${if (r.optBoolean("on")) "on" else "off"} at ${r.optString("time")}.", "Remove") {
                        a.act("Removed") { a.api.post("smart_rule_del", JSONObject().put("id", r.optInt("id"))) } } })
            }
            if (may) row("More", "Timer, set times, take it off this list", icon = R.drawable.ic_m_settings) { more(mac, name, parts) }
        }
    }

    private fun turn(mac: String, part: String, on: Boolean, level: Int?) = a.act {
        a.api.post("smart_turn", JSONObject().put("mac", mac).put("part", part).put("on", on).put("level", level))
    }

    private fun find() {
        if (looking) return
        looking = true; a.redraw()
        a.act {
            try {
                val r = a.api.post("smart_find"); val n = r.optInt("new"); val locked = r.optJSONArray("locked")?.strings().orEmpty()
                a.runOnUiThread {
                    if (locked.isNotEmpty()) a.info(if (n > 0) "$n new" else "Nothing new", "These have a password of their own, which Doorman can't use yet: ${locked.joinToString(", ")}. " +
                        "Without a password in their own settings they show up here.")
                    else if (n > 0) a.toast("$n new") else a.info(if (data?.optJSONArray("devices")?.length() ?: 0 > 0) "No new plugs or lights" else "No plugs or lights found", "Doorman looked at the ${r.optInt("asked")} devices in your home that could be one, and none of them is a new Tasmota, Shelly or WLED. Others, like Tuya, Hue or Kasa, need their own app.")
                }
            } finally { looking = false }
        }
    }

    private fun bright(mac: String, part: String) {
        val all = listOf(5, 10, 25, 50, 75, 100)
        MaterialAlertDialogBuilder(a).setTitle("Brightness").setTiles(all.map { "$it%" }.toTypedArray()) { _, i -> turn(mac, part, true, all[i]) }.setNegativeButton("Cancel", null).show()
    }

    private fun timer(mac: String, part: String, running: Boolean) {
        val all = listOf(10, 30, 60, 120, 240, 480) + if (running) listOf(0) else emptyList()
        MaterialAlertDialogBuilder(a).setTitle("Turn off after")
            .setTiles(all.map { if (it == 0) "End the timer" else if (it < 60) "$it minutes" else "${it / 60} hour${if (it == 60) "" else "s"}" }.toTypedArray()) { _, i ->
                a.act(if (all[i] == 0) "Timer ended" else "It turns off by itself") {
                    a.api.post("smart_timer", JSONObject().put("mac", mac).put("part", part).put("on", false).put("minutes", all[i]))
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun more(mac: String, name: String, parts: List<JSONObject>) {
        val adds = parts.flatMapIndexed { i, p -> listOf(true, false).map { on -> Triple(p.optString("id"), on, if (parts.size > 1) " (${i + 1})" else "") } }
        val labels = parts.mapIndexed { i, p -> (if (p.isNull("timer")) "Turn off after a while" else "Change or end the timer") + if (parts.size > 1) " (${i + 1})" else "" } +
            adds.map { "Turn ${if (it.second) "on" else "off"} at a set time${it.third}" } + "Take off this list\nIts set times go too"
        MaterialAlertDialogBuilder(a).setTitle(name).setTiles(labels.toTypedArray()) { _, n ->
            val i = n - parts.size
            if (i < 0) timer(mac, parts[n].optString("id"), !parts[n].isNull("timer"))
            else if (i < adds.size) time(mac, adds[i].first, adds[i].second)
            else a.confirm("Take $name off the list?", "Its set times and timer go too. The device itself doesn't change.", "Take off") {
                a.act("Taken off") { a.api.post("smart_forget", JSONObject().put("mac", mac)) } }
        }.setNegativeButton("Close", null).show()
    }

    private fun time(mac: String, part: String, on: Boolean) {
        MaterialTimePicker.Builder().setTimeFormat(TimeFormat.CLOCK_24H).setHour(if (on) 18 else 23).setMinute(0).setTitleText(if (on) "Turn on at" else "Turn off at").build().apply {
            addOnPositiveButtonClickListener {
                val at = "%02d:%02d".format(java.util.Locale.US, hour, minute); val checked = BooleanArray(7) { true }
                MaterialAlertDialogBuilder(a).setTitle("On these days").setMultiChoiceItems(DAYS, checked) { _, i, v -> checked[i] = v }
                    .setPositiveButton("Save") { _, _ ->
                        // The router counts from Sunday, 0; every day is an empty list.
                        val days = (0..6).filter { checked[it] }.map { (it + 1) % 7 }
                        if (days.isEmpty()) a.toast("Pick a day")
                        else a.act("Saved") { a.api.post("smart_rule_add", JSONObject().put("mac", mac).put("part", part).put("on", on).put("time", at)
                            .put("days", JSONArray(if (days.size == 7) emptyList<Int>() else days))) }
                    }.setNegativeButton("Cancel", null).show()
            }
            show(a.supportFragmentManager, "smart")
        }
    }

    private fun days(l: JSONArray): String {
        val on = (0 until l.length()).map { l.optInt(it) }.toSet()
        return if (on.isEmpty() || on.size == 7) "Every day" else (0..6).filter { (it + 1) % 7 in on }.joinToString(", ") { DAYS[it] }
    }

    private companion object { val DAYS = arrayOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun") }
}
