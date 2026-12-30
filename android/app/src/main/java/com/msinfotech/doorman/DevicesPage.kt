package com.msinfotech.doorman

import android.content.res.ColorStateList
import android.view.LayoutInflater
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.button.MaterialButton
import com.google.android.material.card.MaterialCardView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.chip.ChipGroup
import com.google.android.material.materialswitch.MaterialSwitch
import org.json.JSONObject

/** Every device: approve/block, pause and schedules, live speed, data use, wake, fixed address. */
class DevicesPage(a: MainActivity) : Page(a) {
    private var snap: Snapshot? = null
    private var rates: Map<String, Rate> = emptyMap()
    private var usage: Map<String, Rate> = emptyMap()
    var filter = R.id.chipAll

    override suspend fun load() {
        if (a.isSwitch) return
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
    private class Live(val detail: TextView, val speed: SpeedView, val device: Device)
    private val live = mutableListOf<Live>()
    private var homeSpeed: SpeedView? = null

    private var ticks = 0

    /** What the list shows apart from speeds: when it changes, the list is drawn again. */
    private fun shape(s: Snapshot?) = s?.devices.orEmpty().map {
        listOf(it.mac, it.label, it.state, it.online, it.pausedNow, it.ip, it.vpnName, it.profileName, it.bonusUntil, it.allowUntil, it.sameAs, it.only)
    }.toString() + s?.enforce

    override suspend fun tick(): Boolean {
        if (a.isSwitch) return false
        rates = try { a.api.speed() } catch (e: Exception) { return false }
        // Every third tick (~9 s) also look for new devices, approvals and
        // devices going online or offline. Speeds alone update in place.
        if (++ticks % 3 == 0) {
            val fresh = try { a.api.list() } catch (e: Exception) { null }
            if (fresh != null && shape(fresh) != shape(snap)) { snap = fresh; return true }
            if (fresh != null) snap = fresh
        }
        homeSpeed?.show(null)
        live.forEach { showLive(it) }
        return false
    }

    private fun showLive(l: Live) {
        val d = find(l.device.mac) ?: l.device
        l.detail.text = detailLine(d)
        // Only while it's in use, and for a minute after, so rows don't jump all the time.
        l.speed.visibility = if (SpeedLog.busy(d.mac)) View.VISIBLE else View.GONE
        l.speed.show(d.mac)
    }

    /** The devices from the last load. */
    val known get() = snap?.devices.orEmpty()

    fun find(mac: String) = snap?.devices?.firstOrNull { it.mac == mac }

    fun detailLine(d: Device): String {
        val r = rates[d.mac]
        return listOfNotNull(
            d.ip.ifEmpty { null }?.let { if (d.online) it else "last $it" },
            when {
                d.online || (r != null && (r.down > 2000 || r.up > 2000)) -> null     // the pulsing dot and its speed say it
                d.lastSeen > 0 -> "Seen " + ago(d.lastSeen)
                else -> "Offline"
            },
        ).joinToString(" · ")
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        live.clear()
        if (a.isSwitch) { root.card { row("Devices are on the main router", "A switch only passes their traffic on. Tap the title bar to switch to your main router: this switch is on its network map.") }; return }
        val inf = LayoutInflater.from(a)
        val all = snap?.devices.orEmpty()
        root.addView(inf.inflate(R.layout.item_header, root, false).also { bindHeader(it, all) })
        if (filter != R.id.chipVpn) root.card {
            row("Family", "A child's devices together: pause, time limits, blocked sites, timeline") { a.openSub(FamilyPage(a)) }
            row("MAC filter", "Allowed ${all.count { it.state == "approved" }} · blocked ${all.count { it.state == "blocked" }} · add devices by MAC",
                icon = R.drawable.ic_shield) { MacFilter.open(a) }
            row("Data use", if (a.can("sites")) "Graphs, and the top sites and apps at home" else "Graphs for the whole home") {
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
                val hay = listOf(d.label, d.hostname, d.ip, d.mac, d.mac.replace(":", ""), Vendors.of(a, d.mac) ?: "", DeviceTypes.of(a, d).text)
                    .joinToString(" ").lowercase()
                searchRows += Triple(v, hay, header)
            }
        }
        group(if (snap?.enforce == true) "Waiting for approval" else "New, not approved yet", shown.filter { it.state == "pending" })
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
                if (a.can("internet")) buttons("＋  Add a VPN" to { Vpn.open(a) })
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
        homeSpeed = v.findViewById<SpeedView>(R.id.speed).apply { onBlue = true; size = SpeedView.Size.TOP; show(null) }
        v.findViewById<TextView>(R.id.connection).text =
            if (a.api.direct) "Direct connection" else "Private Tailscale link ${Tailnet.address()}"
        val enforce = snap?.enforce ?: false
        // Without protection nothing waits: these are only new.
        v.findViewById<TextView>(R.id.waitingLabel).text = if (enforce || snap == null) "waiting" else "new"
        v.findViewById<TextView>(R.id.chipWaiting).text = if (enforce || snap == null) "Waiting" else "New"
        v.findViewById<TextView>(R.id.enforceHint).text =
            if (enforce) "On: new devices get no internet until you approve them" else "Off: every device gets internet"
        v.findViewById<MaterialSwitch>(R.id.enforce).apply {
            isChecked = enforce
            isEnabled = a.can("devices")
            setOnCheckedChangeListener { _, on ->
                if (on) protect(all.filter { it.state == "pending" })
                else com.google.android.material.dialog.MaterialAlertDialogBuilder(a).setTitle("Turn protection off?")
                    .setMessage("Every device gets internet, also new ones, and the app stops asking about them. Blocked devices stay blocked.")
                    .setPositiveButton("Turn off") { _, _ -> a.act("Protection off") { a.api.setEnforce(false) } }
                    .setNegativeButton("Cancel") { d, _ -> d.cancel() }
                    .setOnCancelListener { a.redraw() }.show()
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

    /** Protection on. Devices that joined while it was off would lose their internet: ask about them first. */
    private fun protect(new: List<Device>) {
        if (new.isEmpty()) { a.act("Protection on") { a.api.setEnforce(true) }; return }
        val names = new.take(6).joinToString("\n") { "• " + it.label } + if (new.size > 6) "\n• and ${new.size - 6} more" else ""
        com.google.android.material.dialog.MaterialAlertDialogBuilder(a)
            .setTitle(if (new.size == 1) "1 device isn't approved yet" else "${new.size} devices aren't approved yet")
            .setMessage("$names\n\nWith protection on they lose their internet until you approve them.")
            .setPositiveButton("Approve all") { _, _ -> a.act("Approved, protection on") { new.forEach { a.api.approve(it.mac) }; a.api.setEnforce(true) } }
            .setNeutralButton("Hold them back") { _, _ -> a.act("Protection on") { a.api.setEnforce(true) } }
            .setNegativeButton("Cancel") { d, _ -> d.cancel() }
            .setOnCancelListener { a.redraw() }.show()
    }

    /** Text colour, background and word for a device's state. */
    fun stateOf(d: Device) = when {
        d.state == "pending" && snap?.enforce == false -> Triple(R.color.approved, R.color.approved_bg, "New")
        d.state == "pending" -> Triple(R.color.waiting, R.color.waiting_bg, "Waiting")
        d.state == "blocked" -> Triple(R.color.blocked, R.color.blocked_bg, "Blocked")
        d.pausedNow -> Triple(R.color.waiting, R.color.waiting_bg, "Paused")
        else -> Triple(R.color.approved, R.color.approved_bg, "Approved")
    }

    private fun untilText(t: Long) = java.text.SimpleDateFormat("EEE HH:mm", java.util.Locale.getDefault()).format(java.util.Date(t * 1000))

    private fun bindDevice(v: View, d: Device) {
        val (fg, bg, label) = stateOf(d)
        val vendor = Vendors.of(a, d.mac)
        v.findViewById<TextView>(R.id.name).text = DeviceTypes.label(a, d)
        live += Live(v.findViewById(R.id.detail), v.findViewById(R.id.speed), d).also { showLive(it) }
        v.findViewById<TextView>(R.id.mac).text = listOfNotNull(d.mac, vendor,
            if (d.limitMb > 0) "${formatBytes(limitUsed[d.mac] ?: 0)} of ${DataLimit.trimGb(d.limitMb)} GB this month"
            else usage[d.mac]?.let { "${formatBytes(it.down + it.up)} used" },
            if (d.allowUntil > 0) "until " + untilText(d.allowUntil) else null,
            if (d.only == true && d.state == "approved") "Internet only" else null,
            d.speed?.takeIf { it.on }?.let { "Max " + SpeedLimit.text(it) }, d.profileName, d.vpnName?.let { "VPN: $it" },
            d.schedule?.let { "off ${it.from}–${it.to}" }).joinToString(" · ")
        v.findViewById<TextView>(R.id.state).apply {
            text = label
            setTextColor(a.color(fg))
            backgroundTintList = ColorStateList.valueOf(a.color(bg))
        }
        v.findViewById<FrameLayout>(R.id.iconBg).backgroundTintList = ColorStateList.valueOf(a.color(bg))
        v.findViewById<ImageView>(R.id.icon).apply {
            setImageResource(iconFor(d))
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
        val waits = d.state == "pending" && snap?.enforce == true
        (v as MaterialCardView).apply {
            strokeWidth = if (waits) a.dp(2) else 0
            strokeColor = a.color(R.color.waiting)
            setOnClickListener { a.openSub(DataPage(a, d.mac, this@DevicesPage)) }
        }
        v.findViewById<View>(R.id.actions).visibility = if (waits && a.can("devices")) View.VISIBLE else View.GONE
        v.findViewById<MaterialButton>(R.id.approve).setOnClickListener { a.act("Approved") { a.api.approve(d.mac) } }
        v.findViewById<MaterialButton>(R.id.block).setOnClickListener { a.act("Blocked") { a.api.block(d.mac) } }
        v.findViewById<MaterialButton>(R.id.only).apply {
            visibility = if (waits && d.only != null && a.can("devices")) View.VISIBLE else View.GONE
            setOnClickListener { a.confirm("Try ${d.label} with internet only?", OnlyNet.NOTE, "Internet only") { OnlyNet.approve(a, d) } }
        }
        val old = before(d)
        v.findViewById<MaterialButton>(R.id.same).apply {
            visibility = if (old != null) View.VISIBLE else View.GONE
            text = old?.let { "Is it ${it.label} with a new MAC?" }
            setOnClickListener { old?.let { o -> SameDevice.ask(a, d, o) } }
        }
    }

    /** What a new device probably was before it changed its MAC, for who may move it. */
    fun before(d: Device) = if (a.can("devices")) d.sameAs?.let { find(it) } else null

    /** Something to do with a device: [group] is its heading on the device's page, none for the buttons at the top. */
    class Action(val group: String, val title: String, val now: String?, val run: () -> Unit)

    /** Everything this person can do with a device, for its page. */
    fun actions(d: Device): List<Action> = buildList {
        fun add(group: String, title: String, now: String? = null, run: () -> Unit) { add(Action(group, title, now, run)) }
        val devices = a.can("devices"); val limits = a.can("limits"); val internet = a.can("internet")
        if (devices && d.state != "approved") add("", "Approve") { a.act("Approved") { a.api.approve(d.mac) } }
        if (devices && d.state == "pending" && d.only != null) add("", "Internet only") { a.confirm("Try ${d.label} with internet only?", OnlyNet.NOTE, "Internet only") { OnlyNet.approve(a, d) } }
        if (limits && d.state == "approved") {
            if (d.paused) add("", "Resume internet") { a.act("Internet resumed") { a.api.setPaused(d.mac, false) } }
            else add("", "Pause internet") { a.act("Internet paused") { a.api.setPaused(d.mac, true) } }
        }
        if (devices && d.state == "approved" && d.allowUntil > 0) add("", "Keep approved") { a.act("Approved for good") { a.api.approve(d.mac) } }
        if (devices && d.state != "blocked") add("", "Block") { a.act("Blocked") { a.api.block(d.mac) } }

        if (d.state == "approved" && limits) {
            add("Limits", "Speed limit", d.speed?.let { SpeedLimit.text(it) } ?: "None") { SpeedLimit.edit(a, d, snap?.offloading == true) }
            add("Limits", "Daily data limit", if (d.dayMb > 0) "${DataLimit.mbText(d.dayMb)} a day" else "None") { DataLimit.editDaily(a, d) }
            add("Limits", "Monthly data limit", if (d.limitMb > 0) "${formatBytes(limitUsed[d.mac] ?: 0)} of ${DataLimit.trimGb(d.limitMb)} GB used" else "None") {
                DataLimit.edit(a, d, limitUsed[d.mac] ?: usage[d.mac]?.let { it.down + it.up })
            }

            if (d.blocks != null) add("Family", "Family profile", d.profileName ?: "None") { Family.pickProfile(a, d) }
            add("Family", "Bedtime schedule", d.schedule?.let { "Off ${it.from}–${it.to}" } ?: "None") { schedule(d) }
            if (d.blocks != null) add("Family", "Blocked sites", Family.blockText(d.blocks, null)) { Family.editDeviceBlocks(a, d) }
        }
        if (d.state == "approved" && d.timeline != null && a.can("sites"))
            add("Family", "Timeline", if (d.timeline) "Which site or app, when, and how much" else "Off") { a.openSub(TimelinePage(a, d.label, d.mac, null)) }
        if (internet) {
            if (d.state == "approved") add("Network", "Internet through", d.vpnName?.let { "VPN: $it" } ?: "The normal connection") { Vpn.pickFor(a, d) }
            if (d.ip.isNotEmpty()) add("Network", "Always give it ${d.ip}", "A fixed address, for port forwarding and the like") {
                a.act("Fixed address saved") { a.api.post("fixed_add", JSONObject().put("mac", d.mac).put("ip", d.ip).put("name", d.label)) }
            }
        }
        if (!devices) return@buildList
        if (d.state == "approved" && d.only != null) add("Network", "Internet only",
            if (!d.only) "Off: it reaches your other devices" else if (snap?.onlyReady == false) "On, but not on the same WiFi yet: tap to fix" else "On: kept away from your other devices") {
            if (!d.only) OnlyNet.ask(a, d) else if (snap?.onlyReady == false) OnlyNet.wifi(a) else OnlyNet.lift(a, d)
        }
        if (d.only == true && snap?.onlyReady == false) add("Network", "Allow everything", "Ends internet only") { OnlyNet.lift(a, d) }
        add("Network", "Wake up", "Turns on a computer that is asleep (Wake-on-LAN)") { a.act("Wake signal sent") { a.api.wake(d.mac) } }

        if (d.state == "approved" && d.presence != null) add("Device", "Home or away alerts", if (d.presence) "On" + (snap?.presenceAfter?.let { ", away after $it min" } ?: "") else "Off") { presence(d) }
        add("Device", "Rename", d.label) { a.formDialog("Rename device", listOf(Triple("Name", d.name, TEXT))) { (n) -> a.act("Renamed") { a.api.rename(d.mac, n) } } }
        if (d.online && d.ip.isNotEmpty() && internet) add("Network", "Open its page", "The settings page of a printer, camera or storage box, also from away") { DeviceWeb.find(a, d) }
        if (d.online && a.can("owner")) add("Network", "Find it", "Warmer or colder, while you walk with this phone") { a.openSub(FindPage(a, d.mac, d.label)) }
        val guess = DeviceTypes.of(a, d)
        if (d.canKind) add("Device", "Kind of device", listOf(guess.text, guess.why).filter { it.isNotEmpty() }.joinToString("\n")) { DeviceTypes.pick(a, d) }
        listOf("maker", "model").mapNotNull { k -> d.said?.optString(k)?.takeIf { it.isNotEmpty() } }.distinct().joinToString(" ").takeIf { it.isNotEmpty() }?.let { m ->
            add("Device", "Model", m) { a.info(d.label, "It calls itself \"$m\" on your network.") }
        }
        if (d.canMove && SameDevice.choices(d, known).isNotEmpty())
            add("Device", "It had another MAC before", "Take over the settings and data use of an old entry") { SameDevice.pick(a, d, known) }
        if (MacFilter.isRandom(d.mac)) add("Device", "Private MAC address", "How to keep it the same") { SameDevice.tip(a) }
        add("Device", "Forget", "Takes it off the list; it's new again when it comes back") { a.closeSub(); a.act("Forgotten") { a.api.forget(d.mac) } }
    }

    private fun presence(d: Device) {
        val on = d.presence == true
        val after = snap?.presenceAfter
        if (on && after != null) {
            MaterialAlertDialogBuilder(a).setTitle("Home or away alerts")
                .setTiles(arrayOf("Counts as away after $after minutes\nFor every device with these alerts", "Turn off for ${d.label}")) { _, i -> if (i == 0) pickAfter(after) else askPresence(d) }
                .setNegativeButton("Close", null).show()
        } else askPresence(d)
    }

    private fun pickAfter(now: Int) {
        val all = listOf(3, 5, 10, 15)
        MaterialAlertDialogBuilder(a).setTitle("Away after")
            .setTiles(all.map { m -> "$m minutes" + (if (m == now) "  ✓" else "") + when (m) {
                3 -> "\nFastest. A sleeping phone can be reported as gone by mistake"; 15 -> "\nFor phones that drop off the WiFi while they sleep"; else -> "" } }.toTypedArray()) { _, i ->
                a.act("Saved") { a.api.post("presence_set", JSONObject().put("minutes", all[i])) }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun askPresence(d: Device) {
        val on = d.presence == true
        a.confirm(if (on) "Turn off alerts for ${d.label}?" else "Tell you when ${d.label} comes home or leaves?",
            if (on) "You no longer get a notification when it joins or leaves your network."
            else ("You get a notification when it joins your network, and about ${snap?.presenceAfter ?: 10} minutes after it left. " +
                "The people who use it should know about this.\n\n" +
                (if (MacFilter.isRandom(d.mac)) "It uses a private MAC address. If the phone changes it, Doorman sees a new device: this stops until you say it's the same one.\n\n" else "") +
                (if (Prefs(a).run { alertsOn && current?.paused != true }) "" else "Background alerts are off for this router: turn them on in Router → Alerts, or you only see it on Home.")).trim(),
            if (on) "Turn off" else "Turn on") {
            a.act(if (on) "Alerts off" else "Alerts on") { a.api.post("device_set", JSONObject().put("mac", d.mac).put("presence", !on)) }
        }
    }

    private fun schedule(d: Device) = Family.pickSchedule(a, d.label, d.schedule) { s ->
        a.act(if (s == null) "Schedule removed" else "Schedule saved") { a.api.setSchedule(d.mac, s) }
    }

    fun iconFor(d: Device): Int = DeviceTypes.of(a, d).kind.icon
}
