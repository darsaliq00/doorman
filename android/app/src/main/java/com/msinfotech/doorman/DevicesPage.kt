package com.msinfotech.doorman

import android.content.res.ColorStateList
import android.text.format.DateUtils
import android.view.LayoutInflater
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.button.MaterialButton
import com.google.android.material.card.MaterialCardView
import com.google.android.material.chip.ChipGroup
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.timepicker.MaterialTimePicker
import com.google.android.material.timepicker.TimeFormat
import org.json.JSONObject

/** Every device: approve/block, pause and schedules, live speed, data use, wake, fixed address. */
class DevicesPage(a: MainActivity) : Page(a) {
    private var snap: Snapshot? = null
    private var rates: Map<String, Rate> = emptyMap()
    private var usage: Map<String, Rate> = emptyMap()
    var filter = R.id.chipAll

    override suspend fun load() {
        snap = a.api.list()
        rates = a.api.speed()
        usage = try { a.api.usage() } catch (e: Exception) { emptyMap() }
        limitUsed = try {
            a.api.get("limits").optJSONArray("limits")?.objects().orEmpty().associate { it.optString("mac") to it.optLong("used") }
        } catch (e: Exception) { emptyMap() }
        if (filter == R.id.chipVpn) { vpns = Vpn.fetch(a); vpnLoaded = true }
    }

    private var vpns: List<JSONObject>? = null
    private var vpnLoaded = false

    private var limitUsed: Map<String, Long> = emptyMap()

    // Views showing live speed, updated in place on each tick. Re-drawing the
    // whole list every few seconds lost the scroll position and open menus.
    private val liveDetail = mutableMapOf<String, Pair<TextView, Device>>()
    private var liveHeader: TextView? = null

    private var ticks = 0

    /** What the list shows apart from speeds: when it changes, the list is drawn again. */
    private fun shape(s: Snapshot?) = s?.devices.orEmpty().map {
        listOf(it.mac, it.label, it.state, it.online, it.pausedNow, it.ip, it.vpnName)
    }.toString() + s?.enforce

    override suspend fun tick(): Boolean {
        rates = try { a.api.speed() } catch (e: Exception) { return false }
        // Every third tick (~9 s) also look for new devices, approvals and
        // devices going online or offline. Speeds alone update in place.
        if (++ticks % 3 == 0) {
            val fresh = try { a.api.list() } catch (e: Exception) { null }
            if (fresh != null && shape(fresh) != shape(snap)) { snap = fresh; return true }
            if (fresh != null) snap = fresh
        }
        liveHeader?.text = headerLine()
        for ((tv, d) in liveDetail.values) tv.text = detailLine(snap?.devices?.firstOrNull { it.mac == d.mac } ?: d)
        return false
    }

    private fun headerLine(): String {
        val down = rates.values.sumOf { it.down }; val up = rates.values.sumOf { it.up }
        return "Now ↓ ${formatBits(down)} ↑ ${formatBits(up)} · " + if (a.api.direct) "direct connection" else "private Tailscale link ${Tailnet.address()}"
    }

    /** The devices from the last load. */
    val known get() = snap?.devices.orEmpty()

    fun find(mac: String) = snap?.devices?.firstOrNull { it.mac == mac }

