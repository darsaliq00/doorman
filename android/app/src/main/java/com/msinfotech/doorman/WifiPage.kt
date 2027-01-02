package com.msinfotech.doorman

import android.widget.LinearLayout
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.launch
import org.json.JSONObject

/** WiFi networks, radios and guest WiFi, managed in the app instead of LuCI. */
class WifiPage(a: MainActivity) : Page(a) {
    private var data: JSONObject? = null

    private var steer: JSONObject? = null
    private var night: JSONObject? = null

    override suspend fun load() {
        if (a.isSwitch) return
        data = a.api.get("wifi")
        steer = try { a.api.get("wifi_steer") } catch (e: Exception) { null }   // routers before 2.9.8
        night = try { a.api.get("night_channel").takeIf { it.has("on") } } catch (e: Exception) { null }   // before 4.10.0
        catchUp()
    }

    private var caughtUp = false

    /** Once per app start: access points that missed a change because they were off. */
    private fun catchUp() {
        val main = Prefs(a).current ?: return
        val stamp = data?.optString("stamp").orEmpty()
        if (caughtUp || stamp.isEmpty()) return
        caughtUp = true
        a.lifecycleScope.launch {
            try {
                val old = WifiCopy.followers(a, main.id).filter { r ->
                    val w = try { Api(a, r.id).get("wifi") } catch (e: Exception) { null }
                    val c = w?.optJSONObject("copied")
                    // Never copied: it was off when it was picked. One that undid its last copy waits for a person.
                    w?.has("stamp") == true && (c == null || c.optString("stamp") != stamp && c.optString("state") == "ok")
                }
                if (old.isEmpty()) return@launch
                val p = Api(a, main.id).get("wifi_profile")
                val done = old.map { WifiCopy.copy(a, p, main.name, it, quiet = true) }.filter { it.error == null }
                if (done.isNotEmpty()) a.toast("The WiFi change is now on " + done.joinToString(", ") { it.router.name } + " too")
            } catch (e: kotlinx.coroutines.CancellationException) { throw e
            } catch (e: Exception) { }
        }
    }

    private val radios get() = data?.optJSONArray("radios")?.objects().orEmpty()
    private val networks get() = data?.optJSONArray("networks")?.objects().orEmpty().filter { !it.optBoolean("guest") }
    private fun bandOf(n: JSONObject) = radios.firstOrNull { it.optString("id") == n.optString("radio") }?.let { band(it.optString("band")) }.orEmpty()
    private fun clients(n: JSONObject) = n.optJSONArray("clients")?.length() ?: 0

    /** One WiFi, the guest WiFi or a radio, on a screen of its own. */
    private inner class Part(private val name: () -> String, private val draw: (LinearLayout) -> Unit) : SubPage(a) {
        override val title get() = name()
        override suspend fun load() = this@WifiPage.load()
        override fun render(root: LinearLayout) {
            errorCard(root)
            if (data == null) { if (error == null) root.card { row("Loading WiFi…") } } else draw(root)
        }
    }

