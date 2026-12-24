package com.msinfotech.doorman

import android.content.res.ColorStateList
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.button.MaterialButton
import com.google.android.material.button.MaterialButtonToggleGroup
import org.json.JSONObject

/** A screen opened on top of a tab; Back returns to the tab. */
abstract class SubPage(a: MainActivity) : Page(a) {
    abstract val title: String
}

/**
 * Data use with graphs and top sites: one device (with everything that can be
 * done with it below), or the whole home when [mac] is null.
 */
class DataPage(a: MainActivity, private val mac: String?, private val devices: DevicesPage) : SubPage(a) {
    private var data: JSONObject? = null
    private var online: List<JSONObject>? = null
    private var old = false          // the router's Doorman doesn't have this yet
    private var daily = false
    private var week = false
    private var live: TextView? = null

    private val device get() = mac?.let { devices.find(it) }
    override val title get() = if (mac == null) "Data use" else device?.label ?: "Device"

    override suspend fun load() {
        devices.load()
        val d = a.api.get("history", mac?.let { "mac=$it" } ?: "")
        old = d.optString("error") == "unknown action"
        data = if (d.has("error")) null else d
        online = mac?.let { m -> try { a.api.get("online", "mac=$m").optJSONArray("days")?.objects() } catch (e: Exception) { null } }
    }

    override suspend fun tick(): Boolean {
        if (mac == null) return false
        val before = device?.let { devices.stateOf(it) }
        devices.tick()
        device?.let { live?.text = devices.detailLine(it) }
        return device?.let { devices.stateOf(it) } != before
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = device
        if (mac != null) {
            if (d == null) { if (error == null) root.card { row("Loading…") }; return }
            header(root, d)
        }
        graphs(root)
        hours(root)
        sites(root)
        if (mac == null) devicesList(root)
        else if (d != null && a.role != "viewer") {
            root.sectionTitle("This device")
            root.card { devices.actions(d).filter { it.first !in QUICK }.forEach { (title, run) -> row(title) { run() } } }
        }
    }

    private fun header(root: LinearLayout, d: Device) = root.card {
        val vendor = Vendors.of(a, d.mac)
        val (color, _, label) = devices.stateOf(d)
        val r = row(d.label, devices.detailLine(d), trailing = label, icon = devices.iconFor(d, vendor))
        (r.getChildAt(r.childCount - 1) as? TextView)?.setTextColor(a.color(color))
        live = (r.getChildAt(r.childCount - 2) as? LinearLayout)?.getChildAt(1) as? TextView
        note(listOfNotNull(d.mac, vendor, d.profileName?.let { "Profile: $it" }, d.vpnName?.let { "VPN: $it" }, d.speed?.takeIf { it.on }?.let { "Speed limit ${SpeedLimit.text(it)}" }, d.schedule?.let { "off ${it.from}–${it.to}" }).joinToString(" · "))
        if (a.role != "viewer") buttons(*devices.actions(d).filter { it.first in QUICK }.sortedBy { it.first == "Block" }.toTypedArray())
        if (d.bonusUntil > 0) note("Extra time until ${OutagesPage.hm(d.bonusUntil)}, then the pause returns.")
        if (a.role != "viewer" && d.blocks != null) {
            if (d.bonusUntil > 0) buttons("End extra time" to { Family.bonus(a, mac = d.mac, minutes = 0) }, outlined = true)
            else if (d.pausedNow) buttons("+30 min" to { Family.bonus(a, mac = d.mac, minutes = 30) }, "+1 hour" to { Family.bonus(a, mac = d.mac, minutes = 60) }, outlined = true)
        }
    }

