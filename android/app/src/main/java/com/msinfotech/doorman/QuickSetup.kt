package com.msinfotech.doorman

import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * Quick setup (#12): for a new router or a new user. Explains what the app
 * does, then sets up the internet connection and the WiFi name and password,
 * one step at a time. Offered once after the app sets up a router, and
 * always on Router → Quick setup.
 */
object QuickSetup {
    fun start(a: MainActivity) {
        if (!a.can("internet") || !a.can("wifi")) { a.toast("Not allowed: it changes the internet and WiFi settings. Ask the owner"); return }
        MaterialAlertDialogBuilder(a).setTitle("Quick setup")
            .setMessage("Doorman runs on your router and this app talks to it.\n\n" +
                "• New devices wait for your OK before they get internet (Devices tab).\n" +
                "• Pause devices, set bedtimes and data limits, see who is online.\n" +
                "• WiFi, guest WiFi, ports, updates and router health in one place.\n" +
                "• Reach the router from anywhere through Tailscale.\n\n" +
                "Three steps now: 1. internet connection, 2. WiFi name and password, 3. approve your devices.")
            .setPositiveButton("Start") { _, _ -> Internet.open(a) { wifi(a) } }
            .setNegativeButton("Later", null).show()
    }

    private fun wifi(a: MainActivity) {
        a.act {
            val nets = a.api.get("wifi").optJSONArray("networks")?.objects().orEmpty()
                .filter { !it.optBoolean("guest") && it.optString("network") == "lan" && it.optBoolean("enabled", true) }
            a.runOnUiThread {
                if (nets.isEmpty()) { done(a); return@runOnUiThread }
                val names = nets.map { it.optString("ssid") }.distinct()
                a.formDialog("2. WiFi name and password", listOf(
                    Triple("WiFi name", names.first(), TEXT), Triple("New password (empty = keep)", "", PASSWORD)),
                    ok = "Save", message = if (names.size > 1) "Used for all ${nets.size} main WiFi networks (${names.joinToString(", ")}). " +
                        "Devices that know the old name or password will need the new one." else
                        "Devices that know the old name or password will need the new one.") { (ssid, key) ->
                    if (ssid.isEmpty() || (key.isNotEmpty() && key.length !in 8..63)) {
                        a.toast("Name 1-32 characters, password 8-63 characters"); wifi(a); return@formDialog
                    }
                    val same = names.size == 1 && ssid == names.first() && key.isEmpty()
                    if (same) { done(a); return@formDialog }
                    a.act("WiFi saved") {
                        for (n in nets) {
                            val b = JSONObject().put("id", n.optString("id")).put("ssid", ssid)
                            if (key.isNotEmpty()) b.put("key", key)
                            a.api.change("wifi_set", b)
                        }
                        WifiCopy.after(a)
                        a.runOnUiThread { done(a) }
                    }
                }
            }
        }
    }

    private fun done(a: MainActivity) {
        MaterialAlertDialogBuilder(a).setTitle("3. Approve your devices")
            .setMessage("Last step: open Devices → Waiting and approve the phones, computers and TVs that belong in your home. " +
                "Until protection is on, every device still gets internet; turn it on in Devices when the list looks right.\n\n" +
                "You can run Quick setup again from the Router tab.")
            .setPositiveButton("Open devices") { _, _ -> a.openTab(R.id.tab_devices, R.id.chipWaiting) }
            .setNegativeButton("Done", null).show()
    }
}