    /** The menu: a row for each WiFi, with what's behind it on a screen of its own. */
    override fun render(root: LinearLayout) {
        errorCard(root)
        if (a.isSwitch) { root.card { row("A switch has no WiFi", "The WiFi settings are on your main router. Tap the title bar to switch to it.") }; return }
        val d = data ?: run { root.card { row("Loading WiFi…") }; return }
        val change = a.can("wifi")

        root.sectionTitle("Your WiFi")
        root.card {
            networks.forEach { n ->
                row(n.optString("ssid"), if (n.optBoolean("enabled")) "${bandOf(n)} · On · ${clients(n)} connected" else "${bandOf(n)} · Off",
                    icon = R.drawable.ic_wifi) { a.openSub(network(n.optString("id"))) }
            }
            val g = d.optJSONObject("guest") ?: JSONObject()
            row(GUEST, when {
                !g.optBoolean("exists") -> "For visitors: internet only"
                !g.optBoolean("enabled") -> "Off"
                else -> "On · ${g.optJSONArray("networks")?.objects().orEmpty().sumOf { clients(it) }} connected"
            }) { a.openSub(guest()) }
        }
        steer?.let { s -> oneName(root, s) }
        if (change && d.has("stamp")) root.card {
            row(WifiKeysPage.PEOPLE, "Take one away without a new password for everyone") { a.openSub(WifiKeysPage(a, false)) }
            val to = Prefs(a).current?.let { WifiCopy.followers(a, it.id) }.orEmpty()
            row(WifiCopy.TITLE, if (to.isEmpty()) "Change the name or password once, for all your routers" else "Followed by " + to.joinToString(", ") { it.name }) { a.openSub(WifiCopyPage(a)) }
        }
        d.optJSONObject("copied")?.takeIf { it.optLong("at") > 0 && it.optString("from").isNotEmpty() }?.let { c ->
            root.card { row("This WiFi comes from ${c.optString("from")}", if (c.optBoolean("changed")) "It was changed here since. The next copy from there replaces that."
                else "Change names and passwords there: the next copy replaces what is changed here.", icon = R.drawable.ic_m_info) }
        }

        root.sectionTitle("Tools")
        root.card {
            row("WiFi doctor", "Signal of every device, and the quietest channel", icon = R.drawable.ic_wifi) { WifiDoctor.open(a) }
            if (change) row("Best channel", "Listens to the WiFi around you and offers a quieter channel") { WifiDoctor.scan(a) }
            night?.let { n ->
                val last = n.optJSONArray("moves")?.objects()?.firstOrNull()
                val sub = "At ${n.optInt("hour")} o'clock, only when another one is clearly better" + (last?.let { l ->
                    "\nLast: " + (if (l.optBoolean("ok")) "${band(l.optString("band"))} moved from ${l.optInt("from")} to ${l.optInt("to")}, ${OutagesPage.time(l.optLong("time"))}"
                        else "tried channel ${l.optInt("to")} and went back, ${OutagesPage.time(l.optLong("time"))}") } ?: "")
                if (change) switchRow("Best channel by itself at night", sub, n.optBoolean("on")) { v ->
                    a.act(if (v) "On. The WiFi is gone for a few seconds when it moves" else "Off") { a.api.post("night_channel_set", JSONObject().put("on", v)) }
                } else row("Best channel by itself at night", if (n.optBoolean("on")) "On" else "Off")
            }
            row("WiFi walk test", "Measure every room with this phone and find the weak spots") { a.openSub(WalkPage(a)) }
            row("WiFi radar", "Your devices, the way to the router, and the networks around you") { a.openSub(RadarPage(a)) }
            if (a.can("owner")) row("Room radar", "Which room a phone is in, and who a stranger on your WiFi is") { a.openSub(RoomRadarPage(a)) }
            row("Mesh WiFi", "More WiFi range with a second router, no cable needed") {
                a.startActivity(android.content.Intent(a, MeshActivity::class.java))
            }
            if (a.can("restart", "wifi")) row("Restart WiFi", "Fixes most WiFi hiccups; devices reconnect in seconds", icon = R.drawable.ic_refresh) { a.restartWifi() }
        }

        root.sectionTitle(RADIOS)
        root.card {
            radios.forEach { r ->
                row("${band(r.optString("band"))} radio", if (r.optBoolean("enabled"))
                    "Channel ${r.optString("live_channel", r.optString("channel"))} · ${width(r.optString("htmode"))}" else "Off",
                    icon = R.drawable.ic_m_tune) { a.openSub(radio(r.optString("id"))) }
            }
        }
    }

    fun guest(): SubPage = Part({ GUEST }, ::guestPart)

