package com.msinfotech.doorman

import android.content.Intent
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Router status, live speed, connection health and quick actions. */
class HomePage(a: MainActivity) : Page(a) {
    private var info: JSONObject? = null
    private var health: JSONObject? = null
    private var events: List<JSONObject> = emptyList()
    private var rates: Map<String, Rate> = emptyMap()
    private var lightsOn = true

    override suspend fun load() {
        info = a.api.get("info")
        a.isSwitch = info?.optString("mode") == "switch"
        if (a.isSwitch) {
            jacks = try { a.api.get("jacks").optJSONArray("ports")?.objects().orEmpty().map { Jack(it) } } catch (e: Exception) { emptyList() }
            events = a.api.events(0).optJSONArray("events")?.objects()?.takeLast(8)?.reversed().orEmpty()
            Updater.checkInBackground(a, force)
            return
        }
        health = a.api.get("health", "hours=24&minutes=180")
        events = a.api.events(0).optJSONArray("events")?.objects()?.takeLast(8)?.reversed().orEmpty()
        rates = a.api.speed()
        game = try { a.api.get("game") } catch (e: Exception) { null }
        snap = try { a.api.list() } catch (e: Exception) { null }
        today = try { a.api.get("today") } catch (e: Exception) { null }
        netmap = try { NetOthers.load(a, a.api) } catch (e: Exception) { null }
        Updater.checkInBackground(a, force)
    }

    private var jacks: List<Jack> = emptyList()
    private var snap: Snapshot? = null
    private var today: JSONObject? = null
    private var netmap: NetMap? = null
    private var miniMap: NetMapView? = null

    private var game: JSONObject? = null
    private var ticks = 0

    override suspend fun tick(): Boolean {
        if (a.isSwitch) return false
        rates = try { a.api.speed() } catch (e: Exception) { return false }
        // An access point that took longer to say who is on it.
        if (NetOthers.late) try { netmap = NetOthers.load(a, a.api); return true } catch (e: Exception) {}
        speed?.show(null)
        miniMap?.setRates(rates)
        // While game mode is on, ping is measured live (every ~20 s). Only that needs a full redraw; speed is updated in place.
        if (game?.optBoolean("on") == true && ticks++ % 5 == 0) try { GameMode.pingNow(a); return true } catch (e: Exception) {}
        return speed == null
    }

    private var speed: SpeedView? = null

