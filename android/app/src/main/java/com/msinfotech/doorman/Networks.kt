package com.msinfotech.doorman

import android.text.InputType
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject

/**
 * Router → Networks: separate networks (IoT, cameras, kids, work…) and what
 * each may reach: the internet, the router itself, the other networks. Wired
 * devices join through switch ports (a VLAN), WiFi devices through a WiFi
 * network of its own. Changes undo themselves after 90 s unless confirmed.
 */
object Networks {
    private var dialog: AlertDialog? = null

    fun open(a: MainActivity) {
        a.act {
            val r = a.api.get("networks")
            val ports = try { a.api.get("vlans") } catch (e: Exception) { JSONObject() }
            a.runOnUiThread { show(a, r, ports) }
        }
    }

    private fun reopen(a: MainActivity, done: String, block: suspend () -> Unit) {
        a.act(done) {
            block()
            val r = a.api.get("networks")
            val ports = try { a.api.get("vlans") } catch (e: Exception) { JSONObject() }
            a.runOnUiThread { show(a, r, ports) }
        }
    }

    private fun show(a: MainActivity, r: JSONObject, vl: JSONObject) {
        dialog?.dismiss()
        val canChange = a.role == "owner" || a.role == "admin"
        val nets = r.optJSONArray("networks")?.objects().orEmpty()
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.note("Keep smart-home gadgets, cameras or guests on a network of their own, and choose what each one may reach.")
        nets.forEach { n ->
            val acc = n.optJSONObject("access") ?: JSONObject()
            val reach = acc.optJSONArray("reach")?.strings().orEmpty()
            val ssids = n.optJSONArray("ssids")?.objects().orEmpty().filter { it.optBoolean("enabled") }.map { it.optString("ssid") }.distinct()
            val sub = listOfNotNull(
                n.optString("address").ifEmpty { null },
                if (n.has("vlan") && !n.isNull("vlan")) "VLAN ${n.optInt("vlan")}" else null,
                if (ssids.isNotEmpty()) "WiFi: " + ssids.joinToString(", ") else null,
            ).joinToString(" · ") + "\n" + listOf(
                (if (acc.optBoolean("internet")) "✓" else "✗") + " internet",
                (if (acc.optBoolean("router")) "✓" else "✗") + " router",
                if (reach.isEmpty()) "reaches no other network" else "reaches " + reach.joinToString(", "),
            ).joinToString(" · ")
            box.row((if (n.optBoolean("main")) "Main network (${n.optString("name")})" else n.optString("name")), sub) {
                if (canChange) menu(a, n, nets)
            }
        }
        dialog = MaterialAlertDialogBuilder(a).setTitle("Networks")
            .setView(ScrollView(a).apply { addView(box) })
            .apply { if (canChange) setPositiveButton("Add network") { _, _ -> add(a, vl) } }
            .setNegativeButton("Close", null).show()
    }

    private fun menu(a: MainActivity, n: JSONObject, nets: List<JSONObject>) {
        val name = n.optString("name")
        val items = buildList<Pair<String, () -> Unit>> {
            add("What it can reach" to { access(a, n, nets) })
            if (!n.optBoolean("main")) add("Remove this network" to {
                a.confirm("Remove $name?", "Its WiFi network, addresses and rules go away; wired ports on it go back to the main network. " +
                    "If the router stops answering, the change is undone after 90 seconds.", "Remove") {
                    reopen(a, "$name removed") { a.api.change("network_delete", JSONObject().put("name", name)) }
                }
            })
        }
        MaterialAlertDialogBuilder(a).setTitle(name)
            .setItems(items.map { it.first }.toTypedArray()) { _, i -> items[i].second() }.show()
    }

    private fun access(a: MainActivity, n: JSONObject, nets: List<JSONObject>) {
        val name = n.optString("name")
        val zone = n.optString("zone")
        val acc = n.optJSONObject("access") ?: JSONObject()
        val reach = acc.optJSONArray("reach")?.strings().orEmpty()
        val others = nets.filter { it.optString("zone") != zone }
        val labels = listOf("The internet", "The router itself (its settings pages and this app)") +
            others.map { "Devices on " + (if (it.optBoolean("main")) "the main network" else it.optString("name")) }
        val checked = (listOf(acc.optBoolean("internet"), acc.optBoolean("router")) +
            others.map { it.optString("zone") in reach }).toBooleanArray()
        MaterialAlertDialogBuilder(a).setTitle("Devices on $name may reach")
            .setMultiChoiceItems(labels.toTypedArray(), checked) { _, i, on -> checked[i] = on }
            .setPositiveButton("Save") { _, _ ->
                val set = JSONObject().put("internet", checked[0]).put("router", checked[1])
                    .put("reach", JSONArray(others.filterIndexed { i, _ -> checked[i + 2] }.map { it.optString("zone") }))
                reopen(a, "Saved") { a.api.change("network_access", JSONObject().put("name", name).put("set", set)) }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun add(a: MainActivity, vl: JSONObject) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(a.dp(24), a.dp(8), a.dp(24), 0) }
        fun field(hint: String, type: Int) = EditText(a).apply { this.hint = hint; inputType = type }.also { box.addView(it) }
        val name = field("Name, e.g. iot, cameras, kids", InputType.TYPE_CLASS_TEXT)
        box.note("What may devices on it reach?")
        val group = RadioGroup(a)
        listOf(1 to "Internet only (smart-home gadgets, guests)", 2 to "Nothing: no internet, no other networks (cameras that shouldn't phone home)",
            3 to "Internet and the main network, both ways (a trusted network)").forEach { (id, t) ->
            group.addView(RadioButton(a).apply { this.id = id; text = t })
        }
        group.check(1)
        box.addView(group)
        box.note("WiFi network for it (optional): its own name and password, on all radios.")
        val ssid = field("WiFi name (blank = no WiFi)", InputType.TYPE_CLASS_TEXT)
        val key = field("WiFi password (8-63 characters)", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD)
        MaterialAlertDialogBuilder(a).setTitle("Add network")
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Next") { _, _ ->
                val set = JSONObject().put("name", name.text.toString().trim().lowercase())
                    .put("preset", when (group.checkedRadioButtonId) { 2 -> "isolated"; 3 -> "trusted"; else -> "internet" })
                if (ssid.text.isNotBlank()) set.put("ssid", ssid.text.toString().trim()).put("key", key.text.toString())
                pickPorts(a, vl, set)
            }.setNegativeButton("Cancel", null).show()
    }

    /** Wired ports for the new network (they leave the main network). */
    private fun pickPorts(a: MainActivity, vl: JSONObject, set: JSONObject) {
        val ports = vl.optJSONArray("bridges")?.objects().orEmpty()
            .firstOrNull { it.optString("name") == "br-lan" }?.optJSONArray("ports")?.strings().orEmpty()
        fun go() = reopen(a, "Network ${set.optString("name")} added") { a.api.change("network_add", JSONObject().put("set", set)) }
        if (ports.isEmpty()) { go(); return }
        val checked = BooleanArray(ports.size)
        MaterialAlertDialogBuilder(a).setTitle("Wired ports for it (optional)")
            .setMultiChoiceItems(ports.map { "$it (moves off the main network)" }.toTypedArray(), checked) { _, i, on -> checked[i] = on }
            .setPositiveButton("Add network") { _, _ ->
                val sel = ports.filterIndexed { i, _ -> checked[i] }
                if (sel.isNotEmpty()) set.put("ports", JSONArray(sel.map { JSONObject().put("port", it).put("tagged", false) }))
                go()
            }.setNegativeButton("Cancel", null).show()
    }
}
