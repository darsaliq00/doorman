package com.msinfotech.doorman

import android.app.Dialog
import android.content.Intent
import android.text.Editable
import android.text.TextWatcher
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.LinearLayout
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import kotlinx.coroutines.launch

/**
 * The search button in the title bar: finds settings and features by name or
 * by what they're for, devices, and packages (through the Store).
 */
object Search {
    private const val CHANGE = 1      // hidden from viewers
    private const val OWNER = 2       // the owner only

    /**
     * One thing to find. Picking it runs [open], or goes to [tab] and shows
     * the row, heading or button that starts with [at], in this [part] of the Router tab.
     */
    private class Item(
        val title: String, val tab: Int, val words: String, val who: Int = 0,
        val at: String = title, val popular: Boolean = false, val part: String = "", val open: ((MainActivity) -> Unit)? = null,
    )

    private fun tabName(tab: Int) = when (tab) {
        R.id.tab_home -> "Home"; R.id.tab_devices -> "Devices"; R.id.tab_wifi -> "WiFi"; R.id.tab_store -> "Store"; else -> "Router"
    }

    private val ITEMS: List<Item> = run {
        val home = R.id.tab_home; val devices = R.id.tab_devices; val wifi = R.id.tab_wifi; val router = R.id.tab_router
        listOf(
            Item("Connection health", home, "ping latency packet loss drops graph isp", at = "Connection"),
            Item("Network map", home, "topology live speed devices routers mesh cable") { it.openSub(NetMapPage(it)) },
            Item("Outages", home, "internet down log power cut history provider isp downtime", popular = true) { it.openSub(OutagesPage(it)) },
            Item("Report for ISP", home, "packet loss complaint provider"),
            Item("Game mode", home, "gaming lag ping console priority"),
            Item("Reboot", home, "restart router", CHANGE) { it.reboot() },

            Item("Protect network", devices, "approve new devices unknown security enforce block"),
            Item("Family", devices, "child kids profile parental control pause bedtime schedule block youtube tiktok games sites extra bonus more time", popular = true) { it.openSub(FamilyPage(it)) },
            Item("MAC filter", devices, "allow block list address whitelist blacklist") { MacFilter.open(it) },
            Item("Data use", devices, "graph history usage traffic download upload top sites apps websites month day", popular = true) { a ->
                a.devicesPage?.let { a.openSub(DataPage(a, null, it)) }
            },

            Item("WiFi doctor", wifi, "signal weak slow channel scan") { WifiDoctor.open(it) },
            Item("Mesh WiFi", wifi, "second router extender repeater range 802.11s add node coverage", popular = true) {
                it.startActivity(Intent(it, MeshActivity::class.java))
            },
            Item("Change WiFi name", wifi, "ssid rename network", CHANGE) { it.wifiPage?.find("Change name") },
            Item("Change WiFi password", wifi, "key wpa security", CHANGE, popular = true) { it.wifiPage?.find("Change password") },
            Item("Share WiFi with QR", wifi, "code guest scan connect", CHANGE) { it.wifiPage?.find("Share with QR") },
            Item("Hidden WiFi", wifi, "hide ssid invisible", CHANGE) { it.wifiPage?.find("Hidden") },
            Item("Guest WiFi", wifi, "visitors friends timer isolate", popular = true) { a -> a.wifiPage?.let { a.openPart(wifi, it.guest(), "") } },
            Item("Login page for guests", wifi, "captive portal hotspot code welcome voucher") { Portal.open(it) },
            Item("Best channel", wifi, "scan quiet interference neighbours slow", CHANGE) { WifiDoctor.scan(it) },
            Item("New guest password", wifi, "automatic change rotate weekly monthly", CHANGE) { a -> a.wifiPage?.let { a.openPart(wifi, it.guest(), "New guest password") } },
            Item("WiFi channel", wifi, "width mhz interference radio 2.4 5 ghz", CHANGE) { it.wifiPage?.find("Channel", ofRadio = true) },
            Item("One WiFi name for 2.4 and 5 GHz", wifi, "band steering roaming merge same ssid"),
            Item("Restart WiFi", wifi, "reset radio", CHANGE) { it.restartWifi() },

            Item("Interfaces", router, "wan lan bridge port network restart", at = "Interfaces") { Interfaces.open(it) },
            Item("Networks", router, "vlan iot cameras separate subnet") { Networks.open(it) },
            Item("Internet connection", router, "wan pppoe dhcp static isp cable access point") { Internet.open(it) },
            Item("Backup internet", router, "failover dual wan second usb modem phone hotspot 4g 5g lte", popular = true) { Failover.open(it) },
            Item("VPN", router, "wireguard tunnel privacy country kill switch", popular = true) { Vpn.open(it) },
            Item("Quick setup", router, "wizard start guide") { QuickSetup.start(it) },
            Item("DHCP server", router, "ip addresses give out", CHANGE, part = RouterPage.ADDRESSES),
            Item("Router address", router, "ip lan 192.168 netmask subnet", part = RouterPage.ADDRESSES),
            Item("Addresses given out", router, "dhcp range pool lease time", part = RouterPage.ADDRESSES),
            Item("Fixed addresses", router, "static lease reserve ip dhcp", part = RouterPage.ADDRESSES),
            Item("Port forwarding", router, "open port nat game server upnp", at = "Add port forward", popular = true, part = RouterPage.PORTS),
            Item("Lights", router, "led colour brightness night port", part = RouterPage.LIGHTS),
            Item("Firmware", router, "upgrade openwrt version owut sysupgrade", part = RouterPage.FIRMWARE),
            Item("Backup settings", router, "save restore file configuration", at = "Save settings", part = RouterPage.FIRMWARE),
            Item("Automatic backup", router, "weekly save restore settings upgrade", CHANGE, part = RouterPage.FIRMWARE),
            Item("Dynamic DNS", router, "ddns duckdns no-ip name address cgnat public ip") { Ddns.open(it) },
            Item("Open port check", router, "security risky telnet scan cameras vulnerable", CHANGE) { Ports.open(it) },
            Item("Weekly report", router, "sunday summary data devices outages") { Weekly.open(it) },
            Item("Ping", router, "test site answer latency", part = RouterPage.DIAGNOSTICS),
            Item("Speed limit for a device", router, "slow throttle temporary evening hour bandwidth cap download upload mbps per device") { it.openTab(R.id.tab_devices, R.id.chipAll) },
            Item("Traceroute", router, "path hops", part = RouterPage.DIAGNOSTICS),
            Item("Speed test", router, "bandwidth mbps fast slow", popular = true, part = RouterPage.DIAGNOSTICS),
            Item("Lag under load", router, "bufferbloat grade test ping games calls", at = "Bufferbloat", part = RouterPage.LAG),
            Item("SQM", router, "smart queue cake qos speed limit bufferbloat", part = RouterPage.LAG),
            Item("Ad blocking", router, "adblock adguard home dns ads trackers filter", at = "Ad blocking (", part = RouterPage.ADBLOCK),
            Item("USB", router, "drive disk file sharing samba media tv dlna", part = RouterPage.LIGHTS),
            Item("People", router, "users admin viewer invite family share access", OWNER) { Manage.people(it) },
            Item("Schedules", router, "weekly restart timer night automatic") { Schedules.open(it) },
            Item("Activity log", router, "history who changed undo") { Manage.activity(it) },
            Item("Background alerts", router, "notifications battery instant") { it.backgroundAlerts() },
            Item("Alerts", router, "notifications sound mute") { Manage.alerts(it) },
            Item("Home or away alerts", devices, "presence came home left arrived notification phone") { it.openTab(devices, R.id.chipAll) },
            Item("Light or dark", router, "theme mode night day look colours appearance") { a -> a.routerPage?.pickLook() },
            Item("Routers", router, "switch add another") { Routers.pick(it) },
            Item("Router status", router, "processor cpu memory ram storage disk temperature hot uptime load busy health", popular = true) { a ->
                a.openTab(router); a.openSub(StatusPage(a))
            },
            Item("System log", router, "syslog logread messages errors warnings kernel events", CHANGE) { a -> a.openTab(router); a.openSub(LogPage(a)) },
            Item("Router check", router, "doctor missing support problems fix", part = RouterPage.DIAGNOSTICS),
            Item("Terminal", router, "ssh shell command line root console", CHANGE) { TerminalActivity.open(it) },
            Item("Doorman in the browser", router, "web app computer pc laptop doorman.lan console install") { WebApp.open(it) },
            Item("Router settings (LuCI)", router, "openwrt web advanced", CHANGE),
            Item("App lock", router, "fingerprint face pin security"),
            Item("App settings", router, "token address tailscale connection install doorman web") { it.startActivity(Intent(it, SetupActivity::class.java)) },
            Item("Check for updates", router, "doorman new version upgrade app") { Updater.checkNow(it) },
            Item("Update the router with the app", router, "automatic update package offline", OWNER, part = RouterPage.ON_ROUTER),
            Item("Install router package from file", router, "apk ipk manual update", OWNER, part = RouterPage.ON_ROUTER),
            Item("Send diagnostics", router, "bug report problem help", CHANGE, part = RouterPage.DIAGNOSTICS),
            Item("Community", router, "telegram discord chat group help contact") { Support.community(it) },
            Item("Support Doorman", router, "donate coffee upi") { Support.pick(it) },
            Item("About Doorman", router, "version licenses what's new changelog") { it.startActivity(Intent(it, AboutActivity::class.java)) },
            Item("Remove Doorman from this router", router, "uninstall delete", OWNER, part = RouterPage.ON_ROUTER),
        )
    }

