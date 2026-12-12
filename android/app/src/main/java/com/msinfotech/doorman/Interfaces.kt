package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject

/**
 * Router → Interfaces: the router's network interfaces (start, stop, restart,
 * edit, add, delete), network devices (MTU, MAC address, bridge ports) and
 * VLANs (on a bridge, or tagged on one port).
 * Changes are undone by the router after 90 s unless the app can confirm them.
 */
object Interfaces {
    private var dialog: AlertDialog? = null

    fun open(a: MainActivity) {
        a.act {
            val r = a.api.get("ifaces")
            a.runOnUiThread { show(a, r) }
        }
    }

    private fun reopen(a: MainActivity, done: String, block: suspend () -> Unit) {
        a.act(done) { block(); val r = a.api.get("ifaces"); a.runOnUiThread { show(a, r) } }
    }

    private fun show(a: MainActivity, r: JSONObject) {
        dialog?.dismiss()
        val canChange = a.role != "viewer"
        val ifaces = r.optJSONArray("interfaces")?.objects().orEmpty()
        val devices = r.optJSONArray("devices")?.objects().orEmpty()
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.sectionTitle("Interfaces")
        ifaces.forEach { i ->
            val state = when {
                i.optBoolean("disabled") -> "disabled"
                i.optBoolean("up") -> "up " + formatDuration(i.optLong("uptime"))
                i.optString("error").isNotEmpty() -> "error: " + i.optString("error")
                else -> "down"
            }
            val addr = i.optJSONArray("ipv4")?.strings().orEmpty().joinToString(", ")
            val t = i.optJSONObject("traffic")
            box.row(
                (if (i.optBoolean("up")) "🟢 " else "⚪ ") + i.optString("name") + if (i.optBoolean("current")) " (this app)" else "",
                listOf(i.optString("proto").uppercase(), state, addr, i.optString("l3_device"),
                    i.optString("zone").let { if (it.isEmpty()) "" else "zone $it" }).filter { it.isNotEmpty() }.joinToString(" · ") +
                    (t?.let { "\n↓ ${formatBytes(it.optLong("rx"))} ↑ ${formatBytes(it.optLong("tx"))}" } ?: ""),
            ) { if (canChange && !i.optBoolean("loopback")) ifaceMenu(a, i, r) }
        }
        box.sectionTitle("Devices")
        devices.forEach { d ->
            val ports = d.optJSONArray("ports")?.strings().orEmpty()
            box.row(
                (if (d.optBoolean("up")) "🟢 " else "⚪ ") + d.optString("name"),
                listOf(d.optString("type"), "MTU ${d.optInt("mtu")}", d.optString("mac"),
                    if (d.optString("speed").isNotEmpty() && d.optBoolean("carrier")) d.optString("speed") else "")
                    .filter { it.isNotEmpty() }.joinToString(" · ") +
                    (if (ports.isNotEmpty()) "\nPorts: " + ports.joinToString(", ") else ""),
            ) { if (canChange) deviceMenu(a, d, devices) }
        }
        r.optJSONObject("vlans")?.let { v -> vlanSection(a, box, v, r, canChange) }
        dialog = MaterialAlertDialogBuilder(a).setTitle("Interfaces")
            .setView(ScrollView(a).apply { addView(box) })
            .apply { if (canChange) setPositiveButton("Add interface") { _, _ -> add(a, r) } }
            .setNegativeButton("Close", null).show()
    }

