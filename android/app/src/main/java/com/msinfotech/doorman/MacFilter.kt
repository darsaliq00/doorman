package com.msinfotech.doorman

import android.text.InputType
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * Devices → MAC filter: the allowed and blocked lists, by MAC address. Add a
 * device before it ever connects (one, or a pasted list), move it between the
 * lists, remove it, and optionally keep blocked devices off the WiFi itself.
 */
object MacFilter {
    private var dialog: AlertDialog? = null

    fun open(a: MainActivity) {
        a.act {
            val r = a.api.get("list")
            a.runOnUiThread { show(a, r) }
        }
    }

    private fun reopen(a: MainActivity, done: String?, block: suspend () -> Unit) {
        a.act(done) { block(); val r = a.api.get("list"); a.runOnUiThread { show(a, r) } }
    }

    /** Phones and laptops pick a random ("private") MAC per WiFi network; it can change. */
    fun isRandom(mac: String) = mac.getOrNull(1)?.lowercaseChar() in setOf('2', '6', 'a', 'e')

    private fun show(a: MainActivity, r: JSONObject) {
        dialog?.dismiss()
        val canChange = a.role != "viewer"
        val devs = r.optJSONArray("devices")?.objects().orEmpty()
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.note("Allowed devices get internet. Blocked ones get none, and no access to your other devices. " +
            if (r.optBoolean("enforce")) "New devices wait for your approval." else
                "Protection is off, so devices not on either list get internet too.")
        if (canChange) box.switchRow("Keep blocked devices off the WiFi",
            "They can't even join the WiFi (unblocking takes up to 2 minutes)", r.optBoolean("wifi_block")) { on ->
            reopen(a, if (on) "Blocked devices can't join the WiFi" else "Off") { a.api.post("wifi_block", JSONObject().put("on", on)) }
        }
        fun section(title: String, state: String) {
            val list = devs.filter { it.optString("state") == state }
                .sortedBy { it.optString("name").ifEmpty { it.optString("hostname") }.lowercase() }
            box.sectionTitle("$title · ${list.size}")
            if (list.isEmpty()) box.note("None.")
            list.forEach { d ->
                val mac = d.optString("mac")
                val name = d.optString("name").ifEmpty { d.optString("hostname") }.ifEmpty { Vendors.of(a, mac) ?: "Unnamed device" }
                val sub = listOfNotNull(mac,
                    if (isRandom(mac)) "private MAC" else Vendors.of(a, mac),
                    if (d.optBoolean("online")) "online" else if (d.optBoolean("added") && d.optLong("last_seen") == 0L) "not seen yet" else null,
                ).joinToString(" · ")
                box.row(name, sub) { if (canChange) menu(a, d, name) }
            }
        }
        section("Allowed", "approved")
        section("Blocked", "blocked")
        if (devs.any { it.optString("state") == "pending" }) section(if (r.optBoolean("enforce")) "Waiting for approval" else "New, not approved yet", "pending")
        dialog = MaterialAlertDialogBuilder(a).setTitle("MAC filter")
            .setView(ScrollView(a).apply { addView(box) })
            .apply {
                if (canChange) {
                    setPositiveButton("Add MAC") { _, _ -> add(a) }
                    setNeutralButton("Add a list") { _, _ -> bulk(a) }
                }
            }
            .setNegativeButton("Close", null).show()
    }

    private fun menu(a: MainActivity, d: JSONObject, name: String) {
        val mac = d.optString("mac")
        val state = d.optString("state")
        val items = buildList<Pair<String, () -> Unit>> {
            if (state != "approved") add("Allow" to { reopen(a, "$name allowed") { a.api.approve(mac) } })
            if (state != "blocked") add("Block" to { reopen(a, "$name blocked") { a.api.block(mac) } })
            add("Rename" to {
                a.formDialog("Rename", listOf(Triple("Name", d.optString("name"), TEXT))) { (n) ->
                    reopen(a, "Renamed") { a.api.rename(mac, n) }
                }
            })
            add("Remove from the lists" to {
                a.confirm("Remove $name?", "It's forgotten. If it connects again it counts as a new device" +
                    " (waiting for approval while protection is on).", "Remove") {
                    reopen(a, "$name removed") { a.api.forget(mac) }
                }
            })
        }
        MaterialAlertDialogBuilder(a).setTitle("$name\n$mac")
            .setTiles(items.map { it.first }.toTypedArray()) { _, n -> items[n].second() }
            .show()
    }

    private fun add(a: MainActivity) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(a.dp(24), a.dp(8), a.dp(24), 0) }
        val mac = EditText(a).apply { hint = "MAC address, e.g. aa:bb:cc:dd:ee:ff"; inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS }
        val name = EditText(a).apply { hint = "Name (optional)"; inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_WORDS }
        box.addView(mac); box.addView(name)
        box.note("The MAC is on the device's label or in its WiFi settings. On phones, use the MAC shown for your " +
            "WiFi network (phones use a private MAC per network).")
        fun go(state: String) {
            val m = mac.text.toString().trim()
            val n = name.text.toString().trim()
            if (isRandom(m.replace(Regex("[^0-9A-Fa-f]"), ""))) a.toast("Note: that's a private MAC; the device may change it")
            reopen(a, if (state == "blocked") "Blocked" else "Allowed") {
                val res = a.api.post("mac_add", JSONObject().put("mac", m).put("name", n).put("state", state))
                if (res.has("error")) throw Exception(res.optString("error"))
            }
        }
        MaterialAlertDialogBuilder(a).setTitle("Add by MAC address").setView(box)
            .setPositiveButton("Allow") { _, _ -> go("approved") }
            .setNeutralButton("Block") { _, _ -> go("blocked") }
            .setNegativeButton("Cancel", null).show()
    }

    private fun bulk(a: MainActivity) {
        val text = EditText(a).apply {
            hint = "aa:bb:cc:dd:ee:ff Living room TV\n11-22-33-44-55-66 Kid's tablet"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            minLines = 5; setPadding(a.dp(24), a.dp(12), a.dp(24), a.dp(12))
        }
        fun go(state: String) = a.act {
            val res = a.api.post("mac_bulk", JSONObject().put("text", text.text.toString()).put("state", state))
            val skipped = res.optJSONArray("skipped")?.length() ?: 0
            a.toast("${res.optInt("added")} ${if (state == "blocked") "blocked" else "allowed"}" + if (skipped > 0) ", $skipped lines skipped" else "")
            val r = a.api.get("list"); a.runOnUiThread { show(a, r) }
        }
        MaterialAlertDialogBuilder(a).setTitle("Add a list")
            .setMessage("One device per line: its MAC, then a name if you like.")
            .setView(text)
            .setPositiveButton("Allow all") { _, _ -> go("approved") }
            .setNeutralButton("Block all") { _, _ -> go("blocked") }
            .setNegativeButton("Cancel", null).show()
    }
}