    override fun render(root: LinearLayout) {
        speed = null
        miniMap = null
        errorCard(root)
        val i = info ?: run { root.card { row("Connecting to your router…", if (a.api.direct) "Over this phone's own network" else "Through the app's own Tailscale connection") }; return }
        val wan = i.optJSONObject("wan") ?: JSONObject()
        Updater.card(a, root)
        if (a.isSwitch) { switchHome(root, i); return }

        val up = wan.optBoolean("up")
        val hs = health?.optJSONObject("summary")
        val mins = health?.optJSONArray("minutes")?.objects().orEmpty()
        val lastPing = mins.lastOrNull()?.optJSONObject("net")?.optDouble("avg")

        // Status line: a blinking dot like the router's LED, then the essentials.
        root.heroCard {
            val line = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = android.view.Gravity.CENTER_VERTICAL
                setPadding(a.dp(16), a.dp(14), a.dp(16), a.dp(2))
            }
            line.addView(context.statusDot(if (up) 0xFF6BF08E.toInt() else 0xFFFFB4AB.toInt(), blink = up, sizeDp = 12))
            line.addView(TextView(context).apply {
                text = (if (up) "Online" else "Internet down") + (if (up && lastPing != null && lastPing > 0) " · %.0f ms".format(lastPing) else "")
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineSmall)
                setTextColor(android.graphics.Color.WHITE)
                setPadding(a.dp(10), 0, 0, 0)
            })
            addView(line)
            speed = SpeedView(context).apply { onBlue = true; size = SpeedView.Size.HOME; show(null) }
            addView(speed, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT)
                .apply { setMargins(a.dp(16), a.dp(8), a.dp(16), a.dp(2)) })
            note(listOfNotNull(
                if (up) "${wan.optString("proto").uppercase()} ${wan.optString("ip")} · up ${formatDuration(wan.optLong("uptime"))}" else null,
                i.optString("model").ifEmpty { null },
            ).joinToString(" · ")).apply { setTextColor(android.graphics.Color.WHITE); alpha = 0.85f }
        }

        if (!i.isNull("pending_change")) root.card(a.color(R.color.waiting_bg)) {
            row("A change is waiting for confirmation", "The router undoes it automatically if the app can't confirm it.")
            buttons("Keep change" to { a.act("Change kept") { a.api.post("confirm") } })
        }

        // Tiles: the numbers at a glance; tap for details.
        val devs = snap?.devices.orEmpty()
        val waiting = snap?.waiting?.size ?: 0
        val bad = hs?.optInt("bad_minutes") ?: 0
        val mem = i.optJSONObject("memory")
        root.tiles(listOf(
            Tile("${devs.count { it.online }}", "devices online of ${devs.size}") { a.openTab(R.id.tab_devices, R.id.chipOnline) },
            if (snap?.enforce == false) Tile("${devs.count { it.state == "pending" }}", "new, not approved yet") { a.openTab(R.id.tab_devices, R.id.chipWaiting) }
            else Tile("$waiting", "waiting for approval", if (waiting > 0) a.color(R.color.waiting) else null) { a.openTab(R.id.tab_devices, R.id.chipWaiting) },
            if (today != null && !today!!.optBoolean("available") && a.can("software"))
                Tile("Off", "data per device: tap to turn on") {
                    a.confirm("Count data per device?", "Installs nlbwmon on the router (about 100 KB). It counts each device's download " +
                        "and upload, and keeps the numbers in the router's memory, so its flash isn't worn out (they start again after a reboot).", "Install") {
                        PkgJob.run(a, "pkg_install", listOf("nlbwmon"), "Installing nlbwmon", "Data counting is on")
                    }
                }
            else Tile(today?.takeIf { it.optBoolean("available") }?.let { formatBytes(it.optLong("total")) } ?: "–", "data used today") { a.openTab(R.id.tab_devices, R.id.chipAll) },
            Tile(if (hs == null || hs.optInt("minutes") == 0) "…" else if (hs.optBoolean("alerting")) "Drops" else if (bad > 0) "Mostly ok" else "Stable",
                "connection, 24 h", if (hs?.optBoolean("alerting") == true) a.color(R.color.blocked) else null),
            Tile(if (!i.isNull("temperature")) "${i.optInt("temperature")}°C" else formatDuration(i.optLong("uptime")),
                if (!i.isNull("temperature")) "router, up ${formatDuration(i.optLong("uptime"))}" else "router uptime"),
            Tile(mem?.let { formatBytes(it.optLong("available")) } ?: "–", "memory free"),
        ))
        if (a.can("terminal")) root.card { row("Terminal", "Command line on the router") { TerminalActivity.open(a) } }
        Favourites.row(a, root)
        quickButtons(root)

        // The network as a picture, moving with the live traffic; tap for the full map.
        if (devs.isNotEmpty()) {
            root.sectionTitle("Your network")
            root.card {
                val v = NetMapView(context, interactive = false).apply {
                    showSpeeds = Prefs(a).mapSpeeds
                    groupPorts = Prefs(a).mapPorts
                    setData(devs, netmap, rates, up, NetMapPage.routerName(a), snap?.enforce == true)
                    setOnClickListener { a.openSub(NetMapPage(a)) }
                    contentDescription = "Network map. Opens the full map."
                }
                miniMap = v
                addView(v, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, a.dp(240)))
                note("Tap to open the map: zoom in, and tap a device to open it.")
            }
        }

        // Connection: ping over the last hours, with lost packets in red.
        root.sectionTitle("Connection · last 3 hours")
        root.card {
            if (hs == null || hs.optInt("minutes") == 0) {
                row("Measuring…", "Doorman checks your connection every minute.")
                buttons("Outages" to { a.openSub(OutagesPage(a)) }, outlined = true)
            } else {
                val worst = mins.maxOfOrNull { it.optJSONObject("net")?.optDouble("max") ?: 0.0 } ?: 0.0
                // What answers no pings (some gateways, some whole lines) can't be measured.
                val loss = listOfNotNull(
                    if (hs.optInt("isp_minutes", 1) > 0) "to ISP %.2f%%".format(hs.optDouble("isp_loss_pct")) else null,
                    if (hs.optInt("net_minutes", 1) > 0) "to internet %.2f%%".format(hs.optDouble("net_loss_pct")) else null)
                note(if (loss.isEmpty()) "The internet works, but nothing answers pings on this line, so lag and lost packets can't be measured."
                    else listOfNotNull(
                        if (hs.isNull("avg_ping")) null else "Average %.0f ms · worst %.0f ms".format(hs.optDouble("avg_ping"), worst),
                        "%d minute%s with lost packets (24 h)".format(bad, if (bad == 1) "" else "s"),
                        "loss " + loss.joinToString()).joinToString(" · "))
                if (mins.isNotEmpty()) {
                    addView(PingGraph(context, mins), LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT, a.dp(110)).apply { setMargins(a.dp(14), 0, a.dp(14), a.dp(2)) })
                    pingLegend()
                }
                buttons("Outages" to { a.openSub(OutagesPage(a)) }, "Report for ISP" to { shareReport(hs) }, "Speed test" to { runSpeedTest() }, outlined = true)
            }
        }
        GameMode.card(a, root, game, GameMode.lastPing)
        recent(root)
        Support.card(a, root)
    }

    /** Home on a switch: its sockets instead of the internet, WiFi and devices. */
    private fun switchHome(root: LinearLayout, i: JSONObject) {
        val bad = jacks.filter { it.warns }
        root.heroCard {
            addView(TextView(context).apply {
                text = if (bad.isEmpty()) "Switch is working" else "${bad.size} port${if (bad.size == 1) " needs" else "s need"} a look"
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineSmall)
                setTextColor(android.graphics.Color.WHITE)
                setPadding(a.dp(16), a.dp(14), a.dp(16), a.dp(2))
            })
            note(i.optString("model").ifEmpty { "OpenWrt" }).apply { setTextColor(android.graphics.Color.WHITE); alpha = 0.85f }
        }
        if (!i.isNull("pending_change")) root.card(a.color(R.color.waiting_bg)) {
            row("A change is waiting for confirmation", "The switch undoes it automatically if the app can't confirm it.")
            buttons("Keep change" to { a.act("Change kept") { a.api.post("confirm") } })
        }
        val open = { a.openSub(PortsPage(a)) }
        root.tiles(listOfNotNull(
            Tile("${jacks.count { it.up }}", "ports in use of ${jacks.size}") { open() },
            Tile(formatDuration(i.optLong("uptime")), "running"),
            if (i.isNull("temperature")) null else Tile("${i.optInt("temperature")}°C", "temperature"),
            i.optJSONObject("memory")?.let { Tile(formatBytes(it.optLong("available")), "memory free") },
        ))
        if (jacks.isNotEmpty()) {
            root.sectionTitle("Ports")
            root.card {
                addView(JacksView(context, jacks) { open() }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
                    .apply { setMargins(a.dp(10), a.dp(10), a.dp(10), 0) })
                bad.forEach { j -> note("${j.title}: ${j.trouble!!.optString("title")}") }
                buttons("Ports and cables" to { open() }, outlined = true)
            }
        }
        if (a.can("terminal")) root.card { row("Terminal", "Command line on the switch") { TerminalActivity.open(a) } }
        if (a.can("restart")) root.buttons("Reboot" to { a.reboot() }, outlined = true)
        recent(root)
    }

    private fun quickButtons(root: LinearLayout) {
        val lightsOn = info?.optBoolean("lights_on", this@HomePage.lightsOn) ?: this@HomePage.lightsOn
        val some = buildList<Pair<String, () -> Unit>> {
            if (a.can("restart", "wifi")) add("Restart WiFi" to { a.restartWifi() })
            if (!a.can("restart")) return@buildList
            add("Reboot" to { a.reboot() })
            add((if (lightsOn) "Lights off" else "Lights on") to {
                val on = !lightsOn
                this@HomePage.lightsOn = on
                a.act(if (on) "Lights on" else "Lights off") { a.api.post("lights", JSONObject().put("on", on)) }
            })
        }
        if (some.isNotEmpty()) root.buttons(*some.toTypedArray(), outlined = true)
    }

    /** Recent events: the last few; the activity log has the rest. */
    private fun recent(root: LinearLayout) {
        if (events.isNotEmpty()) {
            root.sectionTitle("Recent")
            root.card {
                events.take(3).forEach { e -> row(describe(e), time(e.optLong("time"))) }
                buttons("More" to { Manage.activity(a) }, outlined = true)
            }
        }
    }

    private fun runSpeedTest() {
        a.toast("Speed test running on the router (about 30 s)…")
        a.act {
            val r = a.api.post("speedtest")
            val up = if (r.isNull("up_bps")) "needs curl" else formatBits(r.optLong("up_bps"))
            a.runOnUiThread {
                a.confirm("Speed test", "Download ${formatBits(r.optLong("down_bps"))}\nUpload $up\n" +
                    "Ping ${r.optDouble("ping_ms")} ms · loss ${r.optInt("loss")}%" +
                    (if (r.optString("upload_needs") == "curl") "\n\nInstall curl on the router to test upload?" else ""),
                    if (r.optString("upload_needs") == "curl") "Install curl" else "OK") {
                    if (r.optString("upload_needs") == "curl")
                        a.act("curl installed") { a.api.post("install", JSONObject().put("package", "curl")) }
                }
            }
        }
    }

    private fun shareReport(s: JSONObject) {
        val w = s.optJSONObject("worst")
        val text = buildString {
            appendLine("Connection report from my router (last ${s.optInt("minutes")} minutes measured):")
            // Routers with Doorman 4.0.2 and older ping only 1.1.1.1.
            val to = if (s.has("net_minutes")) "1.1.1.1 and 8.8.8.8, the better of the two" else "1.1.1.1"
            val gateway = s.optInt("isp_minutes", 1) > 0
            appendLine(if (gateway) "- Packet loss to your gateway ${s.optString("gateway")}: ${"%.2f".format(s.optDouble("isp_loss_pct"))}%"
                else "- Your gateway ${s.optString("gateway")} doesn't answer pings, so loss is measured to the internet")
            appendLine("- Packet loss to the internet ($to): ${"%.2f".format(s.optDouble("net_loss_pct"))}%")
            appendLine("- Minutes with 3 or more lost pings out of 60: ${s.optInt("bad_minutes")}")
            if (!s.isNull("avg_ping")) appendLine("- Average ping to the internet: ${"%.1f".format(s.optDouble("avg_ping"))} ms")
            if (w != null) appendLine("- Worst minute: ${time(w.optLong("time"))}, " + listOfNotNull(
                w.optJSONObject("isp")?.let { "${it.optInt("lost")} of 60 pings lost to your gateway" },
                w.optJSONObject("net")?.let { "${it.optInt("lost")} of 60 pings lost to the internet" }).joinToString())
            appendLine()
            appendLine((if (gateway) "My router pings your gateway once a second. Loss there means packets are lost between my connection and your network. " else "") +
                "Please check my line and the equipment it connects to.")
        }
        a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_SUBJECT, "Packet loss on my connection").putExtra(Intent.EXTRA_TEXT, text), "Send report"))
    }

    private fun time(t: Long) = SimpleDateFormat("d MMM HH:mm", Locale.getDefault()).format(Date(t * 1000))

    private fun describe(e: JSONObject): String {
        val d = e.optJSONObject("data") ?: JSONObject()
        return when (e.optString("kind")) {
            "new_device" -> "New device: ${d.optString("hostname").ifEmpty { d.optString("mac") }}"
            "temp_over" -> "24 hours are over: ${d.optString("name").ifEmpty { d.optString("hostname").ifEmpty { d.optString("mac") } }} waits again"
            "device_approved" -> "Approved ${d.optString("mac")}"
            "device_blocked" -> "Blocked ${d.optString("mac")}"
            "wan_down" -> "Internet went down"
            "wan_up" -> "Internet came back"
            "failover" -> "Switched to the backup internet"
            "failback" -> "Back on the main internet"
            "isp_loss" -> "ISP dropping packets"
            "isp_ok" -> "Connection back to normal"
            "boot" -> "Doorman started on the router"
            "reboot" -> "Router reboot from the app"
            "applied" -> "Settings changed"
            "confirmed" -> "Settings change kept"
            "reverted" -> "Settings change undone automatically"
            "taken_back" -> "The router took back a change it tried"
            "holiday" -> if (d.optBoolean("on")) "Holiday mode turned on" else if (d.optBoolean("by_itself")) "Holiday mode is over" else "Holiday mode turned off"
            "download" -> if (d.optBoolean("ok")) "Downloaded ${d.optString("name")}" else "Download failed: ${d.optString("name")}"
            "visitor" -> d.optString("name").ifEmpty { "A visitor" } + if (d.optBoolean("back")) " came back" else " came, with a visitor card"
            "port_closed" -> "${d.optString("name").ifEmpty { "Port forward" }} (port ${d.optString("port")}) closed by itself"
            "holiday_blocked" -> "Holiday mode blocked ${d.optString("hostname").ifEmpty { d.optString("mac") }}"
            "service" -> "Program ${d.optString("name")}: ${d.optString("action")}"
            "protection" -> if (d.optBoolean("on")) "Protection turned on" else "Protection turned off"
            "guest_off" -> "Guest WiFi turned off (timer)"
            "speedtest" -> "Speed test: ${formatBits(d.optLong("down_bps"))} down"
            "lights" -> if (d.optBoolean("on")) "Lights on" else "Lights off"
            "daily_summary" -> "Morning summary sent"
            "wake" -> "Woke ${d.optString("mac")}"
            "bufferbloat" -> "Lag test: grade ${d.optString("grade")}"
            "gamemode" -> if (d.optBoolean("on")) "Game mode on" else "Game mode off"
            "data_reset" -> "New month: data count reset for ${d.optString("name").ifEmpty { d.optString("mac") }}"
            else -> GuardService.describe(e.optString("kind"), d)?.let { (t, x) -> "$t: $x" }
                ?: e.optString("kind").replace('_', ' ')
        }
    }
}