    private fun ifaceMenu(a: MainActivity, i: JSONObject, r: JSONObject) {
        val name = i.optString("name")
        val current = i.optBoolean("current")
        fun act(what: String, done: String) = reopen(a, done) {
            a.api.post("iface_action", JSONObject().put("name", name).put("action", what))
        }
        val items = buildList<Pair<String, () -> Unit>> {
            if (i.optBoolean("up")) {
                add("Restart" to { act("restart", "$name restarted") })
                if (!current) add("Stop" to {
                    a.confirm("Stop $name?", "Devices and connections that use it go offline until you start it again.", "Stop") {
                        act("down", "$name stopped")
                    }
                })
            } else add("Start" to { act("up", "$name started") })
            add("Edit settings" to { edit(a, i) })
            add("Protocol: ${i.optString("proto")}" to { proto(a, i, r) })
            add("Firewall zone: ${i.optString("zone").ifEmpty { "none" }}" to { zone(a, i, r) })
            if (!current) add("Delete" to {
                a.confirm("Delete $name?", "The interface and its DHCP settings are removed. " +
                    "If the router stops answering, the change is undone after 90 seconds.", "Delete") {
                    reopen(a, "$name deleted") { a.api.change("iface_delete", JSONObject().put("name", name)) }
                }
            })
        }
        MaterialAlertDialogBuilder(a).setTitle(name + if (current) " (the app uses this one)" else "")
            .setTiles(items.map { it.first }.toTypedArray()) { _, n -> items[n].second() }
            .show()
    }

    private fun save(a: MainActivity, name: String, set: JSONObject) =
        reopen(a, "Saved") { a.api.change("iface_edit", JSONObject().put("name", name).put("set", set)) }

    private fun edit(a: MainActivity, i: JSONObject) {
        val name = i.optString("name")
        val c = i.optJSONObject("config") ?: JSONObject()
        val dns = c.optJSONArray("dns")?.strings().orEmpty().joinToString(" ")
        when (i.optString("proto")) {
            "static" -> a.formDialog("Edit $name", listOf(
                Triple("Address", c.optString("ipaddr"), IP), Triple("Netmask", c.optString("netmask"), IP),
                Triple("Gateway (optional)", c.optString("gateway"), IP), Triple("DNS servers (optional)", dns, IP),
                Triple("Device", i.optString("device"), TEXT)),
                message = if (i.optBoolean("current")) "The app connects through this interface. If it can't reach the router after the change, the router undoes it after 90 seconds." else null,
            ) { (ip, mask, gw, d, dev) ->
                save(a, name, JSONObject().put("ipaddr", ip).put("netmask", mask).put("gateway", gw).put("dns", d).put("device", dev))
            }
            "pppoe" -> a.formDialog("Edit $name", listOf(
                Triple("Username", c.optString("username"), TEXT), Triple("Password (blank = keep)", "", PASSWORD),
                Triple("DNS servers (blank = from ISP)", dns, IP), Triple("Device", i.optString("device"), TEXT)),
            ) { (u, p, d, dev) ->
                save(a, name, JSONObject().put("username", u).put("password", p).put("dns", d).put("device", dev))
            }
            else -> a.formDialog("Edit $name", listOf(
                Triple("DNS servers (blank = automatic)", dns, IP), Triple("Device", i.optString("device"), TEXT)),
            ) { (d, dev) -> save(a, name, JSONObject().put("dns", d).put("device", dev)) }
        }
    }

    private fun proto(a: MainActivity, i: JSONObject, r: JSONObject) {
        val name = i.optString("name")
        val protos = r.optJSONArray("protos")?.strings().orEmpty()
        val labels = protos.map { protoLabel(it) }.toTypedArray()
        MaterialAlertDialogBuilder(a).setTitle("Protocol for $name")
            .setSingleChoiceItems(labels, protos.indexOf(i.optString("proto"))) { d, n ->
                d.dismiss()
                val p = protos[n]
                if (p == i.optString("proto")) return@setSingleChoiceItems
                if (p == "static") a.formDialog("Static address for $name", listOf(
                    Triple("Address", "", IP), Triple("Netmask", "255.255.255.0", IP), Triple("Gateway (optional)", "", IP))
                ) { (ip, mask, gw) -> save(a, name, JSONObject().put("proto", p).put("ipaddr", ip).put("netmask", mask).put("gateway", gw)) }
                else if (p == "pppoe") a.formDialog("PPPoE login for $name", listOf(
                    Triple("Username", "", TEXT), Triple("Password", "", PASSWORD))
                ) { (u, pw) -> save(a, name, JSONObject().put("proto", p).put("username", u).put("password", pw)) }
                else save(a, name, JSONObject().put("proto", p))
            }.setNegativeButton("Cancel", null).show()
    }

