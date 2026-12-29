package com.msinfotech.doorman

import android.content.Context
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/**
 * What kind of device something is, for its icon: from the name someone gave
 * it, what it calls itself, what it asks the router for when it gets an
 * address (DHCP), and its maker. The rules are in assets/devtypes.tsv, and
 * nothing is looked up on the internet. What a person picked always counts.
 */
object DeviceTypes {
    enum class Kind(val id: String, val title: String, val icon: Int) {
        PHONE("phone", "Phone", R.drawable.ic_dev_phone), TABLET("tablet", "Tablet", R.drawable.ic_dev_tablet),
        LAPTOP("laptop", "Laptop", R.drawable.ic_dev_laptop), DESKTOP("desktop", "Computer", R.drawable.ic_dev_desktop),
        TV("tv", "TV", R.drawable.ic_dev_tv), SPEAKER("speaker", "Speaker", R.drawable.ic_dev_speaker),
        CAMERA("camera", "Camera", R.drawable.ic_dev_camera), PRINTER("printer", "Printer", R.drawable.ic_dev_printer),
        CONSOLE("console", "Game console", R.drawable.ic_game), WATCH("watch", "Watch", R.drawable.ic_dev_watch),
        IOT("iot", "Smart home device", R.drawable.ic_dev_chip), ROUTER("router", "Router or access point", R.drawable.ic_router),
        SERVER("server", "Server or storage", R.drawable.ic_m_dns), OTHER("other", "Something else", R.drawable.ic_dev_other),
    }

    /** [detail]: more than the kind, like "Android". [why]: what it was seen from. */
    class Guess(val kind: Kind, val detail: String, val why: String) {
        val text get() = kind.title + if (detail.isEmpty()) "" else " · $detail"
    }

    private class Rule(val points: Int, val where: String, val pattern: Regex, val kind: Kind, val detail: String)
    @Volatile private var rules: List<Rule>? = null
    private val known = java.util.concurrent.ConcurrentHashMap<String, Guess>()

    private fun rules(context: Context): List<Rule> = rules ?: synchronized(this) {
        rules ?: context.assets.open("devtypes.tsv").bufferedReader().useLines { lines ->
            lines.filter { !it.startsWith("#") }.map { it.split('\t') }.filter { it.size == 5 }
                .map { (p, where, pattern, kind, detail) -> Rule(p.toInt(), where, Regex(pattern), kindOf(kind) ?: Kind.OTHER, detail) }.toList()
        }.also { rules = it }
    }

    fun kindOf(id: String?) = Kind.entries.firstOrNull { it.id == id }

    fun of(context: Context, d: Device): Guess {
        val vendor = Vendors.of(context, d.mac).orEmpty()
        val key = listOf(d.kind, d.name, d.hostname, vendor, d.hints, d.said).joinToString("\u0001")
        return known.getOrPut(key) {
            if (known.size > 500) known.clear()
            guess(rules(context), d, vendor)
        }
    }

    private fun guess(rules: List<Rule>, d: Device, vendor: String): Guess {
        kindOf(d.kind)?.let { return Guess(it, "", "Picked by you") }
        val h = d.hints
        class Hit(val rule: Rule, val points: Int, val from: String)
        fun find(where: String, text: String?, from: String, more: Int = 0): Hit? {
            val t = text.orEmpty().trim().lowercase()
            if (t.isEmpty()) return null
            return rules.firstOrNull { it.where == where && it.pattern.containsMatchIn(t) }?.let { Hit(it, it.points + more, from) }
        }
        val hits = listOfNotNull(
            // The name someone gave it says more than anything else.
            find("name", d.name, "its name", 40), find("name", d.hostname.ifEmpty { h?.optString("host") }, "what it calls itself"),
            find("mud", h?.optString("mud"), "DHCP"), find("class", h?.optString("class"), "DHCP"), find("opts", h?.optString("opts"), "DHCP"),
            find("vendor", vendor, "its maker"),
            // One maker's TV boxes and routers: how it asks for an address tells them apart.
            if (vendor.isEmpty() || h == null) null else find("both", "$vendor ${h.optString("class")} ${h.optString("opts")}", "its maker and DHCP"),
        )
        val best = hits.maxByOrNull { it.points }
        // A TV that offers itself for casting is a TV, whoever made it. Only a name from a person says more.
        kindOf(d.said?.optString("kind"))?.let { k -> if (best == null || best.from != "its name") return Guess(k, "", "Seen from what it tells other devices") }
        if (best == null) return Guess(Kind.OTHER, "", "")
        val agree = hits.filter { it.rule.kind == best.rule.kind }
        // "Android" goes with a TV that runs it too, "iPhone or iPad" doesn't go with an iPad.
        val detail = best.rule.detail.ifEmpty { agree.firstOrNull { it.rule.detail.isNotEmpty() }?.rule?.detail.orEmpty() }
        return Guess(best.rule.kind, detail, "Seen from " + agree.map { it.from }.distinct().joinToString(" and "))
    }

    /** A device without any name is called after its kind, when that is known. */
    fun label(context: Context, d: Device): String {
        if (d.name.isNotEmpty() || d.hostname.isNotEmpty()) return d.label
        val g = of(context, d)
        return if (g.kind == Kind.OTHER) d.label else "Unnamed ${g.kind.title.let { if (it == "TV") it else it.lowercase() }}" + if (g.detail.isEmpty()) "" else " (${g.detail})"
    }

    fun pick(a: MainActivity, d: Device) {
        val kinds = Kind.entries
        val auto = of(a, d.copy(kind = null))
        MaterialAlertDialogBuilder(a).setTitle("What is ${d.label}?")
            .setTiles((listOf("Work it out\nNow: ${auto.text}" + if (auto.why.isEmpty()) "" else ". ${auto.why}") + kinds.map { it.title }).toTypedArray()) { _, i ->
                a.act("Saved") { a.api.post("device_set", JSONObject().put("mac", d.mac).put("kind", if (i == 0) JSONObject.NULL else kinds[i - 1].id)) }
            }.setNegativeButton("Cancel", null).show()
    }
}
