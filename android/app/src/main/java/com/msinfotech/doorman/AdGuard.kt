package com.msinfotech.doorman

import android.content.Intent
import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/** The "Ad blocking" card: AdGuard Home on the router. */
object AdGuard {
    fun card(a: MainActivity, root: LinearLayout, g: JSONObject?) {
        g ?: return
        val canChange = a.can("adblock")
        root.sectionTitle("Ad blocking (AdGuard Home)")
        root.card {
            when {
                !g.optBoolean("installed") -> {
                    note("AdGuard Home blocks ads and trackers for every device at home, using the router as the DNS server.")
                    if (canChange && a.can("software")) row("Install AdGuard Home", "Then pick a login, and Doorman sets up the rest") {
                        a.confirm("Install AdGuard Home?", "Installs the adguardhome package on the router (about 10 MB).", "Install") {
                            a.act("AdGuard Home installed") { a.api.post("install", JSONObject().put("package", "adguardhome")) }
                        }
                    }
                }
                g.optBoolean("needs_setup") -> {
                    note("AdGuard Home is installed but not set up yet. Doorman can do its setup for you: " +
                        "pick a login, and the router's DNS is sent through it.")
                    if (canChange) buttons("Set up" to { setup(a, true) })
                }
                !g.optBoolean("running") -> row("AdGuard Home is not running", "Start it in LuCI: System → Startup → adguardhome")
                !g.optBoolean("connected") || g.optBoolean("login") -> {
                    note(if (g.optBoolean("login")) "AdGuard Home didn't accept the saved login. Connect again."
                         else "Connect once with your AdGuard Home login. It's kept on the router only.")
                    if (canChange) buttons("Connect" to { login(a) })
                }
                g.has("error") -> row("Can't read AdGuard Home", g.optString("error"))
                else -> {
                    if (!g.optBoolean("wired")) {
                        row("Not blocking anything yet", "The router's DNS doesn't go through AdGuard Home (port ${g.optInt("dns_port")}).")
                        if (canChange) buttons("Send DNS through it" to {
                            a.act("DNS now goes through AdGuard Home") { a.api.post("adguard_dns", JSONObject().put("on", true)) }
                        })
                    }
                    status(a, this, g, canChange)
                }
            }
        }
    }

    /** One line for the Router tab. */
    fun summary(g: JSONObject): String {
        val q = g.optLong("queries")
        return when {
            !g.optBoolean("installed") -> "Not installed"
            g.optBoolean("needs_setup") -> "Not set up yet"
            !g.optBoolean("running") -> "Not running"
            !g.optBoolean("connected") || g.optBoolean("login") -> "Log in to see it"
            g.has("error") -> "Can't read AdGuard Home"
            !g.optBoolean("wired") -> "Not blocking anything yet"
            g.optLong("paused_ms") > 0 -> "Paused"
            !g.optBoolean("protection") -> "Off"
            else -> "On" + if (q > 0) " · %.0f%% blocked in 24 hours".format(g.optLong("blocked") * 100.0 / q) else ""
        }
    }

