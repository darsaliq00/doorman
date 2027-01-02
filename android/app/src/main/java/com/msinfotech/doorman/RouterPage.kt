package com.msinfotech.doorman

import android.content.Intent
import android.os.SystemClock
import android.util.Base64
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/** Router-wide settings and tools (the TR-069 side): LAN, ports, lights, firmware, backup, diagnostics. */
class RouterPage(a: MainActivity) : Page(a) {
    private var status: JSONObject? = null
    private var lan: JSONObject? = null
    private var leds: JSONObject? = null
    private var firmware: JSONObject? = null
    private var firmwareOn = ""        // the OpenWrt version when [firmware] was looked up
    private var nowOn: String? = null  // set once the router turned out to run another one
    private var bloat: JSONObject? = null
    private var adguard: JSONObject? = null
    private var usb: JSONObject? = null
    private var bloatHistory: List<JSONObject> = emptyList()

    /** The menu: short rows, with what's on right now. The settings themselves are in the [Part]s. */
    override suspend fun load() {
        // At the same time: each answer takes the router a moment.
        coroutineScope {
            val st = async { optional("router_status") }        // routers before 4.3.0 don't have it
            val ag = async { optional("adguard") { !it.has("error") || it.has("installed") } }
            val bl = async { optional("bloat") { true } }
            lan = a.api.get("lan")
            status = st.await(); a.isSwitch = status?.optJSONObject("features")?.optJSONObject("ports")?.optString("mode") == "switch"
            adguard = ag.await(); bloat = bl.await()
        }
    }

    private suspend fun optional(action: String, ok: (JSONObject) -> Boolean = { !it.has("error") }): JSONObject? =
        try { a.api.get(action).takeIf(ok) } catch (e: Exception) { null }

    /** A screen of the Router tab: its settings, opened from a row of the menu. */
    private inner class Part(override val title: String, private val fetch: suspend () -> Unit, private val draw: (LinearLayout) -> Unit) : SubPage(a) {
        override suspend fun load() = fetch()
        override fun render(root: LinearLayout) { errorCard(root); draw(root) }
    }

    /** The screen with this name (the search opens them too). */
    fun part(name: String): SubPage? = when (name) {
        STATUS -> StatusPage(a)
        LOOK -> LookPage(a)
        LOG -> LogPage(a)
        ADDRESSES -> Part(name, { lan = a.api.get("lan") }, ::addresses)
        PORTS -> Part(name, { lan = a.api.get("lan") }, ::forwards)
        ADBLOCK -> Part(name, {
            adguard = optional("adguard") { !it.has("error") || it.has("installed") } ?: throw IllegalStateException("no answer about AdGuard Home")
        }) { root ->
            if (adguard == null) root.card { row("No answer yet") } else AdGuard.card(a, root, adguard)
        }
        LAG -> Part(name, {
            bloat = a.api.get("bloat")
            bloatHistory = optional("bloat_history")?.optJSONArray("tests")?.objects().orEmpty()
        }, ::bloatCard)
        LIGHTS -> Part(name, { lan = a.api.get("lan"); leds = a.api.get("leds"); usb = optional("usb") }) { root -> lights(root); usbCard(root) }
        DIAGNOSTICS -> Part(name, {}, ::diagnostics)
        FIRMWARE -> Part(name, { forgetOldFirmware() }, ::firmwareAndBackup)
        ON_ROUTER -> Part(name, {}, ::onRouter)
        ALERTS -> Part(name, {}) { root ->
            root.card {
                row("Background alerts", if (Prefs(a).alertsOn) "On: instant alerts" else "Off: checks only when you open the app (saves battery)") { a.backgroundAlerts() }
                row("Pause a router", Routers.pausedText(a)) { Routers.watching(a) }
                row("Which alerts to show", "Turn off the kinds you don't need on this phone") { Manage.alerts(a) }
                if (a.can("system")) row("Alerts sent by the router", "To ntfy, Telegram or Discord, also while this phone sleeps") { a.openSub(RouterAlertsPage(a)) }
            }
            root.note("To hear when someone comes home or leaves, open their device in Devices and turn on \"Home or away alerts\".")
        }
        else -> null
    }

    private fun LinearLayout.part(name: String, subtitle: String) = row(name, subtitle) { part(name)?.let { a.openSub(it) } }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val owner = a.rights.owner

        val s = status; val on = s?.optJSONObject("features")
        s?.let { RouterStatus.card(a, root, it) { part(STATUS)?.let { p -> a.openSub(p) } } }

        if (!a.isSwitch) {
        root.sectionTitle("Internet")
        root.card {
            row("Internet connection", s?.optJSONObject("wan")?.let { w ->
                if (w.optBoolean("up")) "${protocol(w.optString("proto"))} · up ${formatDuration(w.optLong("uptime"))}" else "No connection"
            } ?: "Cable, PPPoE or WiFi") { Internet.open(a) }
            row("Backup internet", on?.optJSONObject("failover")?.let { f ->
                if (!f.optBoolean("on")) "Off"
                else if (f.optString("active") == "backup") "In use now: the main one is down"
                else if (f.optBoolean("ready")) "On, ready" else "On, but it doesn't answer"
            } ?: "Takes over when the main one fails") { Failover.open(a) }
            row("VPN", on?.optJSONObject("vpn")?.let { v ->
                val n = v.optInt("devices")
                when { v.optInt("count") == 0 -> "None"; v.optInt("on") == 0 -> "Off"
                    n == 0 -> "On, no devices use it"; else -> "$n device${if (n == 1) "" else "s"}" + if (v.optInt("connected") == 0) " · not connected" else "" }
            } ?: "WireGuard for chosen devices") { Vpn.open(a) }
            row("Dynamic DNS", on?.optJSONObject("ddns")?.let { d ->
                if (!d.optBoolean("on")) "Off" else if (!d.isNull("error")) "Problem: tap to see it" else d.optString("host").ifEmpty { "On" }
            } ?: "A name that leads to your home") { Ddns.open(a) }
            row("DNS", DnsPage.summary(on?.optJSONObject("dns"))) { a.openSub(DnsPage(a)) }
            row("Speed tests", SpeedsPage.summary(on?.optJSONObject("speed_test"))) { a.openSub(SpeedsPage(a)) }
            part(LAG, bloat?.let { b ->
                (if (b.optBoolean("none")) "Not tested yet" else "Grade ${b.optString("grade")}") +
                    if (b.optJSONObject("sqm")?.let { it.optBoolean("configured") && it.optBoolean("enabled") } == true) " · SQM on" else " · SQM off"
            } ?: "Bufferbloat test and SQM")
        }
        }

