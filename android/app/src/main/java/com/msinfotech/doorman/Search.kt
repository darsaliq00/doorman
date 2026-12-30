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
    /**
     * One thing to find. Picking it runs [open], or goes to [tab] and shows
     * the row, heading or button that starts with [at], in this [part] of the Router tab.
     * [who]: the permission it takes (Rights), any one of them if there are more, "owner", or none.
     */
    private class Item(
        val title: String, val tab: Int, val words: String, val who: String = "",
        val at: String = title, val popular: Boolean = false, val part: String = "", val open: ((MainActivity) -> Unit)? = null,
    )

    private fun tabName(tab: Int) = when (tab) {
        R.id.tab_home -> "Home"; R.id.tab_devices -> "Devices"; R.id.tab_wifi -> "WiFi"; R.id.tab_store -> "Store"; else -> "Router"
    }

    private val ITEMS: List<Item> = run {
        val home = R.id.tab_home; val devices = R.id.tab_devices; val wifi = R.id.tab_wifi; val router = R.id.tab_router
        listOf(
            Item("Connection health", home, "ping latency packet loss drops graph isp", at = "Connection"),
            Item("Network map", home, "topology live speed devices routers mesh cable access point switch port") { it.openSub(NetMapPage(it)) },
            Item("Outages", home, "internet down log power cut history provider isp downtime", popular = true) { it.openSub(OutagesPage(it)) },
            Item("Report for ISP", home, "packet loss complaint provider"),
            Item("Game mode", home, "gaming lag ping console priority"),
            Item("Reboot", home, "restart router", "restart") { it.reboot() },

            Item("Protect network", devices, "approve new devices unknown security enforce block"),
            Item("Family", devices, "homework school child kids profile parental control pause bedtime schedule block youtube tiktok games sites extra bonus more time screen time limit safe search adult timeline history alerts", popular = true) { it.openSub(FamilyPage(it)) },
            Item("MAC filter", devices, "allow block list address whitelist blacklist") { MacFilter.open(it) },
            Item("Data use", devices, "graph history usage traffic download upload top sites apps websites month day", popular = true) { a ->
                a.devicesPage?.let { a.openSub(DataPage(a, null, it)) }
            },

            Item("WiFi doctor", wifi, "signal weak slow channel scan") { WifiDoctor.open(it) },
            Item("Mesh WiFi", wifi, "second router extender repeater range 802.11s add node coverage", popular = true) {
                it.startActivity(Intent(it, MeshActivity::class.java))
            },
            Item("Change WiFi name", wifi, "ssid rename network", "wifi") { it.wifiPage?.find("Change name") },
            Item("Change WiFi password", wifi, "key wpa security", "wifi", popular = true) { it.wifiPage?.find("Change password") },
            Item("Share WiFi with QR", wifi, "code guest scan connect", "wifi") { it.wifiPage?.find("Share with QR") },
            Item("Hidden WiFi", wifi, "hide ssid invisible", "wifi") { it.wifiPage?.find("Hidden") },
            Item("Guest WiFi", wifi, "visitors friends timer isolate", popular = true) { a -> a.wifiPage?.let { a.openPart(wifi, it.guest(), "") } },
            Item("Login page for guests", wifi, "captive portal hotspot code welcome voucher") { Portal.open(it) },
            Item("Visitor cards", wifi, "guest pass passes voucher temporary password hours qr code expire who came", "guest") { it.openSub(WifiKeysPage(it, true)) },
            Item("Passwords per person", wifi, "own wifi password each user remove one psk", "wifi") { it.openSub(WifiKeysPage(it, false)) },
            Item("Copy WiFi to access points", wifi, "same name password all routers sync ap roaming", "wifi") { it.openSub(WifiCopyPage(it)) },
            Item("Best channel", wifi, "scan quiet interference neighbours slow", "wifi") { WifiDoctor.scan(it) },
            Item("House map", wifi, "floor plan rooms picture heatmap coverage access point where walk test") { it.openSub(HouseMapPage(it)) },
            Item("WiFi radar", wifi, "device signal weak far near dots picture distance", popular = true) { it.openSub(RadarPage(it)) },
            Item("Room radar", wifi, "which room phone where locate stranger unknown device who intruder neighbour find", "owner", popular = true) { it.openSub(RoomRadarPage(it)) },
            Item("Teach the rooms", wifi, "room radar learn fingerprint walk", "owner") { it.openSub(TeachPage(it)) },
            Item("Find the router", wifi, "radar direction compass where access point locate") { it.openSub(RadarPage(it, RadarPage.FIND)) },
            Item("WiFi around you", wifi, "radar neighbours networks nearby channel scan ssid list") { it.openSub(RadarPage(it, RadarPage.AROUND)) },
            Item("WiFi walk test", wifi, "room signal strength speed dead spot heatmap coverage weak access point where", popular = true) { it.openSub(WalkPage(it)) },
            Item("Best channel by itself at night", wifi, "automatic quiet channel optimise", "wifi", at = "Best channel by itself"),
            Item("New guest password", wifi, "automatic change rotate weekly monthly", "guest") { a -> a.wifiPage?.let { a.openPart(wifi, it.guest(), "New guest password") } },
            Item("WiFi channel", wifi, "width mhz interference radio 2.4 5 ghz", "wifi") { it.wifiPage?.find("Channel", ofRadio = true) },
            Item("One WiFi name for 2.4 and 5 GHz", wifi, "band steering roaming merge same ssid"),
            Item("Restart WiFi", wifi, "reset radio", "restart wifi") { it.restartWifi() },

            Item("Interfaces", router, "wan lan bridge port network restart", at = "Interfaces") { Interfaces.open(it) },
            Item("Ports and cables", router, "lan port socket cable ethernet speed 100 mbps errors loop switch vlan mirror trunk uplink turn off blink name limit cameras", popular = true) { it.openSub(PortsPage(it)) },
            Item("DNS", router, "cloudflare google adguard 1.1.1.1 8.8.8.8 encrypted doh https private lookups names resolver") { it.openSub(DnsPage(it)) },
            Item("Speed tests", router, "history graph every night automatic speedtest isp slow results") { it.openSub(SpeedsPage(it)) },
            Item("Holiday mode", router, "vacation away travel trip absent house empty") { it.openSub(HolidayPage(it)) },
            Item("Network guard", router, "strange upload camera hacked smart device second router dhcp server rogue security") { a -> a.devicesPage?.let { a.openSub(GuardPage(a, it)) } },
            Item("Cast between networks", router, "chromecast airplay printer tv speaker iot mdns ssdp bonjour avahi reflector") { it.openSub(CastPage(it)) },
            Item("House sheet", router, "print pdf guests babysitter wifi qr instructions emergency") { it.openSub(HouseSheetPage(it)) },
            Item(WidgetsPage.TITLE, router, "widget home screen launcher who's home data kids guest qr plugs") { it.openSub(WidgetsPage(it)) },
            Item("Quick buttons", router, "tile quick settings pull down pause kids guest game") { it.openSub(QuickButtonsPage(it)) },
            Item("NFC sticker for guests", wifi, "tag tap join wifi write", "guest") { a -> a.wifiPage?.let { a.openPart(wifi, it.guest(), "NFC sticker") } },
            Item("Try a device with internet only", devices, "isolate quarantine new gadget untrusted") { it.openTab(devices, R.id.chipAll) },
            Item("Programs", router, "services start stop restart daemon init.d", "system") { it.openSub(ProgramsPage(it)) },
            Item("Smart plugs and lights", router, "tasmota shelly wled bulb lamp socket outlet switch timer smart home iot") { it.openSub(SmartPage(it)) },
            Item("Split the internet bill", router, "share cost money flatmates roommates pay per person data use") { it.openSub(BillPage(it)) },
            Item("VPN for a whole WiFi", router, "wireguard network ssid pi second wifi surfshark nord proton", "internet") { Networks.open(it) },
            Item("Downloads", router, "usb disk drive file link save fetch torrent iso", "system") { it.openSub(LoadsPage(it)) },
            Item("Open the page of a device", devices, "printer camera nas web interface settings remote away") { it.openTab(devices, R.id.chipAll) },
            Item("Networks", router, "vlan iot cameras separate subnet") { Networks.open(it) },
            Item("Internet connection", router, "wan pppoe dhcp static isp cable access point") { Internet.open(it) },
            Item("Backup internet", router, "failover dual wan second usb modem phone hotspot 4g 5g lte", popular = true) { Failover.open(it) },
            Item("VPN", router, "wireguard tunnel privacy country kill switch", popular = true) { Vpn.open(it) },
            Item("Quick setup", router, "wizard start guide", "internet") { QuickSetup.start(it) },
            Item("DHCP server", router, "ip addresses give out", "internet", part = RouterPage.ADDRESSES),
            Item("Router address", router, "ip lan 192.168 netmask subnet", part = RouterPage.ADDRESSES),
            Item("Addresses given out", router, "dhcp range pool lease time", part = RouterPage.ADDRESSES),
            Item("Fixed addresses", router, "static lease reserve ip dhcp", part = RouterPage.ADDRESSES),
            Item("Port forwarding", router, "open port nat game server upnp", "internet", at = "Add port forward", popular = true, part = RouterPage.PORTS),
            Item("Lights", router, "led colour brightness night port", part = RouterPage.LIGHTS),
            Item("Firmware", router, "upgrade openwrt version owut sysupgrade", part = RouterPage.FIRMWARE),
            Item("Backup settings", router, "save restore file configuration", "system", at = "Save settings", part = RouterPage.FIRMWARE),
            Item("Automatic backup", router, "weekly save restore settings upgrade", "system", part = RouterPage.FIRMWARE),
            Item("Dynamic DNS", router, "ddns duckdns no-ip name address cgnat public ip") { Ddns.open(it) },
            Item("Open port check", router, "security risky telnet scan cameras vulnerable", "tests logs") { Ports.open(it) },
            Item("Weekly report", router, "sunday summary data devices outages") { Weekly.open(it) },
            Item("Ping", router, "test site answer latency", "tests", part = RouterPage.DIAGNOSTICS),
            Item("Speed limit for a device", router, "slow throttle temporary evening hour bandwidth cap download upload mbps per device") { it.openTab(R.id.tab_devices, R.id.chipAll) },
            Item("Traceroute", router, "path hops", "tests", part = RouterPage.DIAGNOSTICS),
            Item("Speed test", router, "bandwidth mbps fast slow", "tests", popular = true, part = RouterPage.DIAGNOSTICS),
            Item("Lag under load", router, "bufferbloat grade test ping games calls", at = "Bufferbloat", part = RouterPage.LAG),
            Item("SQM", router, "smart queue cake qos speed limit bufferbloat", part = RouterPage.LAG),
            Item("Ad blocking", router, "adblock adguard home dns ads trackers filter", at = "Ad blocking (", part = RouterPage.ADBLOCK),
            Item("USB", router, "drive disk file sharing samba media tv dlna", part = RouterPage.LIGHTS),
            Item("People", router, "users admin helper viewer invite family share access permission role", "owner") { it.openSub(PeoplePage(it)) },
            Item("Schedules", router, "weekly restart timer night automatic") { Schedules.open(it) },
            Item("Reconnect the internet", router, "pppoe redial new ip address wan isp 24 hours session", "restart internet") { Reconnect.ask(it) },
            Item("Alerts sent by the router", router, "ntfy telegram discord webhook push notification bot channel", "system", popular = true) { it.openSub(RouterAlertsPage(it)) },
            Item("Activity log", router, "history who changed undo") { Manage.activity(it) },
            Item("Background alerts", router, "notifications battery instant") { it.backgroundAlerts() },
            Item("Pause a router", router, "stop watching background retry unreachable second on demand battery") { Routers.watching(it) },
            Item("Alerts", router, "notifications sound mute") { Manage.alerts(it) },
            Item("Home or away alerts", devices, "presence came home left arrived notification phone") { it.openTab(devices, R.id.chipAll) },
            Item("Theme", router, "light dark mode night day pitch black amoled oled system colours colors look appearance style snow winter christmas") { a -> a.openTab(router); a.openSub(LookPage(a)) },
            Item("Routers", router, "switch add another") { Routers.pick(it) },
            Item("Router status", router, "processor cpu memory ram storage disk temperature hot uptime load busy health", popular = true) { a ->
                a.openTab(router); a.openSub(StatusPage(a))
            },
            Item("System log", router, "syslog logread messages errors warnings kernel events", "logs") { a -> a.openTab(router); a.openSub(LogPage(a)) },
            Item("Router check", router, "doctor missing support problems fix", part = RouterPage.DIAGNOSTICS),
            Item("Terminal", router, "ssh shell command line root console", "terminal") { TerminalActivity.open(it) },
            Item("Doorman in the browser", router, "web app computer pc laptop doorman.lan console install") { WebApp.open(it) },
            Item("Router settings (LuCI)", router, "openwrt web advanced", "terminal"),
            Item("App lock", router, "fingerprint face pin security"),
            Item("App settings", router, "token address tailscale connection install doorman web") { it.startActivity(Intent(it, SetupActivity::class.java)) },
            Item("Check for updates", router, "doorman new version upgrade app") { Updater.checkNow(it) },
            Item("Update the router with the app", router, "automatic update package offline", "doorman", part = RouterPage.ON_ROUTER),
            Item("Install router package from file", router, "apk ipk manual update", "doorman", part = RouterPage.ON_ROUTER),
            Item("Send diagnostics", router, "bug report problem help", "logs", part = RouterPage.DIAGNOSTICS),
            Item("Community", router, "telegram discord chat group help contact") { Support.community(it) },
            Item("Support Doorman", router, "donate coffee upi") { Support.pick(it) },
            Item("About Doorman", router, "version licenses what's new changelog") { it.startActivity(Intent(it, AboutActivity::class.java)) },
            Item("Remove Doorman from this router", router, "uninstall delete", "owner", part = RouterPage.ON_ROUTER),
        )
    }

    /** Lower-case words; "Wi-Fi" and "WiFi" are the same. Words match from their start ("port" isn't in "report"). */
    private fun words(s: String) = s.lowercase().replace("wi-fi", "wifi").split(Regex("[^\\p{L}\\p{N}.]+")).filter { it.isNotEmpty() }

    // Nobody but the owner has a permission called "owner".
    private fun allowed(r: Rights) = ITEMS.filter { it.who.isEmpty() || r.can(*it.who.split(' ').toTypedArray()) }

    // --- For the favourites on Home ---

    fun titles(r: Rights): List<String> = allowed(r).map { it.title }

    fun icon(title: String): Int = ITEMS.firstOrNull { it.title == title }?.let(::iconOf) ?: R.drawable.ic_router

    fun run(a: MainActivity, title: String) {
        allowed(a.rights).firstOrNull { it.title == title }?.let { it.open?.invoke(a) ?: a.goTo(it.tab, it.at, it.part) }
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
    private fun find(q: String, r: Rights): List<Item> {
        val mine = allowed(r)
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
        Look.apply(dlg.context)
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
            val items = find(q, a.rights)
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
                            icon = a.devicesPage?.iconFor(d), onClick = go { a.openDevice(d.mac) })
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
            androidx.core.view.WindowCompat.getInsetsController(w, w.decorView).isAppearanceLightStatusBars = !Look.dark(a)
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