    private fun network(id: String): SubPage = Part({ networks.firstOrNull { it.optString("id") == id }?.optString("ssid") ?: "WiFi" }) { root ->
        val n = networks.firstOrNull { it.optString("id") == id } ?: run { root.card { row("This WiFi is gone") }; return@Part }
        val change = a.can("wifi")
        root.card {
            row(n.optString("ssid"), "${bandOf(n)} · ${clients(n)} connected", icon = R.drawable.ic_wifi)
            if (change) buttons("Share with QR" to { shareQr(id) })
        }
        if (change) root.card {
            switchRow("On", null, n.optBoolean("enabled")) { on ->
                a.act(if (on) "WiFi on" else "WiFi off") { a.api.change("wifi_set", JSONObject().put("id", id).put("enabled", on)) }
            }
            row("Change name", n.optString("ssid")) {
                a.formDialog("WiFi name", listOf(Triple("Name", n.optString("ssid"), TEXT))) { (s) ->
                    a.act("Name changed") { a.api.change("wifi_set", JSONObject().put("id", id).put("ssid", s)); WifiCopy.after(a) }
                }
            }
            row("Change password", "Devices must reconnect with the new password") {
                a.formDialog("New WiFi password", listOf(Triple("Password (8–63 characters)", "", PASSWORD))) { (k) ->
                    a.act("Password changed") { a.api.change("wifi_set", JSONObject().put("id", id).put("key", k)); WifiCopy.after(a) }
                }
            }
            switchRow("Hidden", "Doesn't show up in WiFi lists", n.optBoolean("hidden")) { on ->
                a.act("Saved") { a.api.change("wifi_set", JSONObject().put("id", id).put("hidden", on)); WifiCopy.after(a) }
            }
        }
    }