    fun detailLine(d: Device): String {
        val r = rates[d.mac]
        return listOfNotNull(
            d.ip.ifEmpty { null }?.let { if (d.online) it else "last $it" },
            when {
                r != null && (r.down > 2000 || r.up > 2000) -> "↓ ${formatBits(r.down)} ↑ ${formatBits(r.up)}"
                d.online -> null     // the pulsing dot says it
                d.lastSeen > 0 -> "Seen " + DateUtils.getRelativeTimeSpanString(d.lastSeen * 1000)
                else -> "Offline"
            },
        ).joinToString(" · ")
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        liveDetail.clear()
        val inf = LayoutInflater.from(a)
        val all = snap?.devices.orEmpty()
        root.addView(inf.inflate(R.layout.item_header, root, false).also { bindHeader(it, all) })
        if (filter != R.id.chipVpn) root.card {
            row("MAC filter", "Allowed ${all.count { it.state == "approved" }} · blocked ${all.count { it.state == "blocked" }} · add devices by MAC",
                icon = R.drawable.ic_shield) { MacFilter.open(a) }
            row("Data use", if (a.role == "owner") "Graphs, and the top sites and apps at home" else "Graphs for the whole home") {
                a.openSub(DataPage(a, null, this@DevicesPage))
            }
        }

        val shown = when (filter) {
            R.id.chipOnline -> all.filter { it.online }
            R.id.chipWaiting -> all.filter { it.state == "pending" }
            R.id.chipBlocked -> all.filter { it.state == "blocked" || it.pausedNow }
            R.id.chipVpn -> all.filter { it.vpnName != null }
            else -> all
        }
        if (filter == R.id.chipVpn) vpnCards(root, all)
        if (all.size > 5) searchBox(root)
        searchRows.clear()
        val order = compareBy<Device>({ !it.online }, { -(rates[it.mac]?.down ?: 0) }, { it.label.lowercase() })
        fun group(title: String, list: List<Device>) {
            if (list.isEmpty()) return
            root.sectionTitle("$title · ${list.size}")
            val header = root.getChildAt(root.childCount - 1)
            list.sortedWith(order).forEach { d ->
                val v = inf.inflate(R.layout.item_device, root, false).also { bindDevice(it, d) }
                root.addView(v)
                // Searchable: name, what it calls itself, address, MAC (with or without colons) and maker.
                val hay = listOf(d.label, d.hostname, d.ip, d.mac, d.mac.replace(":", ""), Vendors.of(a, d.mac) ?: "")
                    .joinToString(" ").lowercase()
                searchRows += Triple(v, hay, header)
            }
        }
        group("Waiting for approval", shown.filter { it.state == "pending" })
        group("Paused", shown.filter { it.state == "approved" && it.pausedNow })
        group("Approved", shown.filter { it.state == "approved" && !it.pausedNow })
        group("Blocked", shown.filter { it.state == "blocked" })
        if (snap != null && shown.isEmpty()) root.note(if (filter == R.id.chipVpn) "No devices use a VPN." else "Nothing here.")
        applySearch()
    }

    /** The VPN filter: each VPN with its + button, above the devices that use one. */
    private fun vpnCards(root: LinearLayout, all: List<Device>) {
        val list = vpns
        when {
            !vpnLoaded -> root.card { row("Loading VPNs…") }
            list == null -> root.card { row("Can't show the VPNs", "The router needs Doorman 3.6.0 or newer for this.") }
            list.isEmpty() -> root.card {
                row("No VPN yet", "Send chosen devices' internet through a WireGuard VPN.")
                if (a.role != "viewer") buttons("＋  Add a VPN" to { Vpn.open(a) })
            }
            else -> list.forEach { Vpn.card(a, root, it, all) }
        }
    }

    // --- Search: hides rows in place (no redraw, so the keyboard stays up) ---
    private var query = ""
    private val searchRows = mutableListOf<Triple<View, String, View>>()

