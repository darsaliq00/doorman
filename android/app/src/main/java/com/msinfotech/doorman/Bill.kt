package com.msinfotech.doorman

import android.content.Intent
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject

/** Router → Split the internet bill: who pays how much, by the data each person's devices used (router: bill.uc). */
class BillPage(a: MainActivity) : SubPage(a) {
    override val title = "Split the internet bill"
    private var data: JSONObject? = null
    private var before = false

    override suspend fun load() { data = a.api.get("bill", if (before) "back=1" else ""); a.devicesPage?.let { if (it.known.isEmpty()) it.load() } }

    private fun people() = data?.optJSONArray("people")?.objects().orEmpty()

    /** 4990 → "₹49.90", or "49.90 kr" for a currency that is a word. */
    private fun money(cents: Long): String {
        val n = String.format(java.util.Locale.getDefault(), "%d.%02d", cents / 100, cents % 100); val c = data?.optString("currency").orEmpty()
        return if (c.isEmpty()) n else if (c.length == 1) c + n else "$n $c"
    }

    private fun day(s: String) = try {
        java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM).format(java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).parse(s)!!)
    } catch (e: Exception) { s }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("people")) { root.card { row("Update the router for this", NEEDS_4120) }; return }
        val may = a.can("system"); val all = people(); val used = all.sumOf { it.optLong("used") }; val sum = d.optLong("cents")
        if (!d.optBoolean("available")) {
            root.card { row("Data isn't counted yet", if (d.optBoolean("small")) "This router has too little memory for it (small-router mode)." else "Tap the data tile on Home to install nlbwmon, which counts it.") }
            return
        }
        if (all.isEmpty()) root.card {
            note("For flatmates and big families: say who has which devices, and see what everyone's part of the internet bill is. One part can be the same for all, the rest goes by data.").setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(12))
            if (may) buttons("Add the first person" to { person(null) })
        } else {
            root.card {
                toggle("This month", "Last month", before) { before = it; a.act { load(); a.runOnUiThread { a.redraw() } } }
                note("${day(d.optString("from"))} to ${day(d.optString("to"))}" + if (before) "" else ", so far")
                all.forEachIndexed { i, p ->
                    val u = p.optLong("used")
                    row(p.optString("name"), listOfNotNull(formatBytes(u), if (used > 0) "${u * 100 / used}%" else null, p.optJSONArray("macs")?.length().let { n -> if (n == 1) "1 device" else "${n ?: 0} devices" }).joinToString(" · "),
                        trailing = if (sum > 0) money(p.optLong("cents")) else null, icon = R.drawable.ic_m_group, onClick = if (may) ({ person(i) }) else null)
                }
                if (sum > 0) buttons("Share" to { share() })
            }
            val since = d.optString("since"); if (!d.isNull("since") && since > d.optString("from")) root.note("Data is counted since ${day(since)} only, so this month isn't complete.")
        }
        val others = d.optJSONArray("others")?.objects().orEmpty()
        if (all.isNotEmpty() && others.isNotEmpty()) {
            root.sectionTitle("Nobody's devices")
            root.card { others.take(12).forEach { o -> row(o.optString("name"), formatBytes(o.optLong("used")), icon = R.drawable.ic_m_devices, onClick = if (may) ({ give(o) }) else null) } }
            root.note("What they used counts for nobody. Tap one to give it to a person.")
        }
        if (may && all.isNotEmpty()) {
            root.sectionTitle("The bill")
            root.card {
                row("Amount per month", if (sum > 0) money(sum) else "Not set yet", icon = R.drawable.ic_m_edit) { amount() }
                row("Same for everyone", "${d.optInt("same")}% in equal parts, ${100 - d.optInt("same")}% by data", icon = R.drawable.ic_m_group) { same() }
                row("Month starts on day", "${d.optInt("day")}", icon = R.drawable.ic_m_event) { start() }
                buttons("Add person" to { person(null) }, outlined = true)
            }
        }
    }

    private fun save(set: JSONObject, done: String = "Saved") = a.act(done) { a.api.post("bill_set", JSONObject().put("set", set)) }
    private fun savePeople(l: List<JSONObject>, done: String = "Saved") = save(JSONObject().put("people", JSONArray(l.map { JSONObject().put("name", it.optString("name")).put("macs", it.optJSONArray("macs") ?: JSONArray()) })), done)

    private fun amount() {
        val d = data ?: return; val c = d.optLong("cents")
        val own = d.optString("currency").ifEmpty { try { java.util.Currency.getInstance(java.util.Locale.getDefault()).symbol } catch (e: Exception) { "" } }
        a.formDialog("The internet bill", listOf(Triple("Amount per month", if (c > 0) "${c / 100}.${"%02d".format(c % 100)}" else "", TEXT), Triple("Currency", own, TEXT))) { (n, cur) ->
            save(JSONObject().put("amount", n.trim()).put("currency", cur.trim()))
        }
    }

    private fun same() {
        val steps = listOf(0, 25, 50, 75, 100)
        MaterialAlertDialogBuilder(a).setTitle("How much is the same for everyone?").setTiles(arrayOf("Nothing\nAll of it by data", "25%", "50%", "75%", "All of it\nEveryone pays the same")) { _, i -> save(JSONObject().put("same", steps[i])) }
            .setNegativeButton("Cancel", null).show()
    }

    private fun start() = a.formDialog("On which day does a month start?", listOf(Triple("Day, 1 to 28", "${data?.optInt("day") ?: 1}", NUMBER))) { (n) -> save(JSONObject().put("day", n.trim())) }

    /** A new person ([i] null), or change one. */
    private fun person(i: Int?) {
        val all = people()
        if (i == null) { a.formDialog("Add person", listOf(Triple("Name", "", TEXT)), ok = "Next") { (n) -> if (n.isBlank()) a.toast("Give a name") else devices(n.trim(), emptyList()) { macs -> savePeople(all.map { without(it, macs) } + JSONObject().put("name", n.trim()).put("macs", JSONArray(macs)), "Added") } }; return }
        val p = all[i]; val name = p.optString("name")
        MaterialAlertDialogBuilder(a).setTitle(name).setTiles(arrayOf("Devices", "Rename", "Remove")) { _, w ->
            when (w) {
                0 -> devices(name, p.optJSONArray("macs")?.strings().orEmpty()) { macs -> savePeople(all.mapIndexed { n, o -> if (n == i) JSONObject().put("name", name).put("macs", JSONArray(macs)) else without(o, macs) }) }
                1 -> a.formDialog("Rename", listOf(Triple("Name", name, TEXT))) { (n) -> savePeople(all.mapIndexed { x, o -> if (x == i) JSONObject().put("name", n.trim()).put("macs", o.optJSONArray("macs")) else o }) }
                else -> a.confirm("Remove $name?", "The bill is shared by the others then.", "Remove") { savePeople(all.filterIndexed { n, _ -> n != i }, "Removed") }
            }
        }.setNegativeButton("Close", null).show()
    }

    /** A device moves to the person it was given to last. */
    private fun without(o: JSONObject, macs: List<String>) = JSONObject().put("name", o.optString("name")).put("macs", JSONArray(o.optJSONArray("macs")?.strings().orEmpty().filter { it !in macs }))

    private fun devices(name: String, now: List<String>, done: (List<String>) -> Unit) {
        val list = a.devicesPage?.known.orEmpty().filter { it.state == "approved" || it.mac in now }.sortedWith(compareBy({ it.mac !in now }, { it.label.lowercase() }))
        if (list.isEmpty()) { a.toast("No devices yet"); return }
        val whose = people().flatMap { p -> p.optJSONArray("macs")?.strings().orEmpty().map { it to p.optString("name") } }.toMap(); val picked = now.toMutableSet()
        MaterialAlertDialogBuilder(a).setTitle("Which devices are ${name}'s?")
            .setMultiChoiceItems(list.map { it.label + (whose[it.mac]?.takeIf { w -> w != name }?.let { w -> " ($w)" } ?: "") }.toTypedArray(), list.map { it.mac in picked }.toBooleanArray()) { _, i, v -> if (v) picked += list[i].mac else picked -= list[i].mac }
            .setPositiveButton("Save") { _, _ -> done(picked.toList()) }.setNegativeButton("Cancel", null).show()
    }

    private fun give(o: JSONObject) {
        val all = people(); val mac = o.optString("mac")
        MaterialAlertDialogBuilder(a).setTitle("Whose is ${o.optString("name")}?").setTiles(all.map { it.optString("name") }.toTypedArray()) { _, i ->
            savePeople(all.mapIndexed { n, p -> if (n == i) JSONObject().put("name", p.optString("name")).put("macs", JSONArray(p.optJSONArray("macs")?.strings().orEmpty() + mac)) else p })
        }.setNegativeButton("Cancel", null).show()
    }

    private fun share() {
        val d = data ?: return
        val text = "Internet, ${day(d.optString("from"))} to ${day(d.optString("to"))}: ${money(d.optLong("cents"))}\n" +
            people().joinToString("\n") { "${it.optString("name")}: ${money(it.optLong("cents"))} (${formatBytes(it.optLong("used"))})" } +
            "\n${d.optInt("same")}% in equal parts, the rest by data." + if (before) "" else " The month isn't over yet."
        a.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), "Share"))
    }
}