    private fun guestPart(root: LinearLayout) {
        val g = data?.optJSONObject("guest") ?: JSONObject()
        val change = a.can("guest")
        root.card {
            if (!g.optBoolean("exists")) {
                row("Guest WiFi", "A separate network for visitors: internet only, no access to your devices.")
                if (change) buttons("Set up guest WiFi" to { setupGuest(null) })
                row(WifiKeysPage.PASSES, "A QR code for one visitor, that ends by itself. Needs guest WiFi first") { a.openSub(WifiKeysPage(a, true)) }
            } else {
                val gn = g.optJSONArray("networks")?.objects().orEmpty()
                val ssid = gn.firstOrNull()?.optString("ssid").orEmpty()
                switchRow(ssid.ifEmpty { "Guest WiFi" }, if (g.optBoolean("enabled")) "On · ${gn.sumOf { clients(it) }} connected" else "Off", g.optBoolean("enabled")) { on ->
                    a.act(if (on) "Guest WiFi on" else "Guest WiFi off") { a.api.change("guest_enable", JSONObject().put("on", on)) }
                }.isEnabled = change
                if (g.optLong("off_at") > 0) note("Turns off by itself at " +
                    java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date(g.optLong("off_at") * 1000)))
                if (change) row("Name, password and timer") { setupGuest(ssid) }
                if (g.has("rotate") && change) row("New guest password", GuestPassword.text(g)) {
                    GuestPassword.open(a) { gn.firstOrNull()?.optString("id")?.let { shareQr(it) } }
                }
                if (data?.has("stamp") == true || change) row(WifiKeysPage.PASSES, "A QR code for one visitor, that ends by itself") { a.openSub(WifiKeysPage(a, true)) }
                row("Login page for guests", "Guests see your page and tap Connect, with a code if you like") { Portal.open(a) }
                if (change) gn.firstOrNull()?.optString("id")?.let { gid -> buttons("Share with QR" to { shareQr(gid) }) }
                if (change && NfcTag.has(a)) gn.firstOrNull()?.optString("id")?.let { gid ->
                    row("NFC sticker", "Guests hold their Android phone against it and are online") { sticker(gid, g.optString("rotate").let { it.isNotEmpty() && it != "off" && it != "null" }) } }
            }
        }
    }

    private fun radio(id: String): SubPage = Part({ radios.firstOrNull { it.optString("id") == id }?.let { "${band(it.optString("band"))} radio" } ?: "Radio" }) { root ->
        val r = radios.firstOrNull { it.optString("id") == id } ?: run { root.card { row("This radio is gone") }; return@Part }
        root.card {
            switchRow("Radio on", "When off, there is no WiFi on ${band(r.optString("band"))}", r.optBoolean("enabled")) { on ->
                a.act("Saved") { a.api.change("radio_set", JSONObject().put("id", id).put("enabled", on)) }
            }.isEnabled = a.can("wifi")
            row("Channel", r.optString("channel") + r.optString("live_channel").let { if (it.isEmpty() || it == r.optString("channel")) "" else ", now on $it" },
                onClick = a.may("wifi") { pickChannel(id, r.optString("band")) })
            row("Channel width", width(r.optString("htmode")), onClick = a.may("wifi") { pickWidth(id, r.optString("htmode"), r.optString("band")) })
        }
    }

    /** From the search: the setting that starts with [at], of the WiFi or radio it's about. Asks which one if there are more. */
    fun find(at: String, ofRadio: Boolean = false) = a.act {
        if (data == null) load()
        val all = if (ofRadio) radios.map { "${band(it.optString("band"))} radio" to it.optString("id") }
            else networks.map { "${it.optString("ssid")}\n${bandOf(it)}" to it.optString("id") }
        a.runOnUiThread {
            fun open(id: String) = a.openPart(R.id.tab_wifi, if (ofRadio) radio(id) else network(id), at)
            if (all.size == 1) open(all[0].second)
            else if (all.isEmpty()) a.openTab(R.id.tab_wifi)
            else MaterialAlertDialogBuilder(a).setTitle(if (ofRadio) "Which radio?" else "Which WiFi?")
                .setTiles(all.map { it.first }.toTypedArray()) { _, i -> open(all[i].second) }.show()
        }
    }

    companion object {
        const val GUEST = "Guest WiFi"
        const val RADIOS = "Radios"
    }

    /** One name for 2.4 and 5 GHz; the router moves each device to the better band. */
    private fun oneName(root: LinearLayout, s: JSONObject) {
        val nets = s.optJSONArray("networks")?.objects().orEmpty().filter { it.optBoolean("enabled") }
        if (nets.size < 2) return
        val on = s.optBoolean("on")
        root.card {
            switchRow("One WiFi name for 2.4 and 5 GHz",
                if (on) "On: devices near the router use 5 GHz, far ones 2.4 GHz" + if (!s.optBoolean("running")) " (steering not running)" else ""
                else "Off: " + nets.joinToString(" and ") { "\"${it.optString("ssid")}\" (${band(it.optString("band"))})" },
                on) { want ->
                if (want) enableOneName(s, nets) else a.confirm("Separate names again?",
                    "The networks get their old names back. Devices on the 5 GHz network have to join it again.", "Separate") {
                    a.act("Separate names again") { a.api.change("wifi_steer_set", JSONObject().put("on", false)); WifiCopy.after(a) }
                }
                // The switch follows the router after it answers.
                a.redraw()
            }.isEnabled = a.can("wifi")
        }
    }

    private fun enableOneName(s: JSONObject, nets: List<JSONObject>) {
        val base = nets.first()
        val others = nets.drop(1).filter { it.optString("ssid") != base.optString("ssid") }
        val moved = others.sumOf { it.optInt("clients") }
        val msg = buildString {
            append("Both bands get one name and password. The router then moves each device: to 5 GHz (faster) when it's near, ")
            append("to 2.4 GHz (reaches further) when it's far.")
            if (others.isNotEmpty()) append("\n\n" + others.joinToString { "\"${it.optString("ssid")}\"" } +
                " goes away" + (if (moved > 0) ": its $moved connected device(s) must join the new name" else "") + ".")
            if (!s.optBoolean("usteer")) append("\n\nThe usteer package (about 60 KB) is installed first.")
        }
        a.formDialog("One WiFi name", listOf(
            Triple("Name", base.optString("ssid"), TEXT),
            Triple("Password (blank = keep the ${band(base.optString("band"))} one)", "", PASSWORD),
        ), message = msg, ok = "Turn on") { (name, key) ->
            val set = JSONObject().put("ssid", name)
            if (key.isNotEmpty()) set.put("key", key)
            a.act {
                if (!s.optBoolean("usteer")) {
                    a.api.post("pkg_install", JSONObject().put("name", "usteer"))
                    var ok = false
                    for (i in 0 until 90) {
                        kotlinx.coroutines.delay(2000)
                        if (try { a.api.get("wifi_steer").optBoolean("usteer") } catch (e: Exception) { false }) { ok = true; break }
                    }
                    if (!ok) throw Exception("usteer didn't install: see Store for details")
                }
                val r = a.api.change("wifi_steer_set", JSONObject().put("on", true).put("set", set))
                if (!r.optBoolean("checking")) { a.toast("One WiFi name on"); return@act }   // routers before 3.4.2
                // The router checks in the background that the WiFi comes back
                // (up to about a minute). The phone may drop off WiFi meanwhile.
                a.toast("Checking the WiFi comes back (up to a minute)…")
                var res: JSONObject? = null
                for (i in 0 until 50) {
                    kotlinx.coroutines.delay(2500)
                    val c = try { a.api.get("wifi_steer").optJSONObject("check") } catch (e: Exception) { null } ?: continue
                    if (c.optString("state") != "checking") { res = c; break }
                }
                when {
                    res == null -> a.info("One WiFi name", "The router is still checking. Open the WiFi page again in a minute to see if one name stayed on.")
                    res.optString("state") == "failed" -> a.info("One WiFi name didn't work", res.optString("error"))
                    res.has("note") -> a.info("One WiFi name on", res.optString("note"))
                    else -> a.toast("One WiFi name on")
                }
                if (res?.optString("state") == "ok") WifiCopy.after(a)
            }
        }
    }

    fun setupGuest(current: String?) {
        a.formDialog("Guest WiFi", listOf(
            Triple("Name", current ?: "Guest", TEXT),
            Triple("Password (8–63 characters, empty = keep/random)", "", PASSWORD),
            Triple("Turn off after hours (0 = never)", "0", NUMBER),
        ), ok = "Save and turn on") { (name, key, hours) ->
            val body = JSONObject().put("ssid", name).put("enabled", true).put("hours", hours.toIntOrNull() ?: 0)
            if (key.isNotEmpty()) body.put("key", key)
            a.act("Guest WiFi on") { a.api.change("guest_setup", body) }
        }
    }

    private fun shareQr(id: String) {
        a.act {
            val full = a.api.get("wifi", "reveal=1")
            val all = full.optJSONArray("networks")?.objects().orEmpty() + full.optJSONObject("guest")?.optJSONArray("networks")?.objects().orEmpty()
            val n = all.firstOrNull { it.optString("id") == id } ?: return@act
            WifiQr.show(a, n.optString("ssid"), "Scan with a phone camera to join.\nPassword: ${n.optString("key")}",
                WifiQr.text(n.optString("ssid"), n.optString("key"), n.optString("encryption"), n.optBoolean("hidden")))
        }
    }

    private fun sticker(id: String, changes: Boolean) = a.act {
        val n = a.api.get("wifi", "reveal=1").optJSONObject("guest")?.optJSONArray("networks")?.objects().orEmpty().firstOrNull { it.optString("id") == id } ?: return@act
        a.runOnUiThread { NfcTag.write(a, n.optString("ssid"), n.optString("key"), n.optString("encryption"), changes) }
    }

    private fun pickChannel(id: String, band: String) {
        val list = if (band == "5g") listOf("auto", "36", "40", "44", "48", "149", "153", "157", "161", "165")
                   else listOf("auto") + (1..13).map { "$it" }
        MaterialAlertDialogBuilder(a).setTitle("Channel")
            .setTiles(list.toTypedArray()) { _, i ->
                a.act("Channel changed") { a.api.change("radio_set", JSONObject().put("id", id).put("channel", list[i])) }
            }.show()
    }

    private fun pickWidth(id: String, htmode: String, band: String) {
        val prefix = Regex("^[A-Z]+").find(htmode)?.value ?: "HT"
        val widths = if (band == "5g") listOf("20", "40", "80", "160") else listOf("20", "40")
        MaterialAlertDialogBuilder(a).setTitle("Channel width (MHz)")
            .setTiles(widths.map { "$it MHz" }.toTypedArray()) { _, i ->
                a.act("Width changed") { a.api.change("radio_set", JSONObject().put("id", id).put("htmode", prefix + widths[i])) }
            }.show()
    }

    private fun band(b: String) = when (b) { "2g" -> "2.4 GHz"; "5g" -> "5 GHz"; "6g" -> "6 GHz"; else -> b }
    private fun width(h: String) = Regex("[0-9]+$").find(h)?.value?.let { "$it MHz" } ?: h
}
