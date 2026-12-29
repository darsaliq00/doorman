package com.msinfotech.doorman

import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * Router → Internet over WiFi: the router joins another WiFi network for its
 * internet (a travel-router / WISP setup). Your own WiFi, LAN and DHCP stay.
 * Undone by the router after 90 s unless the app confirms.
 */
object WifiUplink {
    fun open(a: MainActivity) {
        a.act {
            val s = a.api.get("uplink")
            a.runOnUiThread { show(a, s) }
        }
    }

    private fun show(a: MainActivity, s: JSONObject) {
        val canChange = a.can("internet")
        val on = s.optBoolean("on")
        val msg = if (on) "The router gets its internet from the WiFi network \"${s.optString("ssid")}\".\n\n" +
                (if (s.optBoolean("up")) "Connected: address ${s.optString("address")}, via ${s.optString("gateway")}."
                 else notConnected(s)) +
                "\n\nA wired internet connection, when plugged in, is preferred."
            else "Use another WiFi network for this router's internet, for example where there's no cable to the main router, " +
                "or a phone's hotspot. Your own WiFi, devices and settings stay as they are.\n\n" +
                "Note: one radio joins that network, and your WiFi on the same radio moves to its channel."
        MaterialAlertDialogBuilder(a).setTitle("Internet over WiFi").setMessage(msg)
            .apply {
                if (canChange) {
                    if (on) setPositiveButton("Turn off") { _, _ ->
                        a.confirm("Turn off internet over WiFi?", "The router stops using \"${s.optString("ssid")}\" for internet; " +
                            "your WiFi goes back to its own channel.", "Turn off") {
                            a.act("Internet over WiFi is off") { a.api.change("uplink_set", JSONObject().put("on", false)) }
                        }
                    }
                    setNeutralButton(if (on) "Choose another" else "Find networks") { _, _ -> scan(a) }
                }
            }
            .setNegativeButton("Close", null).show()
    }

    /** Why the router isn't on the network, and what happens next. */
    fun notConnected(s: JSONObject) = when (s.optString("parked")) {
        "same" -> "Not used: that network has the same addresses as your home network, so the router can't tell them apart. " +
            "Change the home network's address under Router → Home network, then join again."
        "channel" -> "Not used: your own WiFi can't run on the channel of that network. Set the other network to another channel or to 2.4 GHz, then join again."
        "range" -> "Not connected: the network is out of reach, or the password is wrong. The router tries again when it needs it; your own WiFi stays on meanwhile."
        else -> "Not connected right now (wrong password, or the network is out of reach)."
    }

    /** Wait until the router is on the network; says why when it isn't, in a window: a short message cuts it off. */
    private suspend fun waitJoined(a: MainActivity, ssid: String) {
        var s = JSONObject()
        for (i in 0 until 12) {
            // WiFi may still be coming back on this phone.
            s = try { a.api.get("uplink") } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { s }
            if (s.optBoolean("up") || !s.isNull("parked")) break
            kotlinx.coroutines.delay(4000)
        }
        a.runOnUiThread {
            if (s.optBoolean("up")) a.toast("Joined \"$ssid\"") else a.info("\"$ssid\" is saved", notConnected(s))
        }
    }

    /** Find networks and join one; [joined] runs once the router is on it, with its answer. [use]: what the router does with it. */
    fun scan(a: MainActivity, use: String = "The router uses it for internet.", backup: Boolean = false, joined: suspend (JSONObject) -> Unit = {}) {
        a.toast("Looking for WiFi networks…")
        a.act {
            val r = a.api.post("uplink_scan")
            val nets = r.optJSONArray("networks")?.objects().orEmpty()
            a.runOnUiThread {
                if (nets.isEmpty()) {
                    a.confirm("No WiFi networks found", "Move the router closer to the other network, or turn the hotspot on, and search again.", "Search again") { scan(a, use, backup, joined) }
                    return@runOnUiThread
                }
                val labels = nets.map { n ->
                    val band = when (n.optString("band")) { "2g" -> "2.4 GHz"; "5g" -> "5 GHz"; "6g" -> "6 GHz"; else -> "" }
                    val lock = when (n.optString("encryption")) { "none" -> "open"; "" , "null" -> "not supported"; else -> "🔒" }
                    "${n.optString("ssid")}\n$band · ${n.optInt("signal")} dBm · $lock"
                }
                MaterialAlertDialogBuilder(a).setTitle("Join which network?")
                    .setTiles(labels.toTypedArray()) { _, i -> pick(a, nets[i], use, backup, joined) }
                    .setNeutralButton("Search again") { _, _ -> scan(a, use, backup, joined) }
                    .setNegativeButton("Cancel", null).show()
            }
        }
    }

    private fun pick(a: MainActivity, n: JSONObject, use: String, backup: Boolean, joined: suspend (JSONObject) -> Unit) {
        val enc = if (n.isNull("encryption")) "" else n.optString("encryption")
        if (enc.isEmpty()) { a.toast("That network uses a kind of security Doorman can't join (enterprise or WEP)"); return }
        val set = JSONObject().put("radio", n.optString("radio")).put("ssid", n.optString("ssid"))
            .put("bssid", n.optString("bssid")).put("channel", n.optInt("channel")).put("encryption", enc).put("backup", backup)
        fun go() = a.confirm("Join \"${n.optString("ssid")}\"?",
            "$use Your WiFi on the same radio moves to channel ${n.optInt("channel")}. " +
                "WiFi can drop for up to a minute, also on this phone: keep the app open. If it can't reach the router again, the router undoes this after 90 seconds.", "Join") {
            a.act {
                val r = a.api.change("uplink_set", JSONObject().put("on", true).put("set", set))
                joined(r)
                waitJoined(a, n.optString("ssid"))
            }
        }
        if (enc == "none") go()
        else a.formDialog("Password for ${n.optString("ssid")}", listOf(Triple("WiFi password", "", PASSWORD)), ok = "Next") { (k) ->
            set.put("key", k); go()
        }
    }
}