        root.sectionTitle(if (a.isSwitch) "This switch" else "Home network")
        root.card {
            row("Ports and cables", PortsPage.summary(on?.optJSONObject("ports"))) { a.openSub(PortsPage(a)) }
            if (a.isSwitch) return@card
            part(ADDRESSES, lan?.let { l ->
                val n = l.optJSONArray("fixed")?.length() ?: 0
                "${l.optString("ipaddr")} · $n fixed"
            } ?: "Router address, fixed addresses")
            part(PORTS, lan?.optJSONArray("forwards")?.objects()?.let { l ->
                if (l.isEmpty()) "No open ports" else "${l.count { it.optBoolean("enabled") }} of ${l.size} rule${if (l.size == 1) "" else "s"} on"
            } ?: "Open a port to a device at home")
            row("Networks", on?.takeIf { !it.isNull("networks") }?.optInt("networks")?.let { n ->
                if (n <= 1) "One, for everything" else "$n, kept apart"
            } ?: "Keep IoT, cameras, guests apart") { Networks.open(a) }
            row("Cast between networks", CastPage.summary(on?.optJSONArray("cast"))) { a.openSub(CastPage(a)) }
            row("Smart plugs and lights", "Tasmota, Shelly and WLED, without a cloud") { a.openSub(SmartPage(a)) }
            row("Interfaces", "Ports, bridges and VLANs") { Interfaces.open(a) }
            row("Network guard", GuardPage.summary(on?.optJSONObject("watch"))) { a.devicesPage?.let { a.openSub(GuardPage(a, it)) } }
            row("Holiday mode", HolidayPage.summary(on?.optJSONObject("holiday"))) { a.openSub(HolidayPage(a)) }
            part(ADBLOCK, adguard?.let { AdGuard.summary(it) } ?: "Block ads and trackers with AdGuard Home")
        }

        root.sectionTitle("Tools")
        root.card {
            if (a.can("terminal")) row("Terminal", "Command line on the router") { TerminalActivity.open(a) }
            if (a.can("terminal")) row("Router settings (LuCI)", "Full OpenWrt settings", icon = R.drawable.ic_tune) {
                a.startActivity(Intent(a, RouterActivity::class.java))
            }
            part(DIAGNOSTICS, if (a.isSwitch) "Ping, router check" else "Ping, speed test, router check")
            if (a.can("logs")) part(LOG, "What the router notes, with a search")
            row("Schedules", on?.takeIf { !it.isNull("schedules") }?.optInt("schedules")?.let { n -> if (n == 0) "None on" else "$n on" }
                ?: "Restart, guest WiFi, lag test") { Schedules.open(a) }
            if (a.can("system") && !a.isSwitch) row("Downloads", "The router saves files on its USB drive") { a.openSub(LoadsPage(a)) }
            if (a.can("system")) row("Programs", "What runs on the router: start, stop, restart") { a.openSub(ProgramsPage(a)) }
            if (!a.isSwitch) row("House sheet", "To print: WiFi with QR, what to do without internet") { a.openSub(HouseSheetPage(a)) }
            if (!a.isSwitch) row("Split the internet bill", "Who pays how much, by data use") { a.openSub(BillPage(a)) }
            if (!a.isSwitch) row("Weekly report", "Data, devices and outages") { Weekly.open(a) }
            row("Activity log", if (!a.rights.none) "Who changed what, with undo" else "Who changed what") { Manage.activity(a) }
        }

        root.sectionTitle("This router")
        root.card {
            part(FIRMWARE, "OpenWrt updates, save, restore")
            part(LIGHTS, "Router lights, share a USB drive")
            if (owner) row("People", on?.takeIf { !it.isNull("people") }?.optInt("people")?.let { n ->
                if (n == 0) "Only you use the app here" else "You and $n more"
            } ?: "Who can use the app here") { a.openSub(PeoplePage(a)) }
            part(ON_ROUTER, if (owner) "Browser version, package, remove" else "Browser version")
            if (!a.isSwitch) row("Quick setup", "Internet and WiFi, step by step") { QuickSetup.start(a) }
        }

        root.sectionTitle("This app")
        root.card {
            part(LOOK, Look.text(a))
            part(ALERTS, if (!Prefs(a).alertsOn) "Only when you open the app" else if (Prefs(a).current?.paused == true) "Paused for this router" else "On, instant")
            row("App lock", when (Prefs(a).lockMode) { AppLock.APP -> "On, to open Doorman"
                AppLock.ACTIONS -> "On, before changes"; else -> "Off" }) { AppLock.settings(a) }
            row(WidgetsPage.TITLE, "Who's home, data, kids, guest WiFi: 13 to pick from") { a.openSub(WidgetsPage(a)) }
            row("Quick buttons", "Pause the kids, guest WiFi, game mode: from anywhere") { a.openSub(QuickButtonsPage(a)) }
            row("App settings", "Router address, token, Tailscale") { a.startActivity(Intent(a, SetupActivity::class.java)) }
            row("Routers", "Switch between routers, or add one") { Routers.pick(a) }
            row("Check for updates", "App and router, from GitHub") { Updater.checkNow(a) }
            row("Support Doorman", "Free and open source") { Support.pick(a) }
            row("About Doorman", "Version, made by ${AboutActivity.AUTHOR_NAME}") { a.startActivity(Intent(a, AboutActivity::class.java)) }
        }