    private fun protoLabel(p: String) = when (p) {
        "static" -> "Static address"; "dhcp" -> "DHCP client"; "dhcpv6" -> "DHCPv6 client"
        "pppoe" -> "PPPoE"; "none" -> "Unmanaged"; else -> p
    }

    private fun zone(a: MainActivity, i: JSONObject, r: JSONObject) {
        val zones = listOf("") + r.optJSONArray("zones")?.strings().orEmpty()
        MaterialAlertDialogBuilder(a).setTitle("Firewall zone for ${i.optString("name")}")
            .setSingleChoiceItems(zones.map { it.ifEmpty { "None" } }.toTypedArray(), zones.indexOf(i.optString("zone"))) { d, n ->
                d.dismiss()
                save(a, i.optString("name"), JSONObject().put("zone", zones[n]))
            }.setNegativeButton("Cancel", null).show()
    }

    private fun add(a: MainActivity, r: JSONObject) {
        val zones = r.optJSONArray("zones")?.strings().orEmpty()
        a.formDialog("Add interface", listOf(
            Triple("Name (letters, digits, _)", "", TEXT), Triple("Device (e.g. br-lan, lan4, wan.100)", "", TEXT),
            Triple("Static address (blank = DHCP client)", "", IP), Triple("Firewall zone (${zones.joinToString("/")})", "", TEXT)),
            ok = "Add",
        ) { (n, dev, ip, z) ->
            val set = JSONObject().put("device", dev).put("zone", z)
            if (ip.isNotEmpty()) set.put("proto", "static").put("ipaddr", ip) else set.put("proto", "dhcp")
            reopen(a, "$n added") { a.api.change("iface_add", JSONObject().put("name", n).put("set", set)) }
        }
    }

    private fun deviceMenu(a: MainActivity, d: JSONObject, all: List<JSONObject>) {
        val name = d.optString("name")
        val c = d.optJSONObject("configured")
        val bridge = d.optString("type") == "bridge"
        val items = buildList<Pair<String, () -> Unit>> {
            add("MTU and MAC address" to {
                a.formDialog("Edit $name", listOf(
                    Triple("MTU (blank = default)", c?.optString("mtu").orEmpty(), NUMBER),
                    Triple("MAC address (blank = default)", c?.optString("macaddr").orEmpty(), TEXT)),
                ) { (mtu, mac) ->
                    reopen(a, "Saved") { a.api.change("device_edit", JSONObject().put("name", name).put("set", JSONObject().put("mtu", mtu).put("macaddr", mac))) }
                }
            })
            if (bridge && c != null) add("Bridge ports" to { ports(a, name, d, all) })
        }
        MaterialAlertDialogBuilder(a).setTitle(name)
            .setTiles(items.map { it.first }.toTypedArray()) { _, n -> items[n].second() }
            .show()
    }

    private fun ports(a: MainActivity, name: String, d: JSONObject, all: List<JSONObject>) {
        val cur = d.optJSONObject("configured")?.optJSONArray("ports")?.strings().orEmpty()
        // Physical ports and VLANs; WiFi joins bridges by itself and isn't listed.
        val cands = all.filter { it.optString("type") in listOf("dsa", "ethernet", "vlan", "8021q") && it.optString("name") != name }
            .map { it.optString("name") }.union(cur).toList()
        val checked = BooleanArray(cands.size) { cands[it] in cur }
        MaterialAlertDialogBuilder(a).setTitle("Ports in $name")
            .setMultiChoiceItems(cands.toTypedArray(), checked) { _, n, on -> checked[n] = on }
            .setPositiveButton("Save") { _, _ ->
                val sel = cands.filterIndexed { n, _ -> checked[n] }
                reopen(a, "Saved") { a.api.change("device_edit", JSONObject().put("name", name).put("set", JSONObject().put("ports", JSONArray(sel)))) }
            }.setNegativeButton("Cancel", null).show()
    }