    /** Lower-case words; "Wi-Fi" and "WiFi" are the same. Words match from their start ("port" isn't in "report"). */
    private fun words(s: String) = s.lowercase().replace("wi-fi", "wifi").split(Regex("[^\\p{L}\\p{N}.]+")).filter { it.isNotEmpty() }

    private fun allowed(role: String) = ITEMS.filter { it.who == 0 || role == "owner" || (it.who == CHANGE && role != "viewer") }

    // --- For the favourites on Home ---

    fun titles(role: String): List<String> = allowed(role).map { it.title }

    fun icon(title: String): Int = ITEMS.firstOrNull { it.title == title }?.let(::iconOf) ?: R.drawable.ic_router

    fun run(a: MainActivity, title: String) {
        allowed(a.role).firstOrNull { it.title == title }?.let { it.open?.invoke(a) ?: a.goTo(it.tab, it.at, it.part) }
    }

    /** For items that no settings row with an icon stands for. */
    private val ICONS = mapOf(
        "Connection health" to R.drawable.ic_m_health_and_safety, "Outages" to R.drawable.ic_m_history,
        "Report for ISP" to R.drawable.ic_m_description, "Game mode" to R.drawable.ic_m_speed,
        "Reboot" to R.drawable.ic_m_power_settings_new, "Protect network" to R.drawable.ic_m_lock,
        "WiFi doctor" to R.drawable.ic_m_health_and_safety, "Guest WiFi" to R.drawable.ic_m_group,
        "Restart WiFi" to R.drawable.ic_m_update, "Firmware" to R.drawable.ic_m_system_update,
        "Fixed addresses" to R.drawable.ic_m_push_pin, "Port forwarding" to R.drawable.ic_m_swap_horiz,
        "Lights" to R.drawable.ic_m_lightbulb, "Speed test" to R.drawable.ic_m_speed,
        "Lag under load" to R.drawable.ic_m_timer, "Ad blocking" to R.drawable.ic_m_block)

