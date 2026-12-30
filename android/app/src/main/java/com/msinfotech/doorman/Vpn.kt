package com.msinfotech.doorman

import android.provider.OpenableColumns
import android.text.InputType
import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.journeyapps.barcodescanner.ScanOptions
import org.json.JSONObject

/**
 * Router → VPN: WireGuard profiles on the router, from a provider's .conf file,
 * its QR code or pasted text. A device picks one in its menu ("Internet
 * through"); everything else keeps the normal internet.
 */
object Vpn {
    private const val MAX_CONF = 16_384
    private const val UNDO = "If the app loses the router after the change, the router undoes it by itself within 90 seconds."

    private var dismiss: (() -> Unit)? = null

    fun open(a: MainActivity) = load(a) { show(a, it) }

    /** The router's VPN status; a clear message when its Doorman is too old. */
    private fun load(a: MainActivity, then: (JSONObject) -> Unit) {
        a.act {
            val s = a.api.get("vpn")
            when {
                s.optString("error") == "unknown action" ->
                    throw IllegalStateException("update Doorman on the router first (3.6.0 or newer)")
                s.has("error") -> throw IllegalStateException(s.optString("error"))
            }
            a.runOnUiThread { then(s) }
        }
    }

    private fun profiles(s: JSONObject) = s.optJSONArray("profiles")?.objects().orEmpty()

    private fun state(p: JSONObject): String {
        val last = p.optLong("last_handshake")
        return when {
            !p.optBoolean("on") -> "Off"
            p.optBoolean("connected") -> "Connected"
            last > 0 -> "Not answering, last seen " + ago(last)
            else -> "Not connected yet"
        }
    }

    private fun devices(n: Int) = when (n) { 0 -> "no devices"; 1 -> "1 device"; else -> "$n devices" }

    private fun show(a: MainActivity, s: JSONObject) {
        val canChange = a.can("internet")
        val list = profiles(s)
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        when {
            s.optString("mode") == "ap" ->
                box.note("This router is an access point. The VPN has to run on the main router.")
            !s.optBoolean("installed") -> {
                box.note("Send some devices' internet through a VPN, while the others keep the normal internet. " +
                    "It needs WireGuard on the router, and a WireGuard config from your VPN provider.")
                if (canChange && a.can("software")) box.buttons("Install WireGuard" to { dismiss?.invoke(); install(a, s) })
            }
            list.isEmpty() ->
                box.note("Add the WireGuard config from your VPN provider, then pick which devices use it in the Devices tab, under VPN.")
            else -> {
                list.forEach { p ->
                    box.row(p.optString("name"), listOfNotNull(
                        state(p), p.optString("server").ifEmpty { null }, users(p),
                        if (p.optBoolean("on")) "↓ ${formatBytes(p.optLong("down"))} ↑ ${formatBytes(p.optLong("up"))}" else null,
                    ).joinToString(" · ")) { dismiss?.invoke(); profile(a, p, canChange) }
                }
                box.note("Pick which devices use a VPN in the Devices tab, under VPN. For a whole WiFi: Router, Networks, Internet through.")
            }
        }
        val dlg = MaterialAlertDialogBuilder(a).setTitle("VPN")
            .setView(ScrollView(a).apply { addView(box) })
            .setNegativeButton("Close", null)
            .apply {
                if (canChange && s.optBoolean("installed") && s.optString("mode") != "ap")
                    setPositiveButton("Add VPN") { _, _ -> add(a) }
            }.show()
        dismiss = { dlg.dismiss() }
    }

    private fun nets(p: JSONObject) = p.optJSONArray("networks")?.strings().orEmpty()

    /** "2 devices and all of ela" */
    private fun users(p: JSONObject): String {
        val n = nets(p); val all = "all of " + n.joinToString(" and ")
        return if (n.isEmpty()) devices(p.optInt("devices")) else if (p.optInt("devices") == 0) all else "${devices(p.optInt("devices"))} and $all"
    }

    private fun install(a: MainActivity, s: JSONObject) {
        val pkgs = s.optJSONArray("packages")?.strings()?.ifEmpty { null } ?: listOf("wireguard-tools")
        PkgJob.run(a, "pkg_install", pkgs, "Installing WireGuard", "WireGuard installed. Open VPN again to add your config.")
    }

    // --- One profile ---

