package com.msinfotech.doorman

import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * A phone that came back with another MAC address, and so as a new device.
 * The router moves everything the old entry had to the new one (devices.uc,
 * move); it only suggests which one that is, a person decides.
 */
object SameDevice {
    /** Needs Doorman 4.4.0 on the router. */
    fun ask(a: MainActivity, new: Device, old: Device) {
        val seen = if (old.lastSeen > 0) ", last seen " + ago(old.lastSeen) else ""
        val blocked = if (old.state == "blocked") "${old.label} is blocked, so this one will be blocked too.\n\n" else ""
        a.confirm("Is this ${old.label}?",
            "Old MAC: ${old.mac}$seen\nNew MAC: ${new.mac}\n\n" +
                "If it's the same device, the new MAC gets all the old one had: approval, name, limits, bedtime, family profile, " +
                "fixed address and data use. The old entry goes away. The activity log can undo it.\n\n" + blocked +
                "Any phone can use the same name, so only do this if you know it's the same one.", "Same device") { move(a, new, old) }
    }

    private fun move(a: MainActivity, new: Device, old: Device) = a.act {
        val r = a.api.post("device_move", JSONObject().put("from", old.mac).put("to", new.mac))
        val problem = r.optString("fixed_error").takeIf { !r.isNull("fixed_error") && it.isNotEmpty() }
        val address = r.optString("fixed_address").takeIf { !r.isNull("fixed_address") && it.isNotEmpty() }
        val text = listOfNotNull(
            address?.let { "It gets its fixed address $it when it joins the WiFi again." },
            problem?.let { "Its fixed address stayed with the old MAC: $it" },
            if (MacFilter.isRandom(new.mac)) KEEP else null,
        ).joinToString("\n\n")
        if (text.isEmpty()) a.toast("Moved to the new MAC")
        else MaterialAlertDialogBuilder(a).setTitle("Moved to the new MAC").setMessage(text).setPositiveButton("OK", null).show()
    }

    /** Which old entry it was, when the router doesn't know. */
    fun pick(a: MainActivity, new: Device, all: List<Device>) {
        val old = choices(new, all)
        MaterialAlertDialogBuilder(a).setTitle("Which device was it before?")
            .setItems(old.map { it.label + "\n" + it.mac + (if (it.lastSeen > 0) " · " + ago(it.lastSeen) else "") }.toTypedArray()) { _, i -> ask(a, new, old[i]) }
            .setNegativeButton("Cancel", null).show()
    }

    /** Entries it could have been: known and not here now, the last seen first. */
    fun choices(new: Device, all: List<Device>) =
        all.filter { it.mac != new.mac && !it.online && it.state != "pending" }.sortedByDescending { it.lastSeen }

    fun tip(a: MainActivity) {
        MaterialAlertDialogBuilder(a).setTitle("Private MAC address").setMessage("This device made up its MAC address. If it changes it, Doorman sees a new device.\n\n$KEEP")
            .setPositiveButton("OK", null).show()
    }

    private const val KEEP = "To keep its MAC the same on your WiFi:\n\n" +
        "iPhone and iPad: Settings, Wi-Fi, the (i) next to your network, Private Wi-Fi Address, then Fixed (iOS 18 and newer).\n\n" +
        "Android: Settings, Wi-Fi, your network, Privacy. A random MAC normally stays the same for your network until you forget it there; the phone's own MAC never changes."
}