        Support.communityCard(root)
    }

    private fun protocol(p: String) = when (p) { "pppoe" -> "PPPoE"; "dhcp" -> "DHCP"; "static" -> "Fixed address"; else -> p.ifEmpty { "Connected" } }

    // --- The screens behind the menu ---

    private fun addresses(root: LinearLayout) {
        val l = lan ?: run { root.card { row("Loading…") }; return }
        val dhcp = l.optJSONObject("dhcp") ?: JSONObject()
        root.card {
            if (a.can("internet")) switchRow("DHCP server", if (dhcp.optBoolean("enabled", true)) "This router gives devices their addresses"
                    else "Off: another router gives devices their addresses", dhcp.optBoolean("enabled", true)) { on ->
                a.act(if (on) "DHCP server on" else "DHCP server off") { a.api.change("dhcp_server", JSONObject().put("on", on)) }
            }
            row("Router address", "${l.optString("ipaddr")} / ${l.optString("netmask")}", onClick = a.may("internet") {
                a.formDialog("Router address", listOf(Triple("Address", l.optString("ipaddr"), IP)),
                    message = "Devices get new addresses after this. If the router can't be reached afterwards, it undoes the change by itself within 90 seconds.") { (ip) ->
                    a.act("Address changed") { a.api.change("lan_set", JSONObject().put("ipaddr", ip)) }
                }
            })
            val base = l.optString("ipaddr").substringBeforeLast('.')
            row("Addresses given out", "$base.${dhcp.optInt("start")} – $base.${dhcp.optInt("start") + dhcp.optInt("limit") - 1} · lease ${dhcp.optString("leasetime")}", onClick = a.may("internet") {
                a.formDialog("Address range", listOf(
                    Triple("First (last number)", "${dhcp.optInt("start")}", NUMBER),
                    Triple("How many", "${dhcp.optInt("limit")}", NUMBER),
                    Triple("Lease time (e.g. 12h)", dhcp.optString("leasetime"), TEXT))) { (s, n, t) ->
                    a.act("Saved") { a.api.change("lan_set", JSONObject().put("start", s.toInt()).put("limit", n.toInt()).put("leasetime", t)) }
                }
            })
        }

        root.sectionTitle("Fixed addresses")
        root.card {
            val fixed = l.optJSONArray("fixed")?.objects().orEmpty()
            if (fixed.isEmpty()) note("Devices that always get the same address. Add one from a device's menu in the Devices tab.")
            fixed.forEach { f ->
                row(f.optString("name").ifEmpty { f.optString("mac") }, "${f.optString("ip")} · ${f.optString("mac")}", onClick = a.may("internet") {
                    a.confirm("Remove fixed address?", "${f.optString("name")} gets a normal address next time.", "Remove") {
                        a.act("Removed") { a.api.post("fixed_del", JSONObject().put("id", f.optString("id"))) }
                    }
                })
            }
        }
    }

    private fun forwards(root: LinearLayout) {
        val l = lan ?: run { root.card { row("Loading…") }; return }
        root.card {
            val fw = l.optJSONArray("forwards")?.objects().orEmpty()
            if (fw.isEmpty()) note("Open a port from the internet to a device at home (game servers, cameras…).")
            fw.forEach { f ->
                val until = f.optLong("until")
                switchRow("${f.optString("name")}", "${f.optString("proto")} ${f.optString("ext_port")} → ${f.optString("ip")}:${f.optString("port")}" +
                    if (until > 0) "\nCloses by itself at ${OutagesPage.time(until)}" else "",
                    f.optBoolean("enabled")) { on ->
                    if (on && f.has("until")) { openFor(f); a.redraw() }
                    else a.act("Saved") { a.api.post("forward_set", JSONObject().put("id", f.optString("id")).put("enabled", on)) }
                }.isEnabled = a.can("internet")
            }
            if (fw.any { it.optLong("until") > 0 } && a.can("internet")) buttons("Change how long…" to { pickForward(fw.filter { it.optBoolean("enabled") }, "Which one?") { openFor(it) } }, outlined = true)
            if (a.can("internet")) buttons("Add port forward" to { addForward() }, *(if (fw.isNotEmpty()) arrayOf<Pair<String, () -> Unit>>(
                "Edit…" to { pickForward(fw, "Edit which?") { editForward(it) } }, "Remove…" to { removeForward(fw) }) else arrayOf()))
        }
    }

    private fun lights(root: LinearLayout) {
        if (leds == null) { root.card { row("Loading…") }; return }
        root.sectionTitle("Lights")
        root.card {
            val list = leds?.optJSONArray("leds")?.objects().orEmpty()
            val change = a.can("restart")
            if (change) buttons("All lights on" to { a.act("Lights on") { a.api.post("lights", JSONObject().put("on", true)) } },
                    "All lights off" to { a.act("Lights off") { a.api.post("lights", JSONObject().put("on", false)) } })
            // Colour lights (red + green + blue LEDs of one light) get a colour picker.
            val rgb = leds?.optJSONObject("rgb")
            val groups = rgb?.optJSONArray("groups")?.objects().orEmpty()
            val inGroups = groups.flatMap { g -> listOf("red", "green", "blue").map { "$it:${g.optString("name")}" } }.toSet()
            groups.forEach { g ->
                val mode = g.optString("mode")
                val now = if (mode == "auto") "Automatic (showing ${g.optString("showing")})"
                          else if (mode == "status") "Internet status (now ${g.optString("showing")})"
                          else mode.replaceFirstChar { it.uppercase() } + if (g.optBoolean("blink")) ", blinking" else ""
                row("${prettyLed(g.optString("name")).removeSuffix(" light")} light colour", now, onClick = a.may("restart") { pickColor(g, rgb) })
            }
            list.filter { !it.optBoolean("port") && it.optString("name") !in inGroups }.forEach { led ->
                val name = led.optString("name")
                switchRow(prettyLed(name), "Now: ${led.optString("trigger")}", led.optInt("brightness") > 0) { on ->
                    a.act { a.api.post("led_set", JSONObject().put("name", name).put("brightness", if (on) led.optInt("max", 1) else 0)) }
                }.isEnabled = change
            }
            val ports = list.filter { it.optBoolean("port") }
            if (ports.isNotEmpty() && !change) { }
            else if (ports.isNotEmpty()) buttons("Port lights on" to { a.act("Port lights on") { a.api.post("port_lights", JSONObject().put("on", true)) } },
                                            "Port lights off" to { a.act("Port lights off") { a.api.post("port_lights", JSONObject().put("on", false)) } })
            else note("This router's Ethernet port lights are wired to the switch chip and can't be switched by software.")
        }
    }

    private fun firmwareAndBackup(root: LinearLayout) {
        root.sectionTitle("Firmware")
        root.card {
            val f = firmware
            if (f == null) row("Check for new firmware", (nowOn?.let { "The router runs OpenWrt $it now. " } ?: "") + "Upgrades keep your settings and packages (owut)") { checkFirmware() }
            else if (!f.optBoolean("available")) row("Upgrade tool missing", "Install owut to check and upgrade", onClick = a.may("software") {
                a.act("owut installed") { a.api.post("install", JSONObject().put("package", "owut")) }
            }) else {
                row(if (f.optBoolean("up_to_date")) "Up to date" else "Update available",
                    "Installed ${f.optString("current")}" + (if (f.optString("latest").isNotEmpty()) " · latest ${f.optString("latest")}" else ""))
                // Packages from outside OpenWrt's repositories: left out of the new
                // firmware and installed again from GitHub on its first boot.
                // Packages from OpenWrt's repositories go into the new firmware itself.
                val kept = f.optJSONArray("kept")?.strings().orEmpty()
                if (kept.isNotEmpty() || f.has("kept_count")) row("Built into the new firmware",
                    (if (f.optInt("kept_count") > 0) "${f.optInt("kept_count")} packages you installed, e.g. " else "") +
                        kept.take(20).joinToString(", ") + (if (kept.size > 20) "…" else "") +
                        "\nThese come from OpenWrt's repositories, so they're kept automatically.")
                val outside = f.optJSONArray("outside")?.objects().orEmpty()
                val back = outside.filter { it.optBoolean("reinstall") }.map { it.optString("name") }
                val lost = outside.filter { !it.optBoolean("reinstall") }.map { it.optString("name") }
                if (back.isNotEmpty()) row("Put back after the upgrade", back.joinToString(", ") +
                    "\nNot in OpenWrt's repositories: installed again from GitHub when the new firmware first starts.")
                if (lost.isNotEmpty()) row("Not kept by the upgrade", lost.joinToString(", ") + "\nNo known source: install these again yourself afterwards.")
                f.optString("blocked").takeIf { it.isNotEmpty() && it != "null" }?.let { row("The upgrade check found a problem", it) }
                f.optString("last_reinstall").takeIf { it.isNotEmpty() && it != "null" }?.let { log ->
                    row("After the last upgrade", log.lines().filter { it.contains(": ") || it.startsWith("==") }.takeLast(8).joinToString("\n"))
                }
                f.optJSONObject("last_upgrade")?.takeIf { it.optString("state") == "failed" }?.let {
                    row("The last upgrade failed", "The router still runs its old firmware.\n${it.optString("reason")}")
                }
                val upMsg = "The router builds and installs the new version, keeping settings and packages, then reboots. This takes several minutes. Don't unplug it." +
                    (if (back.isNotEmpty()) "\n\nPut back automatically after the restart: ${back.joinToString(", ")}." else "") +
                    (if (lost.isNotEmpty()) "\n\nNot kept: ${lost.joinToString(", ")}." else "")
                if (!f.optBoolean("up_to_date") && a.can("system")) buttons("Upgrade now" to {
                    a.confirm("Upgrade firmware?", upMsg, "Upgrade") {
                        AutoBackup.beforeUpgrade(a) { startUpgrade() }
                    }
                })
                buttons("Check again" to { checkFirmware() }, "Upgrade log" to { showLog() }, outlined = true)
            }
        }

        // Backup
        if (!a.can("system")) return
        root.sectionTitle("Backup")
        root.card {
            AutoBackup.rows(a, this)
            row("Save settings to this phone", "All router settings in one file") { backup() }
            row("Restore settings from a file", "The router restarts afterwards") { restore() }
        }
    }

    private fun diagnostics(root: LinearLayout) {
        if (a.can("tests", "logs")) root.sectionTitle("Run on the router")
        if (a.can("tests", "logs")) root.card {
            if (a.can("tests")) row("Ping", "Is a site or device answering?") {
                a.formDialog("Ping from router", listOf(Triple("Address or name", "1.1.1.1", TEXT)), ok = "Ping") { (h) ->
                    a.act { val r = a.api.post("ping", JSONObject().put("host", h).put("count", 10)); result("Ping $h", r.optString("output")) }
                }
            }
            row("Open port check", "Risky services on your devices, and ports open to the internet") { Ports.open(a) }
            if (a.can("tests")) row("Traceroute", "Where along the way do packets get lost?") {
                a.formDialog("Traceroute from router", listOf(Triple("Address or name", "8.8.8.8", TEXT)), ok = "Run") { (h) ->
                    a.toast("Running traceroute…")
                    a.act { val r = a.api.post("traceroute", JSONObject().put("host", h)); result("Traceroute $h", r.optString("output")) }
                }
            }
            if (a.can("tests") && !a.isSwitch) row("Speed test", "Measured on the router itself") {
                a.toast("Speed test running (about 30 s)…")
                a.act {
                    val r = a.api.post("speedtest")
                    result("Speed test", "Download ${formatBits(r.optLong("down_bps"))}\nUpload " +
                        (if (r.isNull("up_bps")) "(install curl from the Home tab to test upload)" else formatBits(r.optLong("up_bps"))) +
                        "\nPing ${r.optDouble("ping_ms")} ms, loss ${r.optInt("loss")}%")
                }
            }
        }
        root.sectionTitle("When something doesn't work")
        root.card {
            row("Router check", "Can this router run every Doorman feature? What to fix") { doctor() }
            if (a.can("logs")) row("Send diagnostics", "A report for the developer when something doesn't work (no passwords)") { sendDiagnostics() }
        }
    }

    private fun onRouter(root: LinearLayout) {
        root.card {
            row("Doorman in the browser", "Install Doorman web on the router, or open it: doorman.lan on any computer at home") { WebApp.open(a) }
            if (a.can("doorman") && Updater.carriesPackage(a)) switchRow("Update the router with the app",
                "When this app is newer, it sends its own router package. No internet needed", Prefs(a).routerFollowsApp) { on ->
                Prefs(a).routerFollowsApp = on
                if (on) Updater.checkInBackground(a, false)
            }
            if (a.can("doorman")) row("Install router package from file", "Update Doorman on the router by hand with a .apk or .ipk") { Updater.installFromFile(a) }
        }
        if (a.rights.owner) root.card {
            row("Remove Doorman from this router", "Takes Doorman off the router; every device gets normal internet again") { removeDoorman() }
        }
    }

    companion object {
        const val STATUS = "Router status"
        const val LOG = "System log"
        const val ADDRESSES = "DHCP and addresses"
        const val PORTS = "Port forwarding"
        const val ADBLOCK = "Ad blocking"
        const val LAG = "Lag under load"
        const val LIGHTS = "Lights and USB"
        const val DIAGNOSTICS = "Diagnostics"
        const val FIRMWARE = "Firmware and backup"
        const val ON_ROUTER = "Doorman on the router"
        const val ALERTS = "Alerts"
        const val LOOK = "Theme"
    }

    /** Uninstall Doorman from the router: only after ticking that you understand. */
    private fun removeDoorman() {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(a.dp(20), a.dp(8), a.dp(20), 0) }
        box.addView(TextView(a).apply {
            text = "Doorman will be removed from this router:\n\n" +
                "• New devices are no longer held for approval, and blocked or paused devices get internet again.\n" +
                "• Schedules, data limits, game mode, router alerts and the activity log stop.\n" +
                "• This app can't reach the router any more; it's taken out of the app, with the settings backups saved in it.\n\n" +
                "Your WiFi, network settings, installed packages and Tailscale stay as they are. " +
                "You can install Doorman again later with \"Set up Doorman on a router\"."
        })
        val understand = com.google.android.material.checkbox.MaterialCheckBox(a).apply {
            text = "I understand Doorman will be removed from this router"
        }
        val purge = com.google.android.material.checkbox.MaterialCheckBox(a).apply {
            text = "Also delete its device list, names, settings and activity log (otherwise they're kept for a reinstall)"
        }
        box.addView(understand); box.addView(purge)
        val dlg = MaterialAlertDialogBuilder(a).setTitle("Remove Doorman?")
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Remove") { _, _ ->
                val prefs = Prefs(a)
                val id = prefs.current?.id
                a.act {
                    a.api.post("uninstall", JSONObject().put("confirm", "remove doorman").put("purge", purge.isChecked))
                    a.toast("Doorman is being removed from the router")
                    if (id != null) { prefs.removeRouter(id); AutoBackup.forget(a, id) }
                    if (prefs.routers.isEmpty()) a.startActivity(Intent(a, SetupActivity::class.java))
                }
            }
            .setNegativeButton("Cancel", null).show()
        val remove = dlg.getButton(android.content.DialogInterface.BUTTON_POSITIVE)
        remove.isEnabled = false
        understand.setOnCheckedChangeListener { _, on -> remove.isEnabled = on }
    }

    // --- Bufferbloat (lag when the line is busy) and SQM ---

    private fun bloatCard(root: LinearLayout) {
        val b = bloat ?: run { root.card { row("Loading…") }; return }
        val sqm = b.optJSONObject("sqm") ?: JSONObject()
        root.sectionTitle("Bufferbloat")
        root.card {
            if (b.optBoolean("none")) {
                note("When someone downloads or uploads, games and calls can start lagging. " +
                    "This test pings while loading your line and grades the extra delay from A+ to F.")
            } else {
                val down = b.optJSONObject("down")
                val up = b.optJSONObject("up")
                row("Grade ${b.optString("grade")}", gradeText(b.optString("grade")))
                row("Idle ping", "%.0f ms".format(b.optDouble("idle_ms")))
                if (down != null) row("While downloading", loadText(down))
                if (up != null) row("While uploading", loadText(up))
                else if (b.optString("upload_needs") == "curl") row("Upload test needs curl", "Tap to install it on the router", onClick = a.may("software") {
                    a.act("curl installed") { a.api.post("install", JSONObject().put("package", "curl")) }
                })
                b.optString("note").takeIf { it.isNotEmpty() && it != "null" }?.let { note(it) }
            }
            if (bloatHistory.size >= 2) {
                row("History", BloatHistoryGraph.summary(bloatHistory) + " · taller = more lag")
                addView(BloatHistoryGraph(context, bloatHistory), LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, a.dp(56)).apply { setMargins(a.dp(18), 0, a.dp(18), a.dp(8)) })
                note("Tip: Router → Schedules → \"Run the lag test\" every week builds this up by itself.")
            }

            // SQM status and the suggested fix
            when {
                !sqm.optBoolean("installed", true) -> {
                    // What's missing (a half-finished install leaves some of it out).
                    val missing = sqm.optJSONArray("missing")?.let { arr -> (0 until arr.length()).map { arr.getString(it) } }
                        ?.ifEmpty { null } ?: listOf("sqm-scripts")
                    val partly = "sqm-scripts" !in missing
                    row(if (partly) "SQM is missing parts" else "SQM not installed",
                        (if (partly) "Needs: " + missing.joinToString(", ") else "SQM (cake) is the fix for bufferbloat") + ". Tap to install", onClick = a.may("software") {
                        val pkgs = (missing + "luci-app-sqm").distinct()
                        a.confirm("Install SQM?", "Installs ${pkgs.joinToString(", ")} on the router. Nothing changes until you turn it on.", "Install") {
                            PkgJob.run(a, "pkg_install", pkgs, "Installing SQM", "SQM installed")
                        }
                    })
                }
                // Installed, but only sqm-scripts' example queue (on "eth1",
                // with made-up speeds) or no speeds yet: ask for the real ones.
                sqm.optBoolean("configured") && sqm.optBoolean("interface_ok", true) && sqm.optLong("download") > 0 ->
                    switchRow("SQM (smart queue)",
                        "${sqm.optString("interface")} · down ${kbit(sqm.optLong("download"))} · up ${kbit(sqm.optLong("upload"))}" +
                            if (sqm.optBoolean("enabled") && sqm.has("running") && !sqm.optBoolean("running")) "\nOn, but not shaping yet: set the speed again" else "",
                        sqm.optBoolean("enabled")) { on ->
                        a.act(if (on) "SQM on" else "SQM off") { a.api.change("sqm_set", JSONObject().put("enabled", on)) }
                    }.also { it.isEnabled = canChange; if (canChange) buttons("Change speed" to { askSqmSpeed() }, outlined = true) }
                else -> row("SQM is installed but not set up", "Tap to enter your internet speed and turn it on") { if (canChange) askSqmSpeed() }
            }
            b.optJSONObject("suggest")?.let { s ->
                val d = s.optLong("download"); val u = s.optLong("upload")
                note(s.optString("why"))
                buttons("Set SQM to ${kbit(d)} / ${if (u > 0) kbit(u) else "same up"}" to {
                    a.confirm("Turn on SQM?", "Limits the line to ${kbit(d)} down" + (if (u > 0) " and ${kbit(u)} up" else "") +
                        ", a little below its speed, so the router controls the queue instead of the modem. " +
                        "If the router stops answering, it undoes this within 90 seconds.", "Apply") {
                        val body = JSONObject().put("download", d)
                        if (u > 0) body.put("upload", u)
                        a.act("SQM set. Run the test again to check.") { a.api.change("sqm_set", body) }
                    }
                })
            }
            if (sqm.optBoolean("configured")) row("Change SQM speeds", "In kbit/s, about 90% of your line speed") { editSqm(sqm) }
            b.optString("autorate_tip").takeIf { it.isNotEmpty() && it != "null" }?.let { note(it) }

            buttons((if (b.optBoolean("none")) "Run test" else "Test again") to { runBloat() })
        }
    }

    private fun runBloat() {
        a.confirm("Test lag under load?", "Your internet is fully used for about 30 seconds (download, then upload). " +
            "Others at home may notice a short slowdown.", "Start") {
            a.toast("Testing… about 30 seconds")
            a.act {
                bloat = try { a.api.post("bloat_test") } catch (e: Exception) {
                    if (e.message?.contains("small-router") == true) {
                        result("Test is off on this router", "${e.message}\n\nThis router is in small-router mode, so its CPU can't load the line fully and the result would be wrong.")
                        return@act
                    }
                    throw e
                }
            }
        }
    }

    private fun editSqm(sqm: JSONObject) {
        a.formDialog("SQM speeds (kbit/s)", listOf(
            Triple("Download", "${sqm.optLong("download")}", NUMBER),
            Triple("Upload", "${sqm.optLong("upload")}", NUMBER)),
            message = "Set both to about 90% of what a speed test shows without SQM. Lower = less lag, but less speed.") { (d, u) ->
            a.act("Saved") { a.api.change("sqm_set", JSONObject().put("download", d.toLong()).put("upload", u.toLong())) }
        }
    }

    private fun loadText(x: JSONObject): String =
        "%.0f ms (+%.0f ms) · grade %s · %s".format(x.optDouble("ms"), x.optDouble("increase_ms"), x.optString("grade"), formatBits(x.optLong("bps")))

    private fun gradeText(g: String) = when (g) {
        "A+", "A" -> "Great: busy times won't make games or calls lag"
        "B" -> "Good: small lag when the line is busy"
        "C" -> "Fair: noticeable lag when someone downloads"
        "D" -> "Poor: games and calls lag badly when the line is busy"
        else -> "Bad: heavy lag when the line is busy. SQM should fix it"
    }

    private fun kbit(k: Long) = if (k >= 1000) "%.1f Mbit/s".format(k / 1000.0) else "$k kbit/s"

    private val canChange get() = a.can("internet")

    /** Ask the line's real speed and turn SQM on at 90% of it. */
    private fun askSqmSpeed() {
        a.formDialog("Your internet speed (Mbit/s)", listOf(
            Triple("Download", "", NUMBER), Triple("Upload", "", NUMBER)),
            message = "Use what a speed test shows (fast.com, or Diagnostics → Speed test). " +
                "Doorman sets SQM to 90% of it, so the router controls the queue instead of the modem.",
            ok = "Turn on SQM") { (d, u) ->
            val dn = d.toDoubleOrNull(); val up = u.toDoubleOrNull()
            if (dn == null || up == null || dn <= 0 || up <= 0) { a.toast("Enter both speeds"); return@formDialog }
            a.act("SQM on at 90% of your speed") {
                a.api.change("sqm_set", JSONObject().put("download", (dn * 900).toLong()).put("upload", (up * 900).toLong()))
            }
        }
    }

    // --- Router check (doorman doctor) ---

    private fun doctor() {
        a.toast("Checking the router…")
        a.act {
            val r = a.api.get("doctor")
            val icon = mapOf("ok" to "✅", "warn" to "⚠️", "fail" to "❌", "info" to "ℹ️")
            val text = buildString {
                val router = r.optJSONObject("router"); val ow = r.optJSONObject("openwrt")
                append("${router?.optString("model")}\nOpenWrt ${ow?.optString("version")} · ${ow?.optString("target")}\n\n")
                append(if (r.optBoolean("ok")) "This router can run Doorman.\n\n" else "Fix the ❌ items.\n\n")
                r.optJSONArray("checks")?.objects()?.forEach { c ->
                    append("${icon[c.optString("level")] ?: "•"} ${c.optString("title")}\n")
                    c.optString("detail").takeIf { it.isNotEmpty() }?.let { append("   $it\n") }
                    if (c.optString("level") != "ok") c.optString("fix").takeIf { it.isNotEmpty() }?.let { append("   fix: $it\n") }
                }
            }
            result("Router check", text)
        }
    }

    /** Status mode: one colour while the internet works, one when it doesn't answer, one when WAN is down (those two blink if one LED makes their colour). */
    private fun statusColors(g: JSONObject, colors: List<String>, dot: Map<String, String>) {
        val cur = g.optJSONObject("status")
        val states = listOf("ok" to "Internet works", "noinet" to "Connected, but no internet", "down" to "No connection to the ISP (WAN or gateway down)")
        val chosen = states.associate { (k, _) -> k to (cur?.optString(k)?.ifEmpty { null } ?: mapOf("ok" to "green", "noinet" to "yellow", "down" to "red")[k]!!) }.toMutableMap()
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.note("The two problem states blink in red, green or blue. The other colours are mixed from two or three LEDs, which don't blink together, so they stay on.")
        states.forEach { (k, label) ->
            val row = box.row(label, "${dot[chosen[k]] ?: ""}  ${chosen[k]!!.replaceFirstChar { it.uppercase() }}")
            val sub = (row.getChildAt(0) as LinearLayout).getChildAt(1) as TextView
            row.asTile().setOnClickListener {
                MaterialAlertDialogBuilder(a).setTitle(label)
                    .setTiles(colors.map { "${dot[it] ?: ""}  ${it.replaceFirstChar { c -> c.uppercase() }}" }.toTypedArray()) { _, i ->
                        chosen[k] = colors[i]
                        sub.text = "${dot[colors[i]] ?: ""}  ${colors[i].replaceFirstChar { c -> c.uppercase() }}"
                    }.show()
            }
        }
        MaterialAlertDialogBuilder(a).setTitle("Light shows the internet status")
            .setView(box)
            .setPositiveButton("Save") { _, _ ->
                val st = JSONObject(); chosen.forEach { (k, v) -> st.put(k, v) }
                a.act("The light now shows the internet status") {
                    a.api.post("rgb_set", JSONObject().put("name", g.optString("name")).put("color", "status").put("status", st))
                }
            }.setNegativeButton("Cancel", null).show()
    }

    /** Automatic, or one of the 8 colours the red, green and blue LEDs can mix, optionally blinking. */
    private fun pickColor(g: JSONObject, rgb: JSONObject?) {
        val colors = rgb?.optJSONArray("colors")?.let { arr -> (0 until arr.length()).map { arr.getString(it) } }
            ?: listOf("off", "red", "green", "blue", "yellow", "purple", "cyan", "white")
        val autoLabel = if (rgb?.optBoolean("auto_script") == true) "Automatic (router's status colours)" else "Automatic (router decides)"
        val dot = mapOf("red" to "🔴", "green" to "🟢", "blue" to "🔵", "yellow" to "🟡", "purple" to "🟣",
            "cyan" to "🩵", "white" to "⚪", "off" to "⚫")
        val labels = listOf(autoLabel, "📶  Show the internet status (pick a colour for each)") +
            colors.map { "${dot[it] ?: ""}  ${it.replaceFirstChar { c -> c.uppercase() }}" }
        val opts = listOf("auto", "status") + colors
        var pick = opts.indexOf(g.optString("mode")).coerceAtLeast(0)
        fun apply(blink: Boolean) {
            val c = opts[pick]
            if (c == "status") { statusColors(g, colors, dot); return }
            // Routers with Doorman 4.0.2 and older don't say which colours can blink.
            val steady = blink && rgb?.optJSONArray("blinks")?.let { arr -> (0 until arr.length()).none { arr.getString(it) == c } } == true
            val b = blink && !steady && c != "off" && c != "auto"
            a.act(if (c == "auto") "Light back to automatic" else "Light set to $c" +
                if (b) ", blinking" else if (steady && c != "off") ". Only red, green and blue can blink" else "") {
                a.api.post("rgb_set", JSONObject().put("name", g.optString("name")).put("color", c).put("blink", b))
            }
        }
        MaterialAlertDialogBuilder(a)
            .setTitle("Light colour")
            .setSingleChoiceItems(labels.toTypedArray(), pick) { _, i -> pick = i }
            .setPositiveButton("Set") { _, _ -> apply(false) }
            .setNeutralButton("Blink") { _, _ -> apply(true) }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun checkFirmware() {
        a.toast("Checking for updates…")
        a.act { lookUpFirmware(a.api) }
    }

    private suspend fun lookUpFirmware(api: Api) {
        val on = version(api)
        firmware = api.get("firmware")
        firmwareOn = on
        nowOn = null
    }

    private suspend fun version(api: Api) = try { api.get("info").optString("version") } catch (e: Exception) { "" }

    /** After an upgrade the last check still offers the version the router now runs: drop it. */
    private suspend fun forgetOldFirmware() {
        if (firmware == null || firmwareOn.isEmpty()) return
        val v = version(a.api)
        if (v.isNotEmpty() && v != firmwareOn) { firmware = null; nowOn = v }
    }

    /** Starts the upgrade and stays with it, so one that fails doesn't look like one that is still going. */
    private fun startUpgrade() {
        a.act {
            val api = a.api          // stays this router when another one is picked
            val started = SystemClock.elapsedRealtime()
            val uptime = try { api.get("info").optLong("uptime") } catch (e: Exception) { 0L }
            api.post("firmware_upgrade")
            firmware?.remove("last_upgrade")   // an earlier failure says nothing about this one
            a.toast("Upgrade started. The new firmware is being built, this takes several minutes.")
            a.lifecycleScope.launch { watchUpgrade(api) { uptime + (SystemClock.elapsedRealtime() - started) / 1000 } }
        }
    }

    /** [uptime]: how long the router would be on by now if it had not restarted. */
    private suspend fun watchUpgrade(api: Api, uptime: () -> Long) {
        val end = System.currentTimeMillis() + 45 * 60_000L
        while (System.currentTimeMillis() < end) {
            delay(5000)
            val j = try { api.get("firmware_log") } catch (e: Exception) { continue }
            when (j.optString("state")) {
                "running" -> continue
                "failed" -> result("The upgrade failed", "The router still runs its old firmware.\n\n${j.optString("reason")}")
                "unchanged" -> {
                    a.toast("No newer firmware was found, nothing was changed.")
                    a.act { lookUpFirmware(api) }     // so the page stops offering it
                }
                "installing" -> {
                    a.toast("Installing the new firmware. The router restarts by itself, don't unplug it.")
                    awaitRestart(api, uptime)
                }
                // Restarted between two looks (its log is gone), or an older Doorman, which reports no state.
                else -> awaitRestart(api, uptime)
            }
            return
        }
    }

    private suspend fun awaitRestart(api: Api, uptime: () -> Long) {
        val end = SystemClock.elapsedRealtime() + 20 * 60_000L
        while (SystemClock.elapsedRealtime() < end) {
            delay(10_000)
            val i = try { api.get("info") } catch (e: Exception) { continue }
            if (i.optString("version").isEmpty() || i.optLong("uptime") > uptime() - 60) continue
            firmware = null
            nowOn = i.optString("version")
            a.toast("The router is back. It runs OpenWrt $nowOn now.")
            a.refresh()
            return
        }
    }

    private fun showLog() {
        a.act { result("Upgrade log", a.api.get("firmware_log").optString("log").ifEmpty { "No upgrade has run yet." }) }
    }

    private fun hoursText(h: Int) = if (h == 1) "1 hour" else "$h hours"

    private fun howLong(pick: (Int) -> Unit) {
        val all = listOf(1, 4, 24, 0)
        MaterialAlertDialogBuilder(a).setTitle("Open for how long?")
            .setTiles(all.map { if (it == 0) "Always\nUntil you close it" else hoursText(it) + "\nCloses by itself, the rule stays in the list" }.toTypedArray()) { _, i -> pick(all[i]) }
            .setNegativeButton("Cancel", null).show()
    }

    private fun openFor(f: JSONObject) = howLong { h ->
        a.act(if (h > 0) "Open for ${hoursText(h)}" else "Open") { a.api.post("forward_set", JSONObject().put("id", f.optString("id")).put("hours", h)) }
    }

    private fun addForward() {
        a.formDialog("Port forward", listOf(
            Triple("Name", "", TEXT), Triple("Port from the internet", "", NUMBER),
            Triple("To device address", "192.168.1.", IP), Triple("Device port (empty = same)", "", NUMBER),
            Triple("Protocol (tcp, udp or both)", "both", TEXT))) { (name, ext, ip, port, proto) ->
            val p = when (proto.lowercase()) { "tcp" -> "tcp"; "udp" -> "udp"; else -> "tcp udp" }
            fun add(hours: Int) = a.act(if (hours > 0) "Open for ${hoursText(hours)}" else "Port forward added") {
                a.api.post("forward_add", JSONObject().put("name", name).put("ext_port", ext).put("ip", ip).put("port", port).put("proto", p).put("hours", hours))
            }
            if (lan?.optJSONArray("forwards") != null && lan?.optBoolean("open_for") == true) howLong { add(it) } else add(0)
        }
    }

    /** USB drives: share them on the home network (ksmbd) and to TVs (minidlna). */
    private fun usbCard(root: LinearLayout) {
        val u = usb ?: return
        if (!u.optBoolean("ports")) return
        val admin = a.can("system"); val install = a.can("software")
        val smb = u.optJSONObject("smb") ?: JSONObject()
        val dlna = u.optJSONObject("dlna") ?: JSONObject()
        val drives = u.optJSONArray("drives")?.objects().orEmpty()
        val host = lan?.optString("ipaddr")?.ifEmpty { null } ?: "192.168.1.1"
        root.sectionTitle("USB")
        root.card {
            if (drives.isEmpty()) {
                if (!u.optBoolean("support")) {
                    note("This router has USB, but can't read drives yet.")
                    if (install) buttons("Install USB drive support" to {
                        a.confirm("Install USB drive support?", "Installs the drivers for USB drives (FAT, exFAT, NTFS, ext4) and turns on " +
                            "automatic mounting. Then plug the drive in.", "Install") {
                            PkgJob.run(a, "pkg_install", listOf("kmod-usb-storage", "block-mount", "kmod-fs-vfat", "kmod-fs-exfat", "kmod-fs-ntfs3", "kmod-fs-ext4"),
                                "Installing USB drive support", "USB drive support installed")
                        }
                    })
                } else note("Plug a USB drive into the router to share it with computers, phones and TVs at home.")
            }
            drives.forEach { d ->
                val path = d.optString("path")
                val size = if (d.has("size_kb") && !d.isNull("size_kb")) "${formatBytes(d.optLong("free_kb") * 1024)} free of ${formatBytes(d.optLong("size_kb") * 1024)}" else d.optString("fs")
                row(path.substringAfterLast('/'), "$size · ${d.optString("fs")}${if (d.optBoolean("read_only")) " · read-only" else ""}")
                if (smb.optBoolean("installed")) {
                    val name = d.optString("share_name").ifEmpty { path.substringAfterLast('/') }
                    if (admin) switchRow("File sharing", if (d.optBoolean("shared")) "Open \\\\${host}\\$name on a computer, or smb://${host}/$name"
                        else "Share this drive with computers and phones at home", d.optBoolean("shared")) { on ->
                        a.act(if (on) "Shared" else "Not shared") { a.api.post("usb_share", JSONObject().put("path", path).put("on", on)) }
                    }
                }
                if (dlna.optBoolean("installed") && admin) switchRow("Media for TVs", if (d.optBoolean("tv")) "TVs find it as \"${dlna.optString("name")}\" (DLNA)"
                    else "Let smart TVs play videos, music and photos from this drive", d.optBoolean("tv")) { on ->
                    a.act(if (on) "On for TVs" else "Off for TVs") { a.api.post("usb_tv", JSONObject().put("path", path).put("on", on)) }
                }
            }
            if (install && u.optBoolean("support")) {
                val missing = buildList {
                    if (!smb.optBoolean("installed")) add("Install file sharing" to { installUsbApp("ksmbd-server", "file sharing (ksmbd)",
                        "Lets computers and phones at home open the drive like a shared folder (Windows, Mac, Android, iPhone Files).") })
                    if (!dlna.optBoolean("installed")) add("Install media for TVs" to { installUsbApp("minidlna", "media for TVs (minidlna)",
                        "Lets smart TVs and media players find and play the drive's videos, music and photos (DLNA).") })
                }
                if (missing.isNotEmpty()) buttons(*missing.toTypedArray(), outlined = true)
            }
        }
    }

    private fun installUsbApp(pkg: String, what: String, why: String) {
        a.confirm("Install $what?", "$why Only devices on your home network can reach it.", "Install") {
            PkgJob.run(a, "pkg_install", listOf(pkg), "Installing $what", "Installed. Turn it on for a drive.")
        }
    }

    private fun pickForward(fw: List<JSONObject>, title: String, then: (JSONObject) -> Unit) {
        if (fw.size == 1) { then(fw[0]); return }
        MaterialAlertDialogBuilder(a).setTitle(title)
            .setTiles(fw.map { "${it.optString("name")} (${it.optString("ext_port")})" }.toTypedArray()) { _, i -> then(fw[i]) }.show()
    }

    private fun editForward(f: JSONObject) {
        val proto = when (f.optString("proto")) { "tcp" -> "tcp"; "udp" -> "udp"; else -> "both" }
        val port = f.optString("port").takeIf { it != f.optString("ext_port") } ?: ""
        a.formDialog("Edit port forward", listOf(
            Triple("Name", f.optString("name"), TEXT), Triple("Port from the internet", f.optString("ext_port"), NUMBER),
            Triple("To device address", f.optString("ip"), IP), Triple("Device port (empty = same)", port, NUMBER),
            Triple("Protocol (tcp, udp or both)", proto, TEXT))) { (name, ext, ip, dport, pr) ->
            val p = when (pr.lowercase()) { "tcp" -> "tcp"; "udp" -> "udp"; else -> "tcp udp" }
            a.act("Port forward saved") {
                a.api.post("forward_set", JSONObject().put("id", f.optString("id")).put("name", name).put("ext_port", ext)
                    .put("ip", ip).put("port", dport).put("proto", p))
            }
        }
    }

    private fun removeForward(fw: List<JSONObject>) {
        MaterialAlertDialogBuilder(a).setTitle("Remove which?")
            .setTiles(fw.map { "${it.optString("name")} (${it.optString("ext_port")})" }.toTypedArray()) { _, i ->
                a.act("Removed") { a.api.post("forward_del", JSONObject().put("id", fw[i].optString("id"))) }
            }.show()
    }

    private fun backup() {
        a.act {
            val r = a.api.post("backup")
            val bytes = Base64.decode(r.getString("b64"), Base64.DEFAULT)
            a.onBackupTarget = { uri ->
                a.contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                a.toast("Backup saved")
            }
            a.saveBackup.launch(r.optString("name", "router-backup.tar.gz"))
        }
    }

    private fun restore() {
        a.onRestoreSource = { uri ->
            val bytes = a.contentResolver.openInputStream(uri)?.use { it.readBytes() }
            if (bytes != null) a.confirm("Restore these settings?", "Every router setting is replaced by the file's, then the router restarts.", "Restore") {
                a.act("Restoring, router restarts") { a.api.post("restore", JSONObject().put("b64", Base64.encodeToString(bytes, Base64.NO_WRAP))) }
            }
        }
        a.openBackup.launch(arrayOf("application/gzip", "application/x-gzip", "application/octet-stream", "*/*"))
    }

    private fun result(title: String, text: String) {
        a.runOnUiThread {
            val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
            box.mono(text)
            MaterialAlertDialogBuilder(a).setTitle(title).setView(android.widget.ScrollView(a).apply { addView(box) })
                .setPositiveButton("Done", null).show()
        }
    }

    private fun prettyLed(n: String) = n.replace(':', ' ').replace('_', ' ').replace('-', ' ')
        .replaceFirstChar { it.uppercase() } + " light"

    /** The router's diagnostics report, shared as a text file (email, chat, GitHub). */
    private fun sendDiagnostics() {
        a.confirm("Send diagnostics?",
            "The router makes a text report: versions, settings, firewall, DNS, WiFi and its recent log. " +
            "Passwords, WiFi keys and tokens are left out, but it does show device names and addresses. " +
            "You pick where to send it.", "Make report") {
            a.act {
                a.toast("Making the report…")
                val r = a.api.post("diagnostics")
                val dir = java.io.File(a.cacheDir, "reports").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
                val f = java.io.File(dir, r.optString("name").ifEmpty { "doorman-diagnostics.txt" })
                f.writeText("App: Doorman ${a.packageManager.getPackageInfo(a.packageName, 0).versionName}, Android ${android.os.Build.VERSION.RELEASE}\n" +
                    r.optString("text"))
                val uri = androidx.core.content.FileProvider.getUriForFile(a, a.packageName + ".files", f)
                val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                    .putExtra(Intent.EXTRA_STREAM, uri)
                    .putExtra(Intent.EXTRA_SUBJECT, "Doorman diagnostics")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                a.startActivity(Intent.createChooser(send, "Send diagnostics"))
            }
        }
    }

}
