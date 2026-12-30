package com.msinfotech.doorman

import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject

/** Router → Casting: Chromecasts, speakers and printers of a separate network, found from the main one (router: cast.uc). */
class CastPage(a: MainActivity) : SubPage(a) {
    override val title = "Cast between networks"
    private var data: JSONObject? = null

    override suspend fun load() { data = a.api.get("cast") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("networks")) { root.card { row("Update the router for this", NEEDS_4110) }; return }
        if (!d.optBoolean("can")) {
            root.card { row("Not possible here", if (d.optString("why") == "behind") "This router is an access point. Set it on your main router." else "This needs OpenWrt 22.03 or newer.") }
            return
        }
        val nets = d.optJSONArray("networks")?.objects().orEmpty()
        if (nets.isEmpty()) {
            root.card {
                note("Everything is in one network here, so casting works already. This page is for homes that keep TVs, speakers or printers in a network of their own.")
                buttons("Networks" to { Networks.open(a) })
            }
            return
        }
        val may = a.can("internet"); val on = nets.filter { it.optBoolean("on") }.map { it.optString("name") }
        root.sectionTitle("Find devices in")
        root.card {
            nets.forEach { n ->
                val name = n.optString("name")
                switchRow(if (n.optBoolean("guest")) "Guest WiFi" else name, if (n.isNull("ssid")) "No WiFi of its own" else "WiFi \"${n.optString("ssid")}\"", n.optBoolean("on")) { v ->
                    ask(name, if (v) on + name else on - name, v, d); a.redraw()
                }.isEnabled = may
            }
        }
        if (on.isNotEmpty() && !d.optBoolean("running")) root.card(a.color(R.color.waiting_bg)) {
            row("The helper program doesn't run", "Turn a network off and on again. If that doesn't help, look at Router → Programs for ${d.optString("package")}.")
        }
        root.note("Phones and computers in your main network then find and use what is there: Chromecast, AirPlay speakers, printers, TVs. " +
            "The devices there still can't open anything in your main network. Their names are visible in both networks.\n\n" +
            "A video that lies on the phone itself may not play on a TV in another network, because the TV would have to fetch it from the phone.")
    }

    companion object {
        /** [on]: the networks that are on, from the router's status; null from an older router. */
        fun summary(on: JSONArray?) = if (on == null || on.length() == 0) "Chromecast, speakers, printers in another network" else "On for ${on.strings().joinToString(", ")}"
    }

    private fun ask(name: String, nets: List<String>, on: Boolean, d: JSONObject) {
        fun save() = a.act(if (on) "Casting is on. Give it a minute, then look in the app you cast from" else "Off") {
            a.api.change("cast_set", JSONObject().put("networks", JSONArray(nets)))
        }
        if (!on) { save(); return }
        val pkg = d.optString("package")
        MaterialAlertDialogBuilder(a).setTitle("Cast to $name?")
            .setMessage("Your main network may then reach the devices in $name." +
                if (d.optBoolean("installed")) "" else "\n\nThe router first installs a small program from OpenWrt, $pkg (about 15 KB).")
            .setPositiveButton("Turn on") { _, _ ->
                if (d.optBoolean("installed")) save()
                else if (!a.can("software")) a.info("The program is missing", "Someone who may install software has to add $pkg in the Store first.")
                else PkgJob.run(a, "pkg_install", listOf(pkg), "Installing the helper program", "Installed") { save() }
            }.setNegativeButton("Cancel", null).show()
    }
}
