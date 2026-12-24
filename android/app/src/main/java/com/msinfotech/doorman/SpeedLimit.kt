package com.msinfotech.doorman

import android.text.InputType.TYPE_CLASS_NUMBER
import android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/** Internet speed limit for one device, or shared by a family profile (router: slow.uc). */
object SpeedLimit {
    private val PICKS = listOf(1, 2, 5, 10)

    /** "↓ 5 ↑ 2 Mbps", "5 Mbps" both ways, "↓ 5 Mbps" one way, and when it counts. */
    fun text(s: SpeedCap): String = numbers(s) + (s.schedule?.let { ", ${it.from} to ${it.to}" + if (it.days.length == 7) "" else " " + Family.days(it.days) } ?: "") +
        when { !s.on -> " (off)"; s.until > 0 -> " until ${OutagesPage.hm(s.until)}"; else -> "" }

    private fun numbers(s: SpeedCap): String = when {
        s.down == s.up -> mbps(s.down) + " Mbps"
        s.up == 0L -> "↓ ${mbps(s.down)} Mbps"
        s.down == 0L -> "↑ ${mbps(s.up)} Mbps"
        else -> "↓ ${mbps(s.down)} ↑ ${mbps(s.up)} Mbps"
    }

    private fun mbps(kbit: Long): String =
        java.math.BigDecimal(kbit).movePointLeft(3).stripTrailingZeros().toPlainString()

    /** Mbps as typed, in kbit/s; 0 when empty, null when it's no usable number. */
    private fun kbit(text: String): Long? {
        if (text.isBlank()) return 0
        val v = text.trim().replace(',', '.').toDoubleOrNull() ?: return null
        return (v * 1000).toLong().takeIf { it in 64..10_000_000 }
    }

    fun edit(a: MainActivity, d: Device, offloading: Boolean) {
        if (!d.canLimitSpeed) a.toast("The router needs Doorman 4.3.0 or newer for this")
        else edit(a, d.label, d.speed, offloading) { s -> a.api.post("device_set", JSONObject().put("mac", d.mac).put("speed", s)) }
    }

    /** [post] sends the limit (or null) to the router. */
    fun edit(a: MainActivity, who: String, now: SpeedCap?, offloading: Boolean, shared: Boolean = false, post: suspend (Any) -> Unit) {
        fun save(s: SpeedCap?, minutes: Int = 0) =
            a.act(if (s == null) "Speed limit removed" else if (s.on) "Speed limit set" else "Speed limit is off") {
                post(s?.let {
                    JSONObject().put("down", it.down).put("up", it.up).put("on", it.on).put("minutes", minutes)
                        .put("schedule", it.schedule?.let { t -> Family.json(t) } ?: JSONObject.NULL)
                } ?: JSONObject.NULL)
                if (offloading && s?.on == true) a.runOnUiThread { askOffloading(a) }
            }

        fun askWhen(s: SpeedCap) {
            val always = s.copy(on = true, schedule = null)
            MaterialAlertDialogBuilder(a).setTitle("${numbers(s)}: when?")
                .setTiles(arrayOf("Always", "For 1 hour\nThen full speed again", "For 3 hours\nThen full speed again",
                    "At set times\nFor example every evening")) { _, i ->
                    when (i) {
                        0 -> save(always)
                        1 -> save(always, 60)
                        2 -> save(always, 180)
                        else -> Family.pickTimes(a, "Slow from", "Full speed from", now?.schedule ?: Schedule("20:00", "23:00", "1234567")) { t ->
                            if (t.from == t.to) a.toast("The two times are the same") else save(always.copy(schedule = t))
                        }
                    }
                }.setNegativeButton("Cancel", null).show()
        }

        fun own() {
            val number = TYPE_CLASS_NUMBER or TYPE_NUMBER_FLAG_DECIMAL
            val shown = { v: Long? -> if (v == null || v == 0L) "" else mbps(v) }
            a.formDialog("Speed limit for $who",
                listOf(Triple("Download in Mbps", shown(now?.down), number), Triple("Upload in Mbps", shown(now?.up), number)), ok = "Next",
                message = "Internet only: copying files between devices at home stays fast. Leave a field empty for no limit that way.") { (down, up) ->
                val dn = kbit(down); val u = kbit(up)
                if (dn == null || u == null) a.toast("Use a number from 0.064 to 10000")
                else if (dn == 0L && u == 0L) { if (now != null) save(null) }
                else askWhen(SpeedCap(dn, u, true))
            }
        }

        val items = mutableListOf<Pair<String, () -> Unit>>()
        if (now != null) {
            if (now.on) items += "Turn off for now\nKeeps the numbers" to { save(now.copy(on = false)) }
            else items += "Turn on again\n${text(now.copy(on = true))}" to { save(now.copy(on = true)) }
            items += "Remove limit" to { save(null) }
            items += "Change when it counts\n${if (now.schedule != null) "At set times now" else if (now.until > 0) "Until ${OutagesPage.hm(now.until)} now" else "Always now"}" to { askWhen(now) }
        }
        PICKS.forEach { n -> items += "$n Mbps\n${if (shared) "For all its devices together" else "Download and upload"}" to { askWhen(SpeedCap(n * 1000L, n * 1000L, true)) } }
        items += "Own speeds…" to { own() }
        MaterialAlertDialogBuilder(a).setTitle("Speed limit for $who")
            .setTiles(items.map { it.first }.toTypedArray()) { _, i -> items[i].second() }
            .setNegativeButton("Cancel", null).show()
    }

    private fun askOffloading(a: MainActivity) = a.confirm("Turn flow offloading off?",
        "This router uses flow offloading: running connections skip the firewall, so the speed limit won't hold them back.\n\n" +
            "Without it the router's processor does more work. On a fast line the top speed can drop for everyone. " +
            "You can turn it on again in LuCI, under Network → Firewall.", "Turn off") {
        a.act("Flow offloading is off") { a.api.change("offload_off", JSONObject()) }
    }
}
