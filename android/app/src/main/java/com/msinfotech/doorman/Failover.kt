package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * Router → Backup internet: a second connection (cable, USB modem or phone,
 * or the WiFi uplink) that takes over when the main one has no internet.
 */
object Failover {
    private var dismiss: (() -> Unit)? = null

    fun open(a: MainActivity) = a.act {
        val s = a.api.get("failover")
        a.runOnUiThread {
            when {
                s.has("error") -> a.info("Backup internet", "This needs Doorman 3.7.0 on the router: Router → Check for updates.")
                !s.optBoolean("supported") -> a.info("Backup internet", "This router has no internet (WAN) connection of its own, so there is nothing to back up.")
                else -> show(a, s)
            }
        }
    }

    private fun state(o: JSONObject?) = when {
        o == null -> "Not set up"
        o.optString("parked") == "same" -> "Not used: same addresses as your home network"
        o.optString("parked") == "channel" -> "Not used: your own WiFi can't run on its channel"
        o.optString("parked") == "range" -> "Out of reach. The router looks for it when the main connection fails"
        !o.optBoolean("up") -> "Not connected"
        !o.optBoolean("ok") -> "Connected, but no internet"
        else -> "Working · ${o.optString("address")}"
    }

    private fun name(b: JSONObject?) = when {
        b == null -> "none"
        b.optString("kind") == "wifi" -> "WiFi \"${b.optString("device")}\""
        else -> "port ${b.optString("device")}"
    }

    private fun show(a: MainActivity, s: JSONObject) {
        val on = s.optBoolean("on")
        val backup = s.optJSONObject("backup")
        val wifi = backup?.optString("kind") == "wifi"
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        fun go(run: () -> Unit): () -> Unit = { dismiss?.invoke(); run() }
        if (on) {
            val active = s.optString("active")
            box.row("Main connection", state(s.optJSONObject("main")) + if (active == "main") " · in use" else "", icon = R.drawable.ic_m_public)
            box.row("Backup: " + name(backup), state(backup) + if (active == "backup") " · in use" else "", icon = R.drawable.ic_m_swap_horiz)
            box.note("If the main connection stops answering, the router switches to the backup within a minute, " +
                "and back once the main one works again. Calls and games drop for a moment at each switch.")
        } else box.note("Add a second way online: another cable, a USB modem, a phone with USB tethering, or a WiFi network. " +
            "The router switches to it by itself when the main connection has no internet.")
        if (a.can("internet")) {
            if (wifi && !on) box.row("Use the WiFi uplink", "\"${backup?.optString("device")}\" becomes the backup", onClick = go {
                a.confirm("Use \"${backup?.optString("device")}\" as backup?", UNDO, "Turn on") { save(a, JSONObject().put("on", true)) }
            })
            box.row(if (on) "Change the backup" else "Cable or USB", "A second cable, USB modem or phone",
                icon = R.drawable.ic_m_settings_ethernet, onClick = go { pick(a, s) })
            box.row("Search WiFi networks", if (wifi) "Use another WiFi network instead of \"${backup?.optString("device")}\""
                else "2.4 and 5 GHz. Join another router's WiFi or a phone's hotspot as the backup",
                icon = R.drawable.ic_wifi, onClick = go {
                    WifiUplink.scan(a, "It becomes the backup" + (if (on && !wifi) " instead of ${name(backup)}" else "") + ".", backup = true) { useWifi(a, it) }
                })
            val ssid = backup?.optString("device").orEmpty()
            if (on) box.row("Turn off backup internet", if (wifi) "The router leaves \"$ssid\"" else "Only the main connection is used", onClick = go {
                a.confirm("Turn off backup internet?", if (wifi) leaving(s, ssid) else "A port used for it goes back to your home network. The internet drops for a few seconds.", "Turn off") {
                    if (wifi) leave(a, "Backup internet is off", true) else save(a, JSONObject().put("on", false))
                }
            })
            // Before 4.8.3 the router stayed on it.
            else if (wifi && ssid.isNotEmpty()) box.row("Leave \"$ssid\"", "The router is still set up for this WiFi network", onClick = go {
                a.confirm("Leave \"$ssid\"?", leaving(s, ssid), "Leave") { leave(a, "The router left \"$ssid\"", false) }
            })
        }
        val dlg = MaterialAlertDialogBuilder(a).setTitle("Backup internet")
            .setView(ScrollView(a).apply { addView(box) }).setNegativeButton("Close", null).show()
        dismiss = { dlg.dismiss() }
    }

