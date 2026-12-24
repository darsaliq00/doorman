package com.msinfotech.doorman

import android.text.InputType.TYPE_CLASS_NUMBER
import android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/** Internet speed limit for one device (router: slow.uc). */
object SpeedLimit {
    private val PICKS = listOf(1, 2, 5, 10)

    /** "↓ 5 ↑ 2 Mbps", "5 Mbps" both ways, "↓ 5 Mbps" one way. */
    fun text(s: SpeedCap): String = when {
        s.down == s.up -> mbps(s.down) + " Mbps"
        s.up == 0L -> "↓ ${mbps(s.down)} Mbps"
        s.down == 0L -> "↑ ${mbps(s.up)} Mbps"
        else -> "↓ ${mbps(s.down)} ↑ ${mbps(s.up)} Mbps"
    } + if (s.on) "" else " (off)"

    private fun mbps(kbit: Long): String =
        java.math.BigDecimal(kbit).movePointLeft(3).stripTrailingZeros().toPlainString()

    /** Mbps as typed, in kbit/s; 0 when empty, null when it's no usable number. */
    private fun kbit(text: String): Long? {
        if (text.isBlank()) return 0
        val v = text.trim().replace(',', '.').toDoubleOrNull() ?: return null
        return (v * 1000).toLong().takeIf { it in 64..10_000_000 }
    }

    fun edit(a: MainActivity, d: Device, offloading: Boolean) {
        if (!d.canLimitSpeed) {
            a.toast("The router needs Doorman 4.3.0 or newer for this")
            return
        }
        val now = d.speed
        val items = mutableListOf<Pair<String, () -> Unit>>()
        if (now != null) {
            items += (if (now.on) "Turn off for now\nKeeps the numbers" else "Turn on again\n${text(now.copy(on = true))}") to
                { save(a, d, now.copy(on = !now.on), offloading) }
            items += "Remove limit" to { save(a, d, null, offloading) }
        }
        PICKS.forEach { n -> items += "$n Mbps\nDownload and upload" to { save(a, d, SpeedCap(n * 1000L, n * 1000L, true), offloading) } }
        items += "Own speeds…" to { own(a, d, offloading) }
        MaterialAlertDialogBuilder(a).setTitle("Speed limit for ${d.label}")
            .setTiles(items.map { it.first }.toTypedArray()) { _, i -> items[i].second() }
            .setNegativeButton("Cancel", null).show()
    }

    private fun own(a: MainActivity, d: Device, offloading: Boolean) {
        val number = TYPE_CLASS_NUMBER or TYPE_NUMBER_FLAG_DECIMAL
        val shown = { v: Long? -> if (v == null || v == 0L) "" else mbps(v) }
        a.formDialog("Speed limit for ${d.label}",
            listOf(Triple("Download in Mbps", shown(d.speed?.down), number), Triple("Upload in Mbps", shown(d.speed?.up), number)),
            message = "Its internet only: copying files between devices at home stays fast. Leave a field empty for no limit that way.") { (down, up) ->
            val dn = kbit(down); val u = kbit(up)
            if (dn == null || u == null) a.toast("Use a number from 0.064 to 10000")
            else if (dn == 0L && u == 0L) { if (d.speed != null) save(a, d, null, offloading) }
            else save(a, d, SpeedCap(dn, u, true), offloading)
        }
    }

    private fun save(a: MainActivity, d: Device, s: SpeedCap?, offloading: Boolean) {
        val done = if (s == null) "Speed limit removed" else if (s.on) "Speed limit set" else "Speed limit is off"
        a.act(done) {
            a.api.post("device_set", JSONObject().put("mac", d.mac).put("speed",
                s?.let { JSONObject().put("down", it.down).put("up", it.up).put("on", it.on) } ?: JSONObject.NULL))
            if (offloading && s?.on == true) a.runOnUiThread { askOffloading(a) }
        }
    }

    private fun askOffloading(a: MainActivity) = a.confirm("Turn flow offloading off?",
        "This router uses flow offloading: running connections skip the firewall, so the speed limit won't hold them back.\n\n" +
            "Without it the router's processor does more work. On a fast line the top speed can drop for everyone. " +
            "You can turn it on again in LuCI, under Network → Firewall.", "Turn off") {
        a.act("Flow offloading is off") { a.api.change("offload_off", JSONObject()) }
    }
}