    private fun profile(a: MainActivity, p: JSONObject, canChange: Boolean) {
        val n = p.optInt("devices")
        val nets = nets(p)
        val on = p.optBoolean("on")
        val kill = p.optBoolean("kill_switch")
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.row(state(p), listOf(p.optString("server"), users(p)).filter { it.isNotEmpty() }.joinToString(" · "))
        box.row("Data since it started", "↓ ${formatBytes(p.optLong("down"))} ↑ ${formatBytes(p.optLong("up"))}")
        if (p.optString("dns").isNotEmpty())
            box.row("DNS server", "${p.optString("dns")}. Its devices use this one, so ad blocking on the router (AdGuard Home) doesn't apply to them.")
        if (!p.optBoolean("full")) box.note("This VPN only carries some addresses (its AllowedIPs). Everything else uses the normal internet.")
        if (canChange) {
            box.row(if (on) "Turn off" else "Turn on") { dismiss?.invoke()
                if (on && (n > 0 || nets.isNotEmpty())) a.confirm("Turn ${p.optString("name")} off?", listOfNotNull(
                    if (n > 0) "${devices(n).replaceFirstChar { it.uppercase() }} on this VPN will use the normal internet until you turn it on again." else null,
                    if (nets.isEmpty()) null else "The network ${nets.joinToString(" and ")} " + if (kill) "will have no internet until then, because the kill switch is on." else "will use the normal internet too.",
                ).joinToString("\n\n"), "Turn off") {
                    set(a, p, "VPN off", JSONObject().put("on", false))
                } else set(a, p, if (on) "VPN off" else "VPN on", JSONObject().put("on", !on))
            }
            if (p.optBoolean("full")) box.row("Kill switch: " + if (kill) "on" else "off",
                if (kill) "If the VPN drops, its devices have no internet, so nothing goes out past the VPN"
                else "If the VPN goes down, its devices may use the normal internet") { dismiss?.invoke()
                if (kill) a.confirm("Turn the kill switch off?", "If the VPN goes down, its devices may use your normal internet, " +
                    "and sites and your ISP can see them.", "Turn off") { set(a, p, "Kill switch off", JSONObject().put("kill_switch", false)) }
                else set(a, p, "Kill switch on", JSONObject().put("kill_switch", true))
            }
            box.row("Rename") { dismiss?.invoke()
                a.formDialog("Rename VPN", listOf(Triple("Name", p.optString("name"), TEXT))) { (name) ->
                    set(a, p, "Renamed", JSONObject().put("name", name))
                }
            }
            box.row("Remove") { dismiss?.invoke()
                if (nets.isNotEmpty()) a.info("A network uses this VPN", "Everything on ${nets.joinToString(" and ")} goes through it. Pick something else for that first: Router, Networks, ${nets[0]}, Internet through.")
                else a.confirm("Remove ${p.optString("name")}?", "Its config is deleted from the router" +
                    (if (n > 0) ", and ${devices(n)} will use the normal internet." else "."), "Remove") {
                    a.act("VPN removed") { a.api.change("vpn_delete", JSONObject().put("id", p.optString("id"))) }
                }
            }
        }
        val dlg = MaterialAlertDialogBuilder(a).setTitle(p.optString("name"))
            .setView(ScrollView(a).apply { addView(box) })
            .setNegativeButton("Close", null).show()
        dismiss = { dlg.dismiss() }
    }

    private fun set(a: MainActivity, p: JSONObject, done: String, set: JSONObject) {
        a.act(done) { a.api.change("vpn_set", JSONObject().put("id", p.optString("id")).put("set", set)) }
    }

    // --- Adding one ---