    private fun status(a: MainActivity, c: LinearLayout, g: JSONObject, canChange: Boolean) = with(c) {
        val on = g.optBoolean("protection")
        val paused = g.optLong("paused_ms")
        val q = g.optLong("queries"); val b = g.optLong("blocked")
        if (canChange) switchRow("Block ads and trackers",
            if (on) "On" else if (paused > 0) "Paused, back on in ${paused / 60000 + 1} min" else "Off", on) { v ->
            a.act(if (v) "Ad blocking on" else "Ad blocking off") { a.api.post("adguard_set", JSONObject().put("enabled", v)) }
        } else row("Block ads and trackers", if (on) "On" else "Off")
        row("Last 24 hours", "%,d lookups · %,d blocked (%.1f%%)".format(q, b, if (q > 0) b * 100.0 / q else 0.0))
        if (canChange && on) buttons("Pause 10 min" to { pause(a, 10) }, "Pause 1 hour" to { pause(a, 60) }, outlined = true)

        val top = g.optJSONArray("top_blocked")?.objects().orEmpty()
        if (top.isNotEmpty()) row("Most blocked", top.take(5).joinToString("\n") { "${it.optString("name")}  (${it.optLong("count")})" })
        val clients = g.optJSONArray("top_clients")?.objects().orEmpty()
        if (clients.isNotEmpty()) row("Busiest devices", clients.take(3).joinToString("\n") { "${it.optString("name")}  (${it.optLong("count")})" })

        val filters = g.optJSONArray("filters")?.objects().orEmpty()
        filters.forEach { f ->
            val sub = "%,d rules".format(f.optLong("rules"))
            if (canChange) switchRow(f.optString("name").ifEmpty { f.optString("url") }, sub, f.optBoolean("enabled")) { v ->
                a.act("Saved") { a.api.post("adguard_filter", JSONObject().put("url", f.optString("url")).put("enabled", v)) }
            } else row(f.optString("name"), sub + if (f.optBoolean("enabled")) "" else " · off")
        }
        row("Recent lookups", "See what was blocked" + if (canChange) "; block or allow a site" else "") { queries(a, canChange) }
        if (canChange) {
            buttons("Update lists" to { a.act("Lists updated") { a.api.post("adguard_refresh") } },
                    "Open AdGuard Home" to { a.startActivity(Intent(a, RouterActivity::class.java).putExtra(RouterActivity.MODE, RouterActivity.ADGUARD)) },
                    outlined = true)
        }
    }

    private fun pause(a: MainActivity, minutes: Int) =
        a.act("Paused for $minutes min") { a.api.post("adguard_set", JSONObject().put("enabled", false).put("minutes", minutes)) }

    /** First-time setup done by the router: a new login, DNS port, dnsmasq forwarding. */
    private fun setup(a: MainActivity, fresh: Boolean) {
        a.formDialog("Set up AdGuard Home", listOf(Triple("Username", "admin", TEXT), Triple("Password (8+ characters)", "", PASSWORD)),
            ok = "Set up", message = "This becomes AdGuard Home's login. It's stored on the router, not on this phone. " +
                "Afterwards every device at home gets ads blocked through the router's DNS.") { (u, p) ->
            if (fresh && p.length < 8) { a.toast("The password needs at least 8 characters"); return@formDialog }
            a.act("AdGuard Home is set up") { a.api.post("adguard_setup", JSONObject().put("user", u).put("pass", p)) }
        }
    }

    private fun login(a: MainActivity) {
        a.formDialog("AdGuard Home login", listOf(Triple("Username", "", TEXT), Triple("Password", "", PASSWORD)),
            ok = "Connect", message = "The login you made in AdGuard Home's setup. It's stored on the router, not on this phone.") { (u, p) ->
            a.act("Connected") { a.api.post("adguard_login", JSONObject().put("user", u).put("pass", p)) }
        }
    }

    private fun queries(a: MainActivity, canChange: Boolean) {
        a.act {
            val list = a.api.get("adguard_log", "n=150").optJSONArray("entries")?.objects().orEmpty()
            a.runOnUiThread {
                val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
                lateinit var dialog: androidx.appcompat.app.AlertDialog
                if (list.isEmpty()) box.note("No lookups yet.")
                list.forEach { e ->
                    val d = e.optString("domain")
                    val blocked = e.optBoolean("blocked")
                    box.row(d, (if (blocked) "Blocked" else "Allowed") + " · " + e.optString("client"),
                        trailing = if (canChange) (if (blocked) "Allow" else "Block") else null,
                        onClick = if (!canChange) null else ({
                            val action = if (blocked) "allow" else "block"
                            a.confirm(if (blocked) "Allow $d?" else "Block $d?",
                                if (blocked) "Every device can reach $d again." else "No device at home can reach $d.",
                                if (blocked) "Allow" else "Block") {
                                dialog.dismiss()
                                a.act(if (blocked) "Allowed" else "Blocked") {
                                    a.api.post("adguard_rule", JSONObject().put("domain", d).put("action", action))
                                }
                            }
                        }))
                }
                dialog = MaterialAlertDialogBuilder(a).setTitle("Recent lookups")
                    .setView(ScrollView(a).apply { addView(box) })
                    .setPositiveButton("Close", null).show()
            }
        }
    }
}