    private fun iconOf(i: Item): Int = RowIcon.of(i.title)?.drawable ?: ICONS[i.title] ?: RowIcon.of(i.at)?.drawable ?: tabIcon(i.tab)

    /** Items with every word of [q], the best matches first. */
    private fun find(q: String, role: String): List<Item> {
        val mine = allowed(role)
        val words = words(q)
        if (words.isEmpty()) return mine.filter { it.popular }
        return mine.filter { i -> val hay = " " + words("${i.title} ${i.words} ${tabName(i.tab)}").joinToString(" "); words.all { " $it" in hay } }
            .sortedBy { i ->
                val t = " " + words(i.title).joinToString(" ")
                when { t.startsWith(" " + words[0]) -> 0; words.all { " $it" in t } -> 1; else -> 2 }
            }
    }

    private fun findDevices(q: String, a: MainActivity): List<Device> {
        val words = words(q)
        if (words.isEmpty()) return emptyList()
        return a.devicesPage?.known.orEmpty().filter { d ->
            val hay = listOf(d.label, d.hostname, d.ip, d.mac, d.mac.replace(":", ""), Vendors.of(a, d.mac) ?: "").joinToString(" ").lowercase()
            q.lowercase().split(' ').all { it in hay }
        }.sortedBy { !it.online }
    }

