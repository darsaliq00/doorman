package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.delay
import org.json.JSONObject

/**
 * Router → Router or access point. Access point mode puts the router behind
 * another one: the WAN port becomes a LAN port, the router takes an address in
 * the main router's network and stops handing out addresses. The router undoes
 * the switch by itself after 90 seconds unless the app can confirm it, and the
 * app follows the router's new address when it talks to it directly.
 */
object AccessPoint {
    fun open(a: MainActivity) {
        a.act {
            val s = a.api.get("mode")
            a.runOnUiThread { show(a, s) }
        }
    }

    private fun show(a: MainActivity, s: JSONObject) {
        val ap = s.optString("mode") == "ap"
        val byHand = s.optBoolean("by_hand")
        val lan = s.optJSONObject("lan") ?: JSONObject()
        val canChange = a.can("internet")
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.row(if (ap) "Access point mode" else "Router mode",
            if (ap) "Address ${lan.optString("ipaddr").ifEmpty { "from the main router" }}" +
                (if (lan.optString("gateway").isNotEmpty()) " · main router ${lan.optString("gateway")}" else "") +
                "\nThe main router gives devices their addresses and the internet."
            else "This router has its own internet connection and gives devices their addresses.")
        box.note(if (byHand) "Set up without Doorman, for example in LuCI. To make it a router again, change it there too."
            else if (ap) "Switching back restores the network, DHCP and firewall settings this router had before."
            else "Access point mode: plug the main router into this router's WAN port (it becomes one more LAN port). " +
                "Your WiFi stays the same; devices get their addresses from the main router. " +
                "Doorman keeps working (device approval included) as long as the app can reach the router.")
        val dlg = MaterialAlertDialogBuilder(a).setTitle("Router or access point")
            .setView(ScrollView(a).apply { addView(box) })
            .setNegativeButton("Close", null)
        if (canChange) {
            if (byHand) Unit
            else if (ap) dlg.setPositiveButton("Back to router mode") { _, _ -> toRouter(a) }
            else dlg.setPositiveButton("Switch to access point") { _, _ -> askAp(a) }
        }
        dlg.show()
    }

    fun askAp(a: MainActivity) {
        val direct = a.api.direct
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(a.dp(20), a.dp(8), a.dp(20), 0) }
        val group = RadioGroup(a)
        val auto = RadioButton(a).apply { id = 1; text = "Automatic address from the main router" }
        val fixed = RadioButton(a).apply { id = 2; text = "Fixed address (recommended)" }
        group.addView(fixed); group.addView(auto); group.check(2)
        box.addView(group)
        if (direct) box.note("This app talks to the router directly on your home network, so it needs a fixed address " +
            "to find the router again. (With the app's built-in Tailscale, either works.)")
        MaterialAlertDialogBuilder(a).setTitle("Access point mode").setView(box)
            .setPositiveButton("Next") { _, _ ->
                if (group.checkedRadioButtonId == 1) {
                    if (direct) { a.toast("Choose a fixed address: the app couldn't find the router otherwise"); return@setPositiveButton }
                    confirmAp(a, JSONObject().put("addr", "dhcp"), null)
                } else a.formDialog("Fixed address", listOf(
                    Triple("This router's new address (in the main router's network)", "192.168.0.2", IP),
                    Triple("Main router's address", "192.168.0.1", IP),
                    Triple("Netmask", "255.255.255.0", IP)),
                    message = "Pick an address the main router doesn't hand out to other devices (outside its DHCP range).",
                    ok = "Next") { (ip, gw, mask) ->
                    confirmAp(a, JSONObject().put("addr", "static").put("ipaddr", ip).put("gateway", gw).put("netmask", mask), ip)
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun confirmAp(a: MainActivity, set: JSONObject, newIp: String?) {
        a.confirm("Switch to access point mode?",
            "1. Plug a cable from the main router into this router's WAN port first.\n" +
                "2. This router stops handing out addresses; devices reconnect and get them from the main router.\n\n" +
                "If the app can't reach the router within 90 seconds, it switches back to router mode by itself.",
            "Switch") { switchTo(a, JSONObject().put("mode", "ap").put("set", set), newIp, "Access point mode is on") }
    }

    fun toRouter(a: MainActivity) {
        a.confirm("Back to router mode?",
            "The router gets back its own internet connection, address and DHCP settings from before. " +
                "Move the main router's cable back if you need to. If the app can't reach the router within 90 seconds, nothing changes.",
            "Switch back") { switchTo(a, JSONObject().put("mode", "router"), null, "Router mode is back") }
    }

    /**
     * Post the switch, follow the router's new LAN address when talking to it
     * directly, then confirm. If confirming fails the router undoes the
     * switch, so the saved address goes back too.
     */
    private fun switchTo(a: MainActivity, body: JSONObject, newIp: String?, done: String) {
        val prefs = Prefs(a)
        val before = prefs.current ?: return
        a.act {
            val r = a.api.post("mode_set", body)
            val ip = newIp ?: r.optString("ipaddr").ifEmpty { null }
            if (before.direct && ip != null) {
                val url = Regex("^(https?://)[^:/]+").replace(before.url) { it.groupValues[1] + ip }
                prefs.saveRouter(before.copy(url = url))
            }
            if (r.has("confirm_within")) {
                a.toast("Switching… the router may be away for up to a minute")
                delay(8000)
                var ok = false
                for (i in 0 until 14) {
                    try { a.api.get("info"); a.api.post("confirm"); ok = true; break } catch (e: Exception) { delay(5000) }
                }
                if (!ok) {
                    prefs.saveRouter(before)
                    throw IllegalStateException("The app couldn't reach the router, so it will undo the switch by itself within 90 seconds")
                }
            }
            a.toast(done)
        }
    }
}