    // --- VLANs ---

    private fun vlanSection(a: MainActivity, box: LinearLayout, v: JSONObject, r: JSONObject, canChange: Boolean) {
        box.sectionTitle("VLANs")
        val bv = v.optJSONArray("bridge")?.objects().orEmpty()
        val tv = v.optJSONArray("tagged")?.objects().orEmpty()
        if (bv.isEmpty() && tv.isEmpty()) box.note("No VLANs. A VLAN splits ports into separate networks " +
            "(cameras, smart-home, work), or carries several networks on one cable to a switch or access point.")
        fun used(x: JSONObject) = x.optJSONArray("interfaces")?.strings().orEmpty()
            .let { if (it.isEmpty()) "\nNo interface uses it yet" else "\nUsed by " + it.joinToString(", ") }
        bv.forEach { x ->
            val ports = x.optJSONArray("ports")?.objects().orEmpty()
            box.row("VLAN ${x.optInt("vid")} on ${x.optString("bridge")}",
                (if (ports.isEmpty()) "No ports" else ports.joinToString(", ") {
                    it.optString("port") + if (it.optBoolean("tagged")) " (tagged)" else ""
                }) + used(x)) { if (canChange) vlanMenu(a, x, v, r) }
        }
        tv.forEach { x ->
            box.row(x.optString("device"), "VLAN ${x.optInt("vid")} tagged on ${x.optString("port")}" + used(x)) {
                if (canChange) vlanMenu(a, x, v, r)
            }
        }
        if (canChange) box.row("Add VLAN", "On the LAN ports, or tagged on one port (e.g. an ISP VLAN on wan)") { addVlan(a, v, r) }
    }

    private fun vlanMenu(a: MainActivity, x: JSONObject, v: JSONObject, r: JSONObject) {
        val bridge = x.has("bridge")
        val title = if (bridge) "VLAN ${x.optInt("vid")} on ${x.optString("bridge")}" else x.optString("device")
        val items = buildList<Pair<String, () -> Unit>> {
            if (bridge) add("Ports" to {
                val members = v.optJSONArray("bridges")?.objects().orEmpty()
                    .firstOrNull { it.optString("name") == x.optString("bridge") }?.optJSONArray("ports")?.strings().orEmpty()
                val cur = x.optJSONArray("ports")?.objects().orEmpty().associate { it.optString("port") to if (it.optBoolean("tagged")) 2 else 1 }
                portsDialog(a, "Ports in $title", members, cur) { ports ->
                    reopen(a, "Saved") { a.api.change("vlan_edit", JSONObject().put("id", x.optString("id")).put("set", JSONObject().put("ports", ports))) }
                }
            })
            add("Delete" to {
                a.confirm("Delete $title?", "Interfaces on it stop working until you give them another device. " +
                    "Its ports go back to VLAN 1. If the router stops answering, the change is undone after 90 seconds.", "Delete") {
                    reopen(a, "VLAN deleted") { a.api.change("vlan_delete", JSONObject().put("id", x.optString("id"))) }
                }
            })
        }
        MaterialAlertDialogBuilder(a).setTitle(title)
            .setTiles(items.map { it.first }.toTypedArray()) { _, n -> items[n].second() }
            .show()
    }

