package com.msinfotech.doorman

import android.graphics.Bitmap
import android.widget.ImageView
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import org.json.JSONObject

/** WiFi networks, radios and guest WiFi, managed in the app instead of LuCI. */
class WifiPage(a: MainActivity) : Page(a) {
    private var data: JSONObject? = null

    private var steer: JSONObject? = null

    override suspend fun load() {
        data = a.api.get("wifi")
        steer = try { a.api.get("wifi_steer") } catch (e: Exception) { null }   // routers before 2.9.8
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { root.card { row("Loading WiFi…") }; return }
        val radios = d.optJSONArray("radios")?.objects().orEmpty()
        val bandOf = radios.associate { it.optString("id") to band(it.optString("band")) }

        root.card {
            row("WiFi doctor", "Signal of every device, and the quietest channel", icon = R.drawable.ic_wifi) { WifiDoctor.open(a) }
            if (a.role != "viewer") row("Best channel", "Listens to the WiFi around you and offers a quieter channel") { WifiDoctor.scan(a) }
            row("Mesh WiFi", "More WiFi range with a second router, no cable needed") {
                a.startActivity(android.content.Intent(a, MeshActivity::class.java))
            }
        }
        root.sectionTitle("Your WiFi")
        steer?.let { s -> oneName(root, s) }
        d.optJSONArray("networks")?.objects().orEmpty().filter { !it.optBoolean("guest") }.forEach { n ->
            val id = n.optString("id")
            val clients = n.optJSONArray("clients")?.length() ?: 0
            root.card {
                row(n.optString("ssid"), "${bandOf[n.optString("radio")] ?: ""} · $clients connected", icon = R.drawable.ic_wifi)
                switchRow("On", null, n.optBoolean("enabled")) { on ->
                    a.act(if (on) "WiFi on" else "WiFi off") { a.api.change("wifi_set", JSONObject().put("id", id).put("enabled", on)) }
                }
                row("Change name", n.optString("ssid")) {
                    a.formDialog("WiFi name", listOf(Triple("Name", n.optString("ssid"), TEXT))) { (s) ->
                        a.act("Name changed") { a.api.change("wifi_set", JSONObject().put("id", id).put("ssid", s)) }
                    }
                }
                row("Change password", "Devices must reconnect with the new password") {
                    a.formDialog("New WiFi password", listOf(Triple("Password (8–63 characters)", "", PASSWORD))) { (k) ->
                        a.act("Password changed") { a.api.change("wifi_set", JSONObject().put("id", id).put("key", k)) }
                    }
                }
                switchRow("Hidden", "Doesn't show up in WiFi lists", n.optBoolean("hidden")) { on ->
                    a.act("Saved") { a.api.change("wifi_set", JSONObject().put("id", id).put("hidden", on)) }
                }
                buttons("Share with QR" to { shareQr(id) })
            }
        }

        // Guest WiFi
        val g = d.optJSONObject("guest") ?: JSONObject()
        root.sectionTitle("Guest WiFi")
        root.card {
            if (!g.optBoolean("exists")) {
                row("Guest WiFi", "A separate network for visitors: internet only, no access to your devices.")
                buttons("Set up guest WiFi" to { setupGuest(null) })
            } else {
                val gn = g.optJSONArray("networks")?.objects().orEmpty()
                val ssid = gn.firstOrNull()?.optString("ssid").orEmpty()
                val count = gn.sumOf { it.optJSONArray("clients")?.length() ?: 0 }
                switchRow(ssid.ifEmpty { "Guest WiFi" }, if (g.optBoolean("enabled")) "On · $count connected" else "Off", g.optBoolean("enabled")) { on ->
                    a.act(if (on) "Guest WiFi on" else "Guest WiFi off") { a.api.change("guest_enable", JSONObject().put("on", on)) }
                }
                if (g.optLong("off_at") > 0) note("Turns off by itself at " +
                    java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date(g.optLong("off_at") * 1000)))
                row("Name, password and timer") { setupGuest(ssid) }
                if (g.has("rotate") && a.role != "viewer") row("New guest password", GuestPassword.text(g)) {
                    GuestPassword.open(a) { gn.firstOrNull()?.optString("id")?.let { shareQr(it) } }
                }
                row("Login page for guests", "Guests see your page and tap Connect, with a code if you like") { Portal.open(a) }
                gn.firstOrNull()?.optString("id")?.let { gid -> buttons("Share with QR" to { shareQr(gid) }) }
            }
        }

        // Radios
        root.sectionTitle("Radios")
        radios.forEach { r ->
            val id = r.optString("id")
            root.card {
                row(band(r.optString("band")), "Channel ${r.optString("live_channel", r.optString("channel"))} · width ${width(r.optString("htmode"))}")
                row("Channel", r.optString("channel")) { pickChannel(id, r.optString("band")) }
                row("Channel width", width(r.optString("htmode"))) { pickWidth(id, r.optString("htmode"), r.optString("band")) }
                switchRow("Radio on", null, r.optBoolean("enabled")) { on ->
                    a.act("Saved") { a.api.change("radio_set", JSONObject().put("id", id).put("enabled", on)) }
                }
            }
        }
        root.card {
            row("Restart WiFi", "Fixes most WiFi hiccups; devices reconnect in seconds", icon = R.drawable.ic_refresh) {
                a.act("WiFi restarting") { a.api.post("wifi_restart") }
            }
        }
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
                    a.act("Separate names again") { a.api.change("wifi_steer_set", JSONObject().put("on", false)) }
                }
                // The switch follows the router after it answers.
                a.redraw()
            }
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
            }
        }
    }

    private fun setupGuest(current: String?) {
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
            fun esc(s: String) = s.replace(Regex("([\\\\;,:\"])"), "\\\\$1")
            val enc = n.optString("encryption")
            val t = if (enc == "none") "nopass" else if (enc.startsWith("sae") && !enc.contains("mixed")) "SAE" else "WPA"
            val payload = "WIFI:T:$t;S:${esc(n.optString("ssid"))};P:${esc(n.optString("key"))};H:${n.optBoolean("hidden")};;"
            val bmp: Bitmap = BarcodeEncoder().encodeBitmap(payload, BarcodeFormat.QR_CODE, 720, 720)
            MaterialAlertDialogBuilder(a)
                .setTitle(n.optString("ssid"))
                .setMessage("Scan with a phone camera to join.\nPassword: ${n.optString("key")}")
                .setView(ImageView(a).apply { setImageBitmap(bmp); setPadding(a.dp(24), a.dp(8), a.dp(24), 0) })
                .setPositiveButton("Done", null)
                .show()
        }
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