    private fun searchBox(root: LinearLayout) {
        val box = com.google.android.material.textfield.TextInputLayout(a, null,
            com.google.android.material.R.attr.textInputOutlinedStyle).apply {
            hint = "Search by name, IP, MAC or maker"
            endIconMode = com.google.android.material.textfield.TextInputLayout.END_ICON_CLEAR_TEXT
            setPadding(a.dp(16), a.dp(4), a.dp(16), a.dp(4))
        }
        val field = com.google.android.material.textfield.TextInputEditText(box.context).apply {
            setText(query); isSingleLine = true
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, st: Int, c: Int, af: Int) {}
                override fun onTextChanged(s: CharSequence?, st: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: android.text.Editable?) { query = s?.toString().orEmpty(); applySearch() }
            })
        }
        box.addView(field)
        root.addView(box)
    }

    private fun applySearch() {
        val q = query.trim().lowercase().replace("-", ":")
        val words = q.split(Regex("\\s+")).filter { it.isNotEmpty() }
        val shownHeaders = mutableSetOf<View>()
        for ((row, hay, header) in searchRows) {
            val match = words.all { hay.contains(it) || hay.contains(it.replace(":", "")) }
            row.visibility = if (match) View.VISIBLE else View.GONE
            if (match) shownHeaders += header
        }
        searchRows.map { it.third }.toSet().forEach { it.visibility = if (it in shownHeaders) View.VISIBLE else View.GONE }
    }

    private fun bindHeader(v: View, all: List<Device>) {
        v.findViewById<TextView>(R.id.onlineCount).text = all.count { it.online }.toString()
        v.findViewById<TextView>(R.id.knownCount).text = all.size.toString()
        v.findViewById<TextView>(R.id.waitingCount).text = all.count { it.state == "pending" }.toString()
        liveHeader = v.findViewById<TextView>(R.id.connection).also { it.text = headerLine() }
        val enforce = snap?.enforce ?: false
        v.findViewById<TextView>(R.id.enforceHint).text =
            if (enforce) "On: new devices get no internet until you approve them" else "Off: every device gets internet"
        v.findViewById<MaterialSwitch>(R.id.enforce).apply {
            isChecked = enforce
            setOnCheckedChangeListener { _, on ->
                if (on) a.act("Protection on") { a.api.setEnforce(true) }
                else a.confirm("Turn protection off?", "Devices you haven't approved get internet again.", "Turn off") {
                    a.act("Protection off") { a.api.setEnforce(false) }
                }
            }
        }
        v.findViewById<ChipGroup>(R.id.filters).apply {
            check(filter)
            setOnCheckedStateChangeListener { _, ids ->
                filter = ids.firstOrNull() ?: R.id.chipAll
                a.redraw()
                if (filter == R.id.chipVpn) a.refresh()
            }
        }
    }

    /** Text colour, background and word for a device's state. */
    fun stateOf(d: Device) = when {
        d.state == "pending" -> Triple(R.color.waiting, R.color.waiting_bg, "Waiting")
        d.state == "blocked" -> Triple(R.color.blocked, R.color.blocked_bg, "Blocked")
        d.pausedNow -> Triple(R.color.waiting, R.color.waiting_bg, "Paused")
        else -> Triple(R.color.approved, R.color.approved_bg, "Approved")
    }

    private fun bindDevice(v: View, d: Device) {
        val (fg, bg, label) = stateOf(d)
        val vendor = Vendors.of(a, d.mac)
        v.findViewById<TextView>(R.id.name).text = d.label
        v.findViewById<TextView>(R.id.detail).also { it.text = detailLine(d); liveDetail[d.mac] = it to d }
        v.findViewById<TextView>(R.id.mac).text = listOfNotNull(d.mac, vendor,
            if (d.limitMb > 0) "${formatBytes(limitUsed[d.mac] ?: 0)} of ${DataLimit.trimGb(d.limitMb)} GB this month"
            else usage[d.mac]?.let { "${formatBytes(it.down + it.up)} used" },
            d.vpnName?.let { "VPN: $it" },
            d.schedule?.let { "off ${it.from}–${it.to}" }).joinToString(" · ")
        v.findViewById<TextView>(R.id.state).apply {
            text = label
            setTextColor(a.color(fg))
            backgroundTintList = ColorStateList.valueOf(a.color(bg))
        }
        v.findViewById<FrameLayout>(R.id.iconBg).backgroundTintList = ColorStateList.valueOf(a.color(bg))
        v.findViewById<ImageView>(R.id.icon).apply {
            setImageResource(iconFor(d, vendor))
            imageTintList = ColorStateList.valueOf(a.color(fg))
        }
        v.findViewById<View>(R.id.dot).apply {
            backgroundTintList = ColorStateList.valueOf(a.color(if (d.online) R.color.online else R.color.offline))
            // Online devices pulse like a router LED.
            if (d.online) android.animation.ObjectAnimator.ofFloat(this, "alpha", 1f, 0.3f).apply {
                duration = 900; repeatMode = android.animation.ValueAnimator.REVERSE
                repeatCount = android.animation.ValueAnimator.INFINITE; start()
            }
        }
        (v as MaterialCardView).apply {
            strokeWidth = if (d.state == "pending") a.dp(2) else 0
            strokeColor = a.color(R.color.waiting)
            setOnClickListener { a.openSub(DataPage(a, d.mac, this@DevicesPage)) }
        }
        v.findViewById<View>(R.id.actions).visibility = if (d.state == "pending") View.VISIBLE else View.GONE
        v.findViewById<MaterialButton>(R.id.approve).setOnClickListener { a.act("Approved") { a.api.approve(d.mac) } }
        v.findViewById<MaterialButton>(R.id.block).setOnClickListener { a.act("Blocked") { a.api.block(d.mac) } }
    }

    /** Everything that can be done with a device, for its page. */
    fun actions(d: Device): List<Pair<String, () -> Unit>> = buildList {
        if (d.state != "approved") add("Approve" to { a.act("Approved") { a.api.approve(d.mac) } })
        if (d.state != "blocked") add("Block" to { a.act("Blocked") { a.api.block(d.mac) } })
        if (d.state == "approved") {
            if (d.paused) add("Resume internet" to { a.act("Internet resumed") { a.api.setPaused(d.mac, false) } })
            else add("Pause internet" to { a.act("Internet paused") { a.api.setPaused(d.mac, true) } })
            add((if (d.schedule != null) "Change bedtime schedule" else "Bedtime schedule…") to { schedule(d) })
            add((if (d.limitMb > 0) "Data limit: ${DataLimit.trimGb(d.limitMb)} GB a month" else "Monthly data limit…") to {
                DataLimit.edit(a, d, limitUsed[d.mac] ?: usage[d.mac]?.let { it.down + it.up })
            })
            add((if (d.dayMb > 0) "Daily limit: ${DataLimit.mbText(d.dayMb)} a day" else "Daily data limit…") to {
                DataLimit.editDaily(a, d)
            })
            add("Internet through: ${d.vpnName ?: "normal"}…" to { Vpn.pickFor(a, d) })
        }
        add("Wake up (Wake-on-LAN)" to { a.act("Wake signal sent") { a.api.wake(d.mac) } })
        if (d.ip.isNotEmpty()) add("Always give it ${d.ip}" to {
            a.act("Fixed address saved") { a.api.post("fixed_add", JSONObject().put("mac", d.mac).put("ip", d.ip).put("name", d.label)) }
        })
        add("Rename" to { a.formDialog("Rename device", listOf(Triple("Name", d.name, TEXT))) { (n) -> a.act("Renamed") { a.api.rename(d.mac, n) } } })
        add("Forget" to { a.closeSub(); a.act("Forgotten") { a.api.forget(d.mac) } })
    }

    /** Pick "off from" / "off until" times; applies every day (change days in the next dialog). */
    private fun schedule(d: Device) {
        fun pick(title: String, hm: String, then: (String) -> Unit) {
            val (h, m) = hm.split(":").map { it.toInt() }
            MaterialTimePicker.Builder().setTimeFormat(TimeFormat.CLOCK_24H).setHour(h).setMinute(m).setTitleText(title)
                .build().apply {
                    addOnPositiveButtonClickListener { then("%02d:%02d".format(hour, minute)) }
                    show(a.supportFragmentManager, title)
                }
        }
        val cur = d.schedule ?: Schedule("23:00", "07:00", "1234567")
        MaterialAlertDialogBuilder(a)
            .setTitle("Bedtime for ${d.label}")
            .setMessage(if (d.schedule != null) "No internet ${cur.from}–${cur.to} (${days(cur.days)})." else "Turn this device's internet off every night.")
            .setPositiveButton("Set times") { _, _ ->
                pick("Internet off from", cur.from) { from ->
                    pick("Internet back at", cur.to) { to ->
                        val names = arrayOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
                        val checked = BooleanArray(7) { cur.days.contains("${it + 1}") }
                        MaterialAlertDialogBuilder(a).setTitle("On these days")
                            .setMultiChoiceItems(names, checked) { _, i, on -> checked[i] = on }
                            .setPositiveButton("Save") { _, _ ->
                                val ds = (1..7).filter { checked[it - 1] }.joinToString("")
                                a.act("Schedule saved") { a.api.setSchedule(d.mac, Schedule(from, to, ds.ifEmpty { "1234567" })) }
                            }.setNegativeButton("Cancel", null).show()
                    }
                }
            }
            .apply { if (d.schedule != null) setNeutralButton("Remove") { _, _ -> a.act("Schedule removed") { a.api.setSchedule(d.mac, null) } } }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun days(s: String): String = if (s.length == 7) "every day" else
        s.map { arrayOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")[it - '1'] }.joinToString(", ")

    fun iconFor(d: Device, vendor: String?): Int {
        val n = (d.name + " " + d.hostname + " " + vendor.orEmpty()).lowercase()
        return when {
            Regex("iphone|android|oneplus|galaxy|vivo|redmi|realme|oppo|pixel|phone|poco|samsung|tab|xiaomi|apple").containsMatchIn(n) -> R.drawable.ic_dev_phone
            Regex("tv|chromecast|firestick|roku|tcl|hisense").containsMatchIn(n) -> R.drawable.ic_dev_tv
            Regex("laptop|desktop|pc|kernelx|ubuntu|windows|macbook|asustek|lenovo|dell|hp |intel|realtek").containsMatchIn(n) -> R.drawable.ic_dev_laptop
            Regex("esp|espressif|tasmota|shelly|sonoff|tuya|wlan0|high-flying|^\\s*\\d{6,}").containsMatchIn(n) -> R.drawable.ic_dev_chip
            Regex("openwrt|router|jio|arcadyan|tp-link|netgear").containsMatchIn(n) -> R.drawable.ic_router
            else -> R.drawable.ic_dev_other
        }
    }
}