    private fun add(a: MainActivity) {
        val ways = arrayOf("Pick the .conf file\nDownloaded from your VPN provider", "Scan its QR code\nShown on your provider's website", "Paste the config\nCopied as text")
        MaterialAlertDialogBuilder(a).setTitle("Add a WireGuard VPN")
            .setTiles(ways) { _, i ->
                when (i) {
                    0 -> fromFile(a)
                    1 -> {
                        a.onScan = { save(a, "", it) }
                        a.scanQr.launch(ScanOptions().setPrompt("Scan the WireGuard QR code").setBeepEnabled(false).setOrientationLocked(false))
                    }
                    else -> a.formDialog("Paste the config", listOf(Triple("WireGuard config", "",
                        InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS)),
                        ok = "Next", message = "The whole text, from [Interface] to the end.") { (text) -> save(a, "", text) }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun fromFile(a: MainActivity) {
        a.onRestoreSource = { uri ->
            try {
                val name = a.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }.orEmpty()
                val bytes = a.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (bytes == null || bytes.isEmpty() || bytes.size > MAX_CONF) a.toast("That isn't a WireGuard config.")
                else save(a, name.substringBeforeLast('.'), String(bytes, Charsets.UTF_8))
            } catch (e: Exception) { a.toast("Can't read that file: ${e.message?.take(100)}") }
        }
        a.openBackup.launch(arrayOf("*/*"))
    }

    private fun save(a: MainActivity, name: String, conf: String) {
        if (!conf.contains("[Interface]", ignoreCase = true) || !conf.contains("[Peer]", ignoreCase = true)) {
            a.info("Not a WireGuard config", "It needs an [Interface] and a [Peer] part. Download the WireGuard config from your VPN provider's website; " +
                "OpenVPN files (.ovpn) don't work here.")
            return
        }
        a.formDialog("Name this VPN", listOf(Triple("Name", name.take(30), TEXT)), ok = "Add",
            message = "No device uses it until you pick one. If its devices lose the VPN, they have no internet instead of the normal one (kill switch; you can turn that off).\n\n" +
                "The first VPN restarts the router's network, so WiFi may drop for up to a minute. $UNDO") { (n) ->
            a.act("VPN added. Pick its devices in the Devices tab.") {
                a.api.change("vpn_add", JSONObject().put("set", JSONObject().put("name", n).put("conf", conf)))
            }
        }
    }

    // --- Devices tab, VPN filter ---

    /** The profiles, for the Devices tab; null when the router's Doorman is too old or didn't answer. */
    suspend fun fetch(a: MainActivity): List<JSONObject>? = try {
        a.api.get("vpn").takeIf { !it.has("error") }?.let { profiles(it) }
    } catch (e: Exception) { null }

    /** A profile's card in the Devices tab, with the + button. */
    fun card(a: MainActivity, root: LinearLayout, p: JSONObject, all: List<Device>) {
        val id = p.optString("id")
        val here = all.count { it.vpn == id }
        root.card {
            row(p.optString("name"), listOfNotNull(state(p), p.optString("server").ifEmpty { null }, devices(here)).joinToString(" · "),
                icon = R.drawable.ic_shield) { profile(a, p, a.can("internet")) }
            if (a.can("internet")) buttons("＋  Add device" to { addDevices(a, p, all) })
        }
    }

    private fun addDevices(a: MainActivity, p: JSONObject, all: List<Device>) {
        val id = p.optString("id")
        val list = all.filter { it.state == "approved" && it.vpn != id }.sortedWith(compareBy({ !it.online }, { it.label.lowercase() }))
        if (list.isEmpty()) { a.info("No devices to add", "Every approved device is already on this VPN. New devices have to be approved first."); return }
        val picked = BooleanArray(list.size)
        // Address and state too: one phone can be in the list twice, with an old and a new MAC address.
        val names = list.map { d ->
            d.label + "\n" + listOfNotNull(if (d.online) "Online" else "Offline", d.ip.ifEmpty { null } ?: d.mac,
                d.vpnName?.let { "now on $it" }).joinToString(" · ")
        }
        MaterialAlertDialogBuilder(a).setTitle("Add to ${p.optString("name")}")
            .setMultiChoiceItems(names.toTypedArray(), picked) { _, i, on -> picked[i] = on }
            .setPositiveButton("Add") { _, _ ->
                val chosen = list.filterIndexed { i, _ -> picked[i] }
                if (chosen.isNotEmpty()) a.act("${devices(chosen.size).replaceFirstChar { it.uppercase() }} added to the VPN") {
                    chosen.forEach { a.api.post("device_set", JSONObject().put("mac", it.mac).put("vpn", id)) }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    // --- Device menu: Internet through ---

    fun pickFor(a: MainActivity, d: Device) = load(a) { s ->
        val list = profiles(s)
        if (list.isEmpty()) {
            a.confirm("No VPN yet", "Add a WireGuard VPN on the router first (Router → VPN), then pick it for ${d.label}.", "Open VPN") { show(a, s) }
            return@load
        }
        val ids = listOf<String?>(null) + list.map { it.optString("id") }
        val names = listOf("Normal internet") + list.map { "VPN: ${it.optString("name")} (${state(it)})" }
        MaterialAlertDialogBuilder(a).setTitle("Internet for ${d.label}")
            .setSingleChoiceItems(names.toTypedArray(), ids.indexOf(d.vpn).coerceAtLeast(0)) { dlg, i ->
                dlg.dismiss()
                a.act(if (i == 0) "${d.label} uses the normal internet" else "${d.label} uses the VPN") {
                    a.api.post("device_set", JSONObject().put("mac", d.mac).put("vpn", ids[i] ?: JSONObject.NULL))
                }
            }.setNegativeButton("Cancel", null).show()
    }
}
