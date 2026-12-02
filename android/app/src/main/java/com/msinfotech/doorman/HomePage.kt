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
        health = a.api.get("health", "hours=24&minutes=180")
        events = a.api.events(0).optJSONArray("events")?.objects()?.takeLast(8)?.reversed().orEmpty()
        rates = a.api.speed()
        game = try { a.api.get("game") } catch (e: Exception) { null }
        Updater.check(a, force)
    }

    private var game: JSONObject? = null
    private var ticks = 0

    override suspend fun tick(): Boolean {
        rates = try { a.api.speed() } catch (e: Exception) { return false }
        // While game mode is on, ping is measured live (every ~20 s).
        val down = rates.values.sumOf { it.down }; val upr = rates.values.sumOf { it.up }
        speedText?.text = "↓ ${formatBits(down)}   ↑ ${formatBits(upr)}"
        // Only the live ping needs a full redraw; speed is updated in place.
        if (game?.optBoolean("on") == true && ticks++ % 5 == 0) try { GameMode.pingNow(a); return true } catch (e: Exception) {}
        return speedText == null
    }

    private var speedText: TextView? = null

    override fun render(root: LinearLayout) {
        speedText = null
        errorCard(root)
        val i = info ?: run { root.card { row("Connecting to your router…", "Through the app's own Tailscale connection") }; return }
        val wan = i.optJSONObject("wan") ?: JSONObject()
        Updater.card(a, root)

        // Status card
        root.card(a.attrColor(com.google.android.material.R.attr.colorPrimaryContainer)) {
            val up = wan.optBoolean("up")
            addView(TextView(context).apply {
                text = if (up) "Online" else "Internet down"
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineMedium)
                setTextColor(a.color(if (up) R.color.approved else R.color.blocked))
                setPadding(a.dp(18), a.dp(16), a.dp(18), 0)
            })
            note(listOf(i.optString("model"), i.optString("firmware")).filter { it.isNotEmpty() }.joinToString(" · "))
            val down = rates.values.sumOf { it.down }; val upr = rates.values.sumOf { it.up }
            speedText = (row("Speed now", "↓ ${formatBits(down)}   ↑ ${formatBits(upr)}").getChildAt(0) as? LinearLayout)?.getChildAt(1) as? TextView
            if (up) row("Internet", "${wan.optString("proto").uppercase()} · ${wan.optString("ip")} · up ${formatDuration(wan.optLong("uptime"))}")
            row("Router", "Up ${formatDuration(i.optLong("uptime"))}" +
                (if (!i.isNull("temperature")) " · ${i.optInt("temperature")}°C" else "") +
                " · load ${"%.2f".format(i.optJSONArray("load")?.optDouble(0) ?: 0.0)}" +
                i.optJSONObject("memory")?.let { m -> " · ${formatBytes(m.optLong("available"))} free" }.orEmpty())
        }

        if (!i.isNull("pending_change")) root.card(a.color(R.color.waiting_bg)) {
            row("A change is waiting for confirmation", "The router undoes it automatically if the app can't confirm it.")
            buttons("Keep change" to { a.act("Change kept") { a.api.post("confirm") } })
        }

        // Health
        val s = health?.optJSONObject("summary")
        root.sectionTitle("Connection health · last 24 h")
        root.card {
            if (s == null || s.optInt("minutes") == 0) {
                row("Measuring…", "Doorman checks your connection every minute.")
            } else {
                val bad = s.optInt("bad_minutes")
                row(if (s.optBoolean("alerting")) "Your ISP is dropping packets right now" else if (bad > 0) "Some short drops" else "Stable",
                    "Loss to ISP gateway ${"%.2f".format(s.optDouble("isp_loss_pct"))}% · to internet ${"%.2f".format(s.optDouble("net_loss_pct"))}%")
                row("Average ping", "${"%.1f".format(s.optDouble("avg_ping"))} ms · $bad bad minutes of ${s.optInt("minutes")}")
                health?.optJSONArray("minutes")?.objects()?.let { mins ->
                    if (mins.isNotEmpty()) addView(LossGraph(context, mins), LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT, a.dp(64)).apply { setMargins(a.dp(18), 0, a.dp(18), a.dp(8)) })
                }
                buttons("Report for ISP" to { shareReport(s) }, "Speed test" to { runSpeedTest() })
            }
        }
        GameMode.card(a, root, game, GameMode.lastPing)
        renderQuickActions(root)
    }

    private fun renderQuickActions(root: LinearLayout) {
        // Quick actions
        root.sectionTitle("Quick actions")
        root.card {
            row("Restart WiFi", "WiFi devices reconnect in a few seconds", icon = R.drawable.ic_wifi) {
                a.confirm("Restart WiFi?", "WiFi drops for a few seconds.", "Restart") {
                    a.act("WiFi restarting") { a.api.post("wifi_restart") }
                }
            }
            row("Reboot router", "Internet is down for about a minute", icon = R.drawable.ic_refresh) {
                a.confirm("Reboot router?", "Everything goes offline for about a minute. The app reconnects by itself.", "Reboot") {
                    a.act("Router rebooting") { a.api.post("reboot") }
                }
            }
            // The router remembers whether "all lights off" is on (older routers don't say).
            val lightsOn = info?.optBoolean("lights_on", this@HomePage.lightsOn) ?: this@HomePage.lightsOn
            row(if (lightsOn) "Turn router lights off" else "Turn router lights on", null, icon = R.drawable.ic_shield) {
                val on = !lightsOn
                this@HomePage.lightsOn = on
                a.act(if (on) "Lights on" else "Lights off") { a.api.post("lights", JSONObject().put("on", on)) }
            }
            row("Router settings (LuCI)", "Opens already logged in", icon = R.drawable.ic_tune) {
                a.startActivity(Intent(a, RouterActivity::class.java))
            }
        }

        // Recent events
        if (events.isNotEmpty()) {
            root.sectionTitle("Recent activity")
            root.card { events.forEach { e -> row(describe(e), time(e.optLong("time"))) } }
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
            appendLine("- Packet loss to your gateway ${s.optString("gateway")}: ${"%.2f".format(s.optDouble("isp_loss_pct"))}%")
            appendLine("- Packet loss to the internet (1.1.1.1): ${"%.2f".format(s.optDouble("net_loss_pct"))}%")
            appendLine("- Minutes with 3 or more lost pings out of 60: ${s.optInt("bad_minutes")}")
            appendLine("- Average ping to the internet: ${"%.1f".format(s.optDouble("avg_ping"))} ms")
            if (w != null) appendLine("- Worst minute: ${time(w.optLong("time"))}, ${w.optJSONObject("isp")?.optInt("lost") ?: 0} of 60 pings lost to your gateway")
            appendLine()
            appendLine("My router pings your gateway once a second. Loss there means packets are lost between my connection and your network. Please check my line and the equipment it connects to.")
        }
        a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_SUBJECT, "Packet loss on my connection").putExtra(Intent.EXTRA_TEXT, text), "Send report"))
    }

    private fun time(t: Long) = SimpleDateFormat("d MMM HH:mm", Locale.getDefault()).format(Date(t * 1000))

    private fun describe(e: JSONObject): String {
        val d = e.optJSONObject("data") ?: JSONObject()
        return when (e.optString("kind")) {
            "new_device" -> "New device: ${d.optString("hostname").ifEmpty { d.optString("mac") }}"
            "device_approved" -> "Approved ${d.optString("mac")}"
            "device_blocked" -> "Blocked ${d.optString("mac")}"
            "wan_down" -> "Internet went down"
            "wan_up" -> "Internet came back"
            "isp_loss" -> "ISP dropping packets"
            "isp_ok" -> "Connection back to normal"
            "boot" -> "Doorman started on the router"
            "reboot" -> "Router reboot from the app"
            "applied" -> "Settings changed"
            "confirmed" -> "Settings change kept"
            "reverted" -> "Settings change undone automatically"
            "protection" -> if (d.optBoolean("on")) "Protection turned on" else "Protection turned off"
            "guest_off" -> "Guest WiFi turned off (timer)"
            "speedtest" -> "Speed test: ${formatBits(d.optLong("down_bps"))} down"
            "lights" -> if (d.optBoolean("on")) "Lights on" else "Lights off"
            "wake" -> "Woke ${d.optString("mac")}"
            "bufferbloat" -> "Lag test: grade ${d.optString("grade")}"
            "gamemode" -> if (d.optBoolean("on")) "Game mode on" else "Game mode off"
            "data_reset" -> "New month: data count reset for ${d.optString("name").ifEmpty { d.optString("mac") }}"
            else -> GuardService.describe(e.optString("kind"), d)?.let { (t, x) -> "$t: $x" }
                ?: e.optString("kind").replace('_', ' ')
        }
    }
}
