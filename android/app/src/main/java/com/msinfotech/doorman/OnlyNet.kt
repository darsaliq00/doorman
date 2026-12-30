package com.msinfotech.doorman

import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

const val NEEDS_4110 = "This needs Doorman 4.11.0 on the router: Router → Check for updates."

/**
 * "Internet only": a new device can be tried without letting it near the others
 * (router: only.uc). It gets the internet, but neither reaches the other devices
 * at home nor the router's settings, and they don't reach it.
 */
object OnlyNet {
    const val NOTE = "It gets the internet, but can't reach your other devices or the router's settings, and they can't reach it. Good for a gadget you don't trust yet."
    private const val LIMIT = "Devices on the same switch or on another access point can still reach each other: that traffic never passes the router."

    /** A waiting device: internet only from the start. */
    fun approve(a: MainActivity, d: Device, then: () -> Unit = {}) = a.act {
        val r = a.api.post("approve", JSONObject().put("mac", d.mac).put("only", true))
        a.toast("${d.label}: internet only")
        a.runOnUiThread { if (r.optBoolean("wifi", true)) then() else wifi(a, then) }
    }

    fun ask(a: MainActivity, d: Device) = a.confirm("Internet only for ${d.label}?", "$NOTE\n\n$LIMIT", "Internet only") { set(a, d, true) }

    fun lift(a: MainActivity, d: Device) = a.confirm("Let ${d.label} reach your other devices?", "It becomes a normal device of your home network.", "Allow everything") { set(a, d, false) }

    private fun set(a: MainActivity, d: Device, on: Boolean) = a.act {
        val r = a.api.post("device_set", JSONObject().put("mac", d.mac).put("only", on))
        a.toast(if (on) "${d.label}: internet only" else "${d.label} reaches your other devices")
        if (on && !r.optBoolean("wifi", true)) a.runOnUiThread { wifi(a) }
    }

    /** The WiFi passes packets between its devices by itself: one setting changes that. */
    fun wifi(a: MainActivity, then: () -> Unit = {}) {
        if (!a.can("wifi")) {
            MaterialAlertDialogBuilder(a).setTitle("One step is missing")
                .setMessage("Devices on the same WiFi can still reach it. Someone who may change the WiFi can close that: open the device here, then Internet only.")
                .setPositiveButton("OK") { _, _ -> then() }.setOnCancelListener { then() }.show()
            return
        }
        MaterialAlertDialogBuilder(a).setTitle("Restart the WiFi once?")
            .setMessage("Devices on the same WiFi can still reach it, because the WiFi passes their packets on by itself. With one setting they all go through the router's firewall. " +
                "The WiFi is gone for about 10 seconds. This is needed only once, and the router undoes it if the app can't reach it afterwards.")
            .setPositiveButton("Restart WiFi") { _, _ -> a.act("Done: it's kept apart on the WiFi too") { a.api.change("only_wifi", JSONObject()); a.runOnUiThread { then() } } }
            .setNegativeButton("Later") { _, _ -> then() }.setOnCancelListener { then() }.show()
    }
}