    private fun hours(root: LinearLayout) {
        val days = online?.takeIf { it.isNotEmpty() } ?: return
        root.sectionTitle("Usage hours")
        root.card {
            note("Online today: ${HoursGrid.text(days.last())}").setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(8))
            addView(HoursGrid(context, days), LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, a.dp(176))
                .apply { setMargins(a.dp(16), 0, a.dp(16), 0) })
            note("Darker means online for more of that hour. A phone on the WiFi counts as online while nobody uses it.")
        }
    }

    private companion object {
        /** Buttons at the top; everything else is in the list below. */
        val QUICK = setOf("Approve", "Block", "Pause internet", "Resume internet")
    }

    private fun graphs(root: LinearLayout) {
        root.sectionTitle("Data use")
        val h = data
        root.card {
            when {
                old -> row("Update the router for graphs", "They need Doorman 3.7.0 on the router: Router → Check for updates.")
                h == null -> row(if (error == null) "Loading…" else "Nothing to show yet")
                h.optBoolean("small") -> row("No graphs on this router", "It has too little memory for them (small-router mode).")
                !h.optBoolean("available") -> row("Data isn't counted yet", "Tap the data tile on Home to install nlbwmon, which counts it.")
                else -> {
                    toggle("24 hours", "30 days", daily) { daily = it; a.redraw() }
                    UsageGraph.add(this, h.optJSONArray(if (daily) "days" else "hours")?.objects().orEmpty(), !daily)
                    note("Touch a bar for its numbers. " + if (daily && !h.isNull("since")) "Counted since ${h.optString("since")}." else "Updated every 5 minutes.")
                }
            }
        }
    }

    private fun sites(root: LinearLayout) {
        val s = data?.optJSONObject("sites") ?: return
        if (!s.optBoolean("allowed")) return          // only the owner sees sites
        root.sectionTitle("Top sites and apps")
        root.card {
            if (!s.optBoolean("on")) {
                note("See which sites and apps use the most data on each device. Off until you turn it on.").setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(8))
                if (s.optBoolean("small")) note("This router has too little memory for it (small-router mode).")
                else buttons("Turn on" to { turnOn() })
                return@card
            }
            toggle("Today", "7 days", week) { week = it; a.redraw() }
            val list = s.optJSONArray(if (week) "week" else "today")?.objects().orEmpty().take(12)
            if (list.isEmpty()) note("Nothing yet. It fills up as the internet is used.")
            val top = list.maxOfOrNull { it.optLong("down") + it.optLong("up") } ?: 1L
            list.forEach { siteRow(it, top) }
            note("Amounts are approximate. \"Other\" is traffic the router can't name, for example with Private DNS or a VPN. Only the owner sees this.")
                .setPadding(a.dp(18), a.dp(12), a.dp(18), a.dp(8))
            buttons("Turn off and delete" to {
                a.confirm("Turn off top sites?", "The router stops noting sites and deletes what it has, for every device.", "Turn off") {
                    a.act("Top sites is off") { a.api.post("sites_set", JSONObject().put("on", false)) }
                }
            }, outlined = true)
        }
    }

    private fun turnOn() = a.confirm("Turn on top sites?",
        "The router notes which sites and apps every device on your network uses, and how much data. Not the pages, searches or messages.\n\n" +
            "• Only you, the owner, see it.\n" +
            "• It stays on the router for 7 days and is gone after a restart.\n" +
            "• Tell the people who use your internet. In many places you have to.\n\n" +
            "Looking up names stops for about a second while it turns on.", "Turn on") {
        a.act("Top sites is on") { a.api.post("sites_set", JSONObject().put("on", true)) }
    }

    /** Name and amount, over a bar showing its share of the biggest one. */
    private fun LinearLayout.siteRow(o: JSONObject, top: Long) {
        val total = o.optLong("down") + o.optLong("up")
        val share = (total.toFloat() / top.coerceAtLeast(1)).coerceIn(0.01f, 1f)
        val wrap = LinearLayout.LayoutParams.WRAP_CONTENT; val match = LinearLayout.LayoutParams.MATCH_PARENT
        val texts = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(TextView(context).apply {
                text = o.optString("name"); isSingleLine = true; ellipsize = TextUtils.TruncateAt.END
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyLarge)
            }, LinearLayout.LayoutParams(0, wrap, 1f))
            addView(TextView(context).apply {
                text = formatBytes(total)
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
                setTextColor(context.color(R.color.ink_soft))
                setPadding(context.dp(12), 0, 0, 0)
            })
        }
        val bar = LinearLayout(context).apply {
            addView(View(context).apply {
                setBackgroundResource(R.drawable.bg_pill)
                backgroundTintList = ColorStateList.valueOf(context.color(R.color.chart_down))
            }, LinearLayout.LayoutParams(0, context.dp(6), share))
            addView(View(context), LinearLayout.LayoutParams(0, context.dp(6), 1f - share))
        }
        addView(LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(context.dp(18), context.dp(8), context.dp(18), context.dp(4))
            addView(texts)
            addView(bar, LinearLayout.LayoutParams(match, wrap).apply { topMargin = context.dp(4) })
        })
    }

    /** Whole home: which devices used the most. */
    private fun devicesList(root: LinearLayout) {
        val list = data?.optJSONArray(if (daily) "top_month" else "top_today")?.objects().orEmpty()
        if (list.isEmpty()) return
        root.sectionTitle(if (daily) "Devices, last 30 days" else "Devices today")
        root.card {
            list.forEach { o ->
                val m = o.optString("mac")
                val d = devices.find(m)
                val open: (() -> Unit)? = if (d == null) null else ({ a.openSub(DataPage(a, m, devices)) })
                row(d?.label ?: m, "↓ ${formatBytes(o.optLong("down"))} ↑ ${formatBytes(o.optLong("up"))}",
                    trailing = formatBytes(o.optLong("down") + o.optLong("up")),
                    icon = if (d == null) R.drawable.ic_dev_other else devices.iconFor(d, Vendors.of(a, m)), onClick = open)
            }
        }
    }

    /** Two choices side by side. */
    private fun LinearLayout.toggle(first: String, second: String, secondOn: Boolean, pick: (Boolean) -> Unit) {
        val group = MaterialButtonToggleGroup(context).apply { isSingleSelection = true; isSelectionRequired = true }
        val ids = listOf(first, second).map { label ->
            val b = MaterialButton(context, null, com.google.android.material.R.attr.materialButtonOutlinedStyle)
            b.id = View.generateViewId(); b.text = label; b.isAllCaps = false
            group.addView(b, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            b.id
        }
        group.check(ids[if (secondOn) 1 else 0])
        group.addOnButtonCheckedListener { _, id, on -> if (on) pick(id == ids[1]) }
        addView(group, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
            .apply { setMargins(context.dp(14), context.dp(10), context.dp(14), context.dp(4)) })
    }
}