    fun open(a: MainActivity) {
        val dlg = Dialog(a, R.style.Theme_DeviceGuard)
        val results = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(a.dp(12), 0, a.dp(12), a.dp(24))
        }
        val box = TextInputLayout(a, null, com.google.android.material.R.attr.textInputOutlinedStyle).apply {
            hint = "Settings, devices, packages"
            setStartIconDrawable(R.drawable.ic_search_24)
            endIconMode = TextInputLayout.END_ICON_CLEAR_TEXT
            setPadding(a.dp(16), a.dp(4), a.dp(16), a.dp(4))
        }
        val field = TextInputEditText(box.context).apply {
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
        }
        box.addView(field)

        fun show() {
            val q = field.text?.toString().orEmpty().trim()
            results.removeAllViews()
            fun go(run: () -> Unit): () -> Unit = { dlg.dismiss(); run() }
            val found = findDevices(q, a).take(6)
            val items = find(q, a.role)
            if (items.isNotEmpty()) {
                results.sectionTitle(if (q.isEmpty()) "Often used" else "Settings")
                results.card {
                    items.take(12).forEach { i ->
                        row(i.title, tabName(i.tab), icon = iconOf(i),
                            onClick = go { i.open?.invoke(a) ?: a.goTo(i.tab, i.at, i.part) })
                    }
                }
            }
            if (found.isNotEmpty()) {
                results.sectionTitle("Devices")
                results.card {
                    found.forEach { d ->
                        row(d.label, listOf(if (d.online) "Online" else "Offline", d.ip).filter { it.isNotEmpty() }.joinToString(" · "),
                            icon = a.devicesPage?.iconFor(d, Vendors.of(a, d.mac)), onClick = go { a.openDevice(d.mac) })
                    }
                }
            }
            if (q.length >= 2) {
                results.sectionTitle("Store")
                results.card { row("Look for \"$q\" in the Store", "Packages your router can install", icon = R.drawable.ic_store, onClick = go { a.searchStore(q) }) }
            }
        }
        field.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, st: Int, c: Int, af: Int) {}
            override fun onTextChanged(s: CharSequence?, st: Int, b: Int, c: Int) {}
            override fun afterTextChanged(s: Editable?) = show()
        })
        field.setOnEditorActionListener { v, _, _ ->
            (a.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager)
                .hideSoftInputFromWindow(v.windowToken, 0)
            true
        }

        val match = ViewGroup.LayoutParams.MATCH_PARENT
        dlg.setContentView(LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            setBackgroundColor(a.color(R.color.page))
            addView(MaterialToolbar(a).apply {
                title = "Search"
                setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
                navigationContentDescription = "Back"
                setNavigationOnClickListener { dlg.dismiss() }
            })
            addView(box)
            addView(NestedScrollView(a).apply { addView(results) }, LinearLayout.LayoutParams(match, 0, 1f))
        })
        dlg.window?.let { w ->
            val night = a.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK == android.content.res.Configuration.UI_MODE_NIGHT_YES
            androidx.core.view.WindowCompat.getInsetsController(w, w.decorView).isAppearanceLightStatusBars = !night
        }
        dlg.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        // Gone when the app goes to the background, so the app lock covers everything.
        val closer = object : DefaultLifecycleObserver {
            override fun onStop(owner: LifecycleOwner) = dlg.dismiss()
        }
        a.lifecycle.addObserver(closer)
        dlg.setOnDismissListener { a.lifecycle.removeObserver(closer) }
        show()
        dlg.show()
        field.requestFocus()
        // Devices are known once the Devices tab has loaded: do that now if it hasn't.
        val page = a.devicesPage
        if (page != null && page.known.isEmpty()) a.lifecycleScope.launch {
            try { page.load(); if (dlg.isShowing) show() } catch (e: Exception) { }
        }
    }

    private fun tabIcon(tab: Int) = when (tab) {
        R.id.tab_home -> R.drawable.ic_home; R.id.tab_devices -> R.drawable.ic_dev_other; R.id.tab_wifi -> R.drawable.ic_wifi
        R.id.tab_store -> R.drawable.ic_store; else -> R.drawable.ic_router
    }
}
