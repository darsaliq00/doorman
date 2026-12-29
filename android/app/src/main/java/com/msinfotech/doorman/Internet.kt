package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * Router → Internet connection: one screen for how this router gets its
 * internet (#11). A cable from the modem/ISP (automatic, PPPoE or a fixed
 * address), a cable to the main router (access point mode), or another WiFi
 * network. The last two open the existing access point / WiFi uplink flows.
 */
object Internet {
    fun open(a: MainActivity, then: (() -> Unit)? = null) {
        a.act {
            val s = a.api.get("internet")
            a.runOnUiThread { show(a, s, then) }
        }
    }

    fun describe(s: JSONObject): String {
        val wan = s.optJSONObject("wan")
        val wifi = s.optJSONObject("wifi")
        return when (s.optString("how")) {
            "ap" -> "Cable to the main router (access point)"
            "switch" -> "Cable to the main router (switch)"
            "wifi" -> "WiFi from \"${wifi?.optString("ssid")}\""
            else -> "Cable from the modem / ISP: " + when (wan?.optString("proto")) {
                "pppoe" -> "PPPoE"; "static" -> "fixed address"; else -> "automatic (DHCP)"
            }
        }
    }

    private fun show(a: MainActivity, s: JSONObject, then: (() -> Unit)?) {
        val canChange = a.can("internet")
        val wan = s.optJSONObject("wan")
        val wifi = s.optJSONObject("wifi")
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        val state = when {
            s.optBoolean("online") -> "Online"
            else -> "No internet right now"
        }
        val detail = when (s.optString("how")) {
            "ap" -> "The main router gives devices their addresses and the internet."
            "wifi" -> if (wifi?.optBoolean("up") == true) "Address ${wifi.optString("address")} via ${wifi.optString("gateway")}" else "Not connected to that network"
            else -> if (wan?.optBoolean("up") == true) "Address ${wan.optString("address")}" + (if (wan.optString("via").isNotEmpty()) " via ${wan.optString("via")}" else "")
                else "The WAN port isn't connected, or the ISP didn't answer"
        }
        box.row("$state · ${describe(s)}", detail)
        if (s.optString("how") != "wifi" && wifi?.optBoolean("on") == true)
            box.note("Internet over WiFi (\"${wifi.optString("ssid")}\") is also set up and takes over when the cable has no internet.")
        if (s.optBoolean("can_reconnect") && a.can("restart", "internet"))
            box.row("Reconnect now", "Hangs up and dials again, about half a minute without internet. WiFi and the home network stay on") { dismiss?.invoke(); Reconnect.ask(a) }
        if (canChange) {
            box.note("How does this router get its internet?")
            box.row("Cable from the modem or ISP", "Fibre/cable modem or the ISP's line in the WAN port: automatic, PPPoE (user name and password) or a fixed address") {
                dismiss?.invoke(); if (s.optJSONObject("mode")?.optBoolean("by_hand") == true) AccessPoint.open(a) else if (s.optString("how") == "ap") fromAp(a) else wanForm(a, wan, then)
            }
            box.row("Cable to the main router", "This router becomes an access point of the main router (its WAN port becomes a LAN port)") {
                dismiss?.invoke(); if (s.optString("how") == "ap") AccessPoint.open(a) else AccessPoint.askAp(a)
            }
            box.row("Another WiFi network", "Join a WiFi network (another router, a hotspot) for internet") {
                dismiss?.invoke(); if (wifi?.optBoolean("on") == true) WifiUplink.open(a) else WifiUplink.scan(a)
            }
        }
        val dlg = MaterialAlertDialogBuilder(a).setTitle("Internet connection")
            .setView(ScrollView(a).apply { addView(box) })
            .setNegativeButton(if (then != null) "Next" else "Close") { _, _ -> then?.invoke() }
            .show()
        dismiss = { dlg.dismiss() }
    }

    private var dismiss: (() -> Unit)? = null

    private fun fromAp(a: MainActivity) {
        a.confirm("Back to router mode first", "This router is an access point now. Switch it back to router mode (with its own " +
            "internet connection), then pick the connection type.", "Router mode") { AccessPoint.toRouter(a) }
    }

    private fun wanForm(a: MainActivity, wan: JSONObject?, then: (() -> Unit)?) {
        val types = arrayOf("Automatic (DHCP): most fibre/cable modems", "PPPoE: user name and password from the ISP", "Fixed address from the ISP")
        val cur = when (wan?.optString("proto")) { "pppoe" -> 1; "static" -> 2; else -> 0 }
        MaterialAlertDialogBuilder(a).setTitle("Cable from the modem or ISP")
            .setSingleChoiceItems(types, cur) { d, i ->
                d.dismiss()
                when (i) {
                    0 -> a.confirm("Automatic (DHCP)?", "The router asks the modem for its internet address. " + UNDO, "Save") {
                        save(a, JSONObject().put("proto", "dhcp"), then)
                    }
                    1 -> a.formDialog("PPPoE", listOf(
                        Triple("User name", if (wan?.optString("proto") == "pppoe") wan.optString("username") else "", TEXT),
                        Triple(if (wan?.optBoolean("has_password") == true && wan.optString("proto") == "pppoe") "Password (empty = keep)" else "Password", "", PASSWORD)),
                        message = "From your ISP (on the bill, the welcome letter or the old router's settings). $UNDO") { (u, p) ->
                        save(a, JSONObject().put("proto", "pppoe").put("username", u).put("password", p), then)
                    }
                    else -> a.formDialog("Fixed address", listOf(
                        Triple("Address", wan?.optString("ipaddr").orEmpty(), IP), Triple("Netmask", wan?.optString("netmask")?.ifEmpty { null } ?: "255.255.255.0", IP),
                        Triple("Gateway", wan?.optString("gateway").orEmpty(), IP), Triple("DNS servers (optional)", wan?.optString("dns").orEmpty(), IP)),
                        message = "From your ISP. $UNDO") { (ip, mask, gw, dns) ->
                        save(a, JSONObject().put("proto", "static").put("ipaddr", ip).put("netmask", mask).put("gateway", gw).put("dns", dns), then)
                    }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private const val UNDO = "If the app loses the router after the change, the router puts the old settings back by itself within 90 seconds."

    private fun save(a: MainActivity, set: JSONObject, then: (() -> Unit)?) {
        a.act("Internet connection saved") {
            a.api.change("wan_set", JSONObject().put("set", set))
            then?.let { a.runOnUiThread(it) }
        }
    }
}