    /** Each port: not in the VLAN, untagged (its own traffic is this VLAN) or tagged (carries it to a VLAN-aware switch). */
    private fun portsDialog(a: MainActivity, title: String, members: List<String>, cur: Map<String, Int>, onSave: (JSONArray) -> Unit) {
        val modes = listOf("Not in this VLAN", "Untagged", "Tagged")
        val state = members.associateWith { cur[it] ?: 0 }.toMutableMap()
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.note("Tap a port to change it. Untagged: a device plugged into it is on this VLAN (a port is untagged in one VLAN only, " +
            "so it leaves its other one). Tagged: the port carries this VLAN to a switch or access point that understands VLANs.")
        members.forEach { p ->
            val row = box.row(p, modes[state[p]!!])
            val sub = (row.getChildAt(0) as LinearLayout).getChildAt(1) as android.widget.TextView
            row.asTile().setOnClickListener { state[p] = (state[p]!! + 1) % 3; sub.text = modes[state[p]!!] }
        }
        MaterialAlertDialogBuilder(a).setTitle(title)
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Save") { _, _ ->
                onSave(JSONArray(state.filter { it.value > 0 }.map { (p, m) -> JSONObject().put("port", p).put("tagged", m == 2) }))
            }.setNegativeButton("Cancel", null).show()
    }

    private fun addVlan(a: MainActivity, v: JSONObject, r: JSONObject) {
        val bridges = v.optJSONArray("bridges")?.objects().orEmpty().filter { (it.optJSONArray("ports")?.length() ?: 0) > 0 }
        val ports = v.optJSONArray("ports")?.strings().orEmpty()
        val kinds = bridges.map { "On ${it.optString("name")} (split its ports)" } + "Tagged on one port"
        MaterialAlertDialogBuilder(a).setTitle("Add VLAN")
            .setTiles(kinds.toTypedArray()) { _, n ->
                if (n < bridges.size) {
                    val b = bridges[n]
                    vlanForm(a, r, "VLAN on ${b.optString("name")}", dhcpDefault = false) { vid, iface, set ->
                        portsDialog(a, "Ports in VLAN $vid", b.optJSONArray("ports")?.strings().orEmpty(), emptyMap()) { sel ->
                            send(a, JSONObject().put("kind", "bridge").put("bridge", b.optString("name")).put("vid", vid).put("ports", sel), iface, set)
                        }
                    }
                } else MaterialAlertDialogBuilder(a).setTitle("Which port?")
                    .setTiles(ports.toTypedArray()) { _, k ->
                        vlanForm(a, r, "Tagged VLAN on ${ports[k]}", dhcpDefault = true) { vid, iface, set ->
                            send(a, JSONObject().put("kind", "tagged").put("port", ports[k]).put("vid", vid), iface, set)
                        }
                    }.show()
            }.setNegativeButton("Cancel", null).show()
    }

    private fun vlanForm(a: MainActivity, r: JSONObject, title: String, dhcpDefault: Boolean, next: (Int, String, JSONObject) -> Unit) {
        val zones = r.optJSONArray("zones")?.strings().orEmpty()
        a.formDialog(title, listOf(
            Triple("VLAN id (1-4094)", "", NUMBER),
            Triple("New interface name (blank = none yet)", "", TEXT),
            Triple(if (dhcpDefault) "Static address (blank = DHCP client)" else "Router address on it, e.g. 192.168.10.1", "", IP),
            Triple("Firewall zone (${zones.joinToString("/")})", "", TEXT)),
            message = "VLAN 1 is made for the ports' current network the first time, so nothing already connected changes.",
            ok = "Next",
        ) { (vid, iface, ip, z) ->
            val id = vid.toIntOrNull()
            if (id == null || id !in 1..4094) { a.toast("The VLAN id must be 1-4094"); return@formDialog }
            val set = JSONObject()
            if (ip.isNotEmpty()) set.put("proto", "static").put("ipaddr", ip) else if (dhcpDefault) set.put("proto", "dhcp")
            if (z.isNotEmpty()) set.put("zone", z)
            next(id, iface.trim(), set)
        }
    }

    private fun send(a: MainActivity, f: JSONObject, iface: String, set: JSONObject) {
        if (iface.isNotEmpty()) f.put("iface", iface).put("set", set)
        reopen(a, "VLAN ${f.optInt("vid")} added") { a.api.change("vlan_add", JSONObject().put("set", f)) }
    }
}