    private fun leaving(s: JSONObject, ssid: String) =
        (if (s.optJSONObject("main")?.optBoolean("up") == true) "" else "The main connection is down, so there will be no internet.\n\n") +
            "The router leaves \"$ssid\" and forgets its password. Your WiFi goes back to its own channel and can drop for up to a minute, also on this phone."

    private fun leave(a: MainActivity, done: String, off: Boolean) = a.act(done) {
        if (off) a.api.change("failover_set", JSONObject().put("set", JSONObject().put("on", false)))
        // From 4.8.3 the router did both in one step.
        if (!off || a.api.get("uplink").optBoolean("on")) a.api.change("uplink_set", JSONObject().put("on", false))
    }

    /** The router just joined a WiFi network: make that the backup, also when a cable was it before. */
    private suspend fun useWifi(a: MainActivity, answer: JSONObject) {
        // From 4.7.0 the router did it in the same step.
        if (!answer.optBoolean("backup")) a.api.change("failover_set", JSONObject().put("set", JSONObject().put("on", true).put("wifi", true)))
        // Before 4.4.1 the router kept the cable.
        if (a.api.get("failover").optJSONObject("backup")?.optString("kind") != "wifi")
            throw IllegalStateException("the router kept the cable. Update Doorman on the router first")
    }

    private fun pick(a: MainActivity, s: JSONObject) {
        val list = s.optJSONArray("candidates")?.objects().orEmpty().sortedByDescending { it.optString("kind") == "usb" }
        if (list.isEmpty()) {
            a.info("No free port", (if (s.optBoolean("vlan")) "Your LAN ports are set up with VLANs, so Doorman doesn't take one. "
                else "This router has no spare port. ") +
                "A USB modem or phone shows up here once the router supports it. For a phone, install kmod-usb-net-rndis from the Store and turn on USB tethering.")
            return
        }
        val labels = list.map {
            val usb = it.optString("kind") == "usb"
            (if (usb) "USB: " else "Port ") + it.optString("device") + "\n" +
                (if (it.optBoolean("link")) "Something is plugged in" else "Nothing plugged in") +
                if (usb) "" else ". It stops being a home network port"
        }.toTypedArray()
        MaterialAlertDialogBuilder(a).setTitle("Where is the second connection?")
            .setTiles(labels) { d, i ->
                d.dismiss()
                val dev = list[i].optString("device")
                if (list[i].optString("kind") != "usb" && list[i].optBoolean("link"))
                    a.confirm("Is this the second internet cable?", "Something is plugged into $dev. If it's a computer, a TV or an access point, it loses its connection.",
                        "Yes, internet cable") { type(a, dev) }
                else type(a, dev)
            }.setNegativeButton("Cancel", null).show()
    }

    private fun type(a: MainActivity, dev: String) {
        val set = JSONObject().put("on", true).put("device", dev)
        MaterialAlertDialogBuilder(a).setTitle("How does it connect?")
            .setTiles(arrayOf("Automatic (DHCP)\nMost modems, USB sticks and phones", "PPPoE\nUser name and password from the ISP",
                "Fixed address\nFrom the ISP")) { d, i ->
                d.dismiss()
                when (i) {
                    0 -> a.confirm("Use $dev as backup?", UNDO, "Turn on") { save(a, set.put("proto", "dhcp")) }
                    1 -> a.formDialog("PPPoE", listOf(Triple("User name", "", TEXT), Triple("Password", "", PASSWORD)), ok = "Turn on", message = UNDO) { (u, p) ->
                        save(a, set.put("proto", "pppoe").put("username", u).put("password", p))
                    }
                    else -> a.formDialog("Fixed address", listOf(Triple("Address", "", IP), Triple("Netmask", "255.255.255.0", IP), Triple("Gateway", "", IP)),
                        ok = "Turn on", message = UNDO) { (ip, mask, gw) ->
                        save(a, set.put("proto", "static").put("ipaddr", ip).put("netmask", mask).put("gateway", gw))
                    }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private const val UNDO = "The internet drops for a few seconds while this is set up. If the app loses the router, the router puts the old settings back within 90 seconds."

    private fun save(a: MainActivity, set: JSONObject) =
        a.act(if (set.optBoolean("on")) "Backup internet is on" else "Backup internet is off") {
            a.api.change("failover_set", JSONObject().put("set", set))
        }
}
