package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.timepicker.MaterialTimePicker
import com.google.android.material.timepicker.TimeFormat
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Game mode: gamers' traffic first, big downloads last. Shown on Home. */
object GameMode {
    fun card(a: MainActivity, root: LinearLayout, g: JSONObject?, ping: JSONObject?) {
        if (g == null || g.has("error")) return
        val on = g.optBoolean("on")
        val needs = g.optString("needs_sqm").takeIf { it.isNotEmpty() && it != "null" }
        val viewer = !a.can("internet")
        root.sectionTitle("Game mode")
        root.card(if (on) a.color(R.color.approved_bg) else null) {
            val count = g.optJSONArray("gamers")?.length() ?: 0
            when {
                needs == "install" -> {
                    row("Game mode needs SQM", "SQM (smart queue) lets the router decide what goes first. " +
                        "Install it once, then set your line speed.")
                    if (!viewer && a.can("software")) buttons("Install SQM" to { installSqm(a) })
                }
                needs == "setup" -> {
                    row("Set your line speed", "SQM needs to know your internet speed to keep games smooth.")
                    if (!viewer) buttons("Set speed" to { setupSqm(a) })
                }
                else -> {
                    switchRow("Game mode", if (on) "On: $count gaming device(s) go first, big downloads last"
                                           else "Off: all traffic treated the same", on) { v ->
                        if (viewer) { a.toast("Not allowed: ask the owner"); a.redraw(); return@switchRow }
                        if (v && count == 0) { a.toast("Pick your gaming devices first"); a.redraw(); pickGamers(a, g); return@switchRow }
                        a.toast(if (v) "Turning game mode on…" else "Turning game mode off…")
                        a.act(if (v) "Game mode on" else "Game mode off") { a.api.post("game_set", JSONObject().put("on", v)) }
                    }
                    if (!viewer) row("Gaming devices", if (count == 0) "None picked yet" else "$count picked · tap to change") { pickGamers(a, g) }
                    if (on && !g.optBoolean("download_priority")) note("Uploads are prioritised. For downloads too, install kmod-sched-ctinfo on the router.")
                }
            }
            val p = ping
            row("Ping now", if (p == null) "Tap to measure" else
                "%.0f ms · jitter %.1f ms · %d lost of 5".format(p.optDouble("ping_ms"), p.optDouble("jitter_ms"), p.optInt("lost")) +
                    if (on) " · updates live" else "") {
                a.toast("Measuring ping…")
                a.act { pingNow(a) }
            }
        }
    }

    private fun installSqm(a: MainActivity) {
        a.confirm("Install SQM?", "Installs sqm-scripts (and kmod-sched-ctinfo, so downloads get priority too) on the router. " +
            "Nothing changes until you turn game mode on.", "Install") {
            PkgJob.run(a, "pkg_install", listOf("sqm-scripts", "kmod-sched-ctinfo", "luci-app-sqm"), "Installing SQM", "SQM installed")
        }
    }

    private fun setupSqm(a: MainActivity) {
        a.formDialog("Your internet speed (Mbit/s)", listOf(
            Triple("Download", "", NUMBER), Triple("Upload", "", NUMBER)),
            message = "Use what a speed test shows (fast.com, or Router → Diagnostics → Speed test). " +
                "Doorman sets SQM to 90% of it, so the router controls the queue instead of the modem.") { (d, u) ->
            val dn = d.toDoubleOrNull(); val up = u.toDoubleOrNull()
            if (dn == null || up == null || dn <= 0 || up <= 0) { a.toast("Enter both speeds"); return@formDialog }
            // This also turns plain SQM on, which already cuts lag for everyone.
            a.act("SQM on at 90% of your speed") { a.api.change("sqm_set", JSONObject().put("download", (dn * 900).toLong())
                .put("upload", (up * 900).toLong())) }
        }
    }

    var lastPing: JSONObject? = null

    suspend fun pingNow(a: MainActivity) {
        lastPing = a.api.get("game_ping")
    }

    private fun pickGamers(a: MainActivity, g: JSONObject) {
        a.act {
            val devs = a.api.list().devices.filter { it.state == "approved" }
            val current = g.optJSONArray("gamers")?.strings().orEmpty().toSet()
            val checked = devs.map { it.mac in current }.toBooleanArray()
            a.runOnUiThread {
                MaterialAlertDialogBuilder(a).setTitle("Gaming devices")
                    .setMultiChoiceItems(devs.map { it.label }.toTypedArray(), checked) { _, i, v -> checked[i] = v }
                    .setPositiveButton("Save") { _, _ ->
                        val macs = JSONArray(devs.filterIndexed { i, _ -> checked[i] }.map { it.mac })
                        a.act("Saved") { a.api.post("game_gamers", JSONObject().put("macs", macs)) }
                    }.setNegativeButton("Cancel", null).show()
            }
        }
    }
}

/** WiFi doctor: how well each device hears the router, and the quietest channel. */
object WifiDoctor {
    fun open(a: MainActivity) {
        a.act {
            val list = a.api.get("wifi_clients").optJSONArray("clients")?.objects().orEmpty()
            a.runOnUiThread { showClients(a, list) }
        }
    }

    private fun showClients(a: MainActivity, list: List<JSONObject>) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        val dot = mapOf("great" to "🟢", "good" to "🟢", "weak" to "🟡", "bad" to "🔴")
        if (list.isEmpty()) box.note("No WiFi devices connected.")
        val weak = list.count { it.optString("rating") in listOf("weak", "bad") }
        if (weak > 0) box.note("$weak device(s) have a weak signal. Move them or the router closer, " +
            "use 5 GHz for nearby devices, or add an extender/mesh point. Thick walls and metal block WiFi.")
        list.forEach { c ->
            val band = if (c.optString("band") == "5g") "5 GHz" else "2.4 GHz"
            box.row("${dot[c.optString("rating")] ?: "•"} ${c.optString("name").ifEmpty { c.optString("mac") }}",
                "${c.optInt("signal")} dBm · ${c.optString("rating")} · $band ch ${c.optInt("channel")}\n" +
                "↓ %.0f Mbps link · ↑ %.0f Mbps link · connected %s".format(
                    c.optDouble("tx_mbps"), c.optDouble("rx_mbps"), formatDuration(c.optLong("connected_s"))))
        }
        MaterialAlertDialogBuilder(a).setTitle("WiFi doctor")
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Find best channel") { _, _ -> scan(a) }
            .setNegativeButton("Close", null).show()
    }

    fun scan(a: MainActivity) {
        a.confirm("Scan nearby WiFi?", "The router listens to the networks around it for a few seconds. " +
            "WiFi can pause briefly while it scans.", "Scan") {
            a.toast("Scanning…")
            a.act {
                val r = a.api.post("wifi_scan").optJSONArray("radios")?.objects().orEmpty()
                a.runOnUiThread { showScan(a, r) }
            }
        }
    }

    private fun showScan(a: MainActivity, radios: List<JSONObject>) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        radios.forEach { r ->
            val band = if (r.optString("band") == "5g") "5 GHz" else "2.4 GHz"
            val cur = r.optInt("current"); val best = r.optInt("best")
            box.sectionTitle("$band · ${r.optString("ssid")}")
            box.card {
                row(if (r.optBoolean("better")) "Channel $best is quieter" else "Your channel is fine",
                    "Now on channel $cur · ${r.optInt("neighbours")} networks nearby")
                val chans = r.optJSONArray("channels")?.objects().orEmpty()
                val top = chans.maxOfOrNull { it.optDouble("score") }?.takeIf { it > 0 } ?: 1.0
                mono(chans.joinToString("\n") { c ->
                    val ch = c.optInt("channel")
                    val bars = if (c.optDouble("score") <= 0) 0 else maxOf(1, (c.optDouble("score") / top * 10).toInt())
                    "ch %-4d %-10s %d nearby%s".format(ch, "▇".repeat(bars).ifEmpty { "·" },
                        c.optInt("networks"), if (ch == cur) "  ← now" else if (ch == best) "  ← best" else "")
                })
                if (r.optBoolean("better") && a.can("wifi")) buttons("Switch to channel $best" to {
                    a.confirm("Switch to channel $best?", "WiFi on $band drops for a few seconds while it moves. " +
                        (if (r.optString("band") == "5g") "Extenders and mesh points on this band reconnect by themselves." else ""), "Switch") {
                        a.act("Moved to channel $best") { a.api.change("radio_set", JSONObject().put("id", r.optString("radio")).put("channel", "$best")) }
                    }
                })
            }
        }
        box.note("Lower bars = less interference. Only channels your router may use (no radar/DFS channels) are compared.")
        MaterialAlertDialogBuilder(a).setTitle("Best channel")
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Close", null).show()
    }
}

/** Scheduled actions: a weekly reboot, guest WiFi off at night, a weekly lag test… */
object Schedules {
    private val DAYS = arrayOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

    fun open(a: MainActivity) {
        a.act {
            val r = a.api.get("schedules")
            a.runOnUiThread { show(a, r) }
        }
    }

    private fun days(s: JSONObject): String {
        val date = s.optString("date"); if (date.isEmpty()) return days(s.optString("days"))
        val day = try { java.time.LocalDate.parse(date).format(java.time.format.DateTimeFormatter.ofPattern("EEE d MMM yyyy")) } catch (e: java.time.DateTimeException) { date }
        return if (s.optBoolean("missed")) "$day: missed, the router was off then" else "Once, on $day"
    }

    private fun days(s: String) = if (s.length == 7) "Every day" else s.map { DAYS[it - '1'] }.joinToString(", ")

    private fun show(a: MainActivity, r: JSONObject) {
        val list = r.optJSONArray("schedules")?.objects().orEmpty()
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        lateinit var dialog: androidx.appcompat.app.AlertDialog
        if (list.isEmpty()) box.note("Nothing scheduled. Ideas: restart the router every Monday at 4:00, reconnect the internet at night, " +
            "guest WiFi off at 23:00, a lag test every Sunday night.")
        list.forEach { s ->
            val id = s.optString("id")
            val sw = box.switchRow("${s.optString("time")}  ${s.optString("title")}", days(s), s.optBoolean("enabled")) { on ->
                a.act(if (on) "Schedule on" else "Schedule off") { a.api.post("schedule_set", JSONObject().put("id", id).put("enabled", on)) }
            }
            sw.isEnabled = a.can("system")
            (sw.parent as View).setOnClickListener {
                if (!a.can("system")) return@setOnClickListener
                a.confirm("Remove this schedule?", "${s.optString("time")} ${s.optString("title")}, ${days(s)}.", "Remove") {
                    dialog.dismiss()
                    a.act("Removed") { a.api.post("schedule_del", JSONObject().put("id", id)) }
                }
            }
        }
        if (list.isNotEmpty() && a.can("system")) box.note("Tap a schedule to remove it. ")
        box.note("Runs on the router, so it works even when your phone is off. Times are the router's clock.")
        dialog = MaterialAlertDialogBuilder(a).setTitle("Schedules")
            .setView(ScrollView(a).apply { addView(box) })
            .apply { if (a.can("system")) setPositiveButton("Add") { _, _ -> add(a, r.optJSONObject("actions") ?: JSONObject(), r.optBoolean("once")) } }
            .setNegativeButton("Close", null).show()
    }

    /** [once]: the router can run one on a date (4.13.0). */
    private fun add(a: MainActivity, actions: JSONObject, once: Boolean) {
        val keys = actions.keys().asSequence().toList()
        MaterialAlertDialogBuilder(a).setTitle("What should happen?")
            .setTiles(keys.map { actions.optString(it) }.toTypedArray()) { _, i ->
                if (!once) time(a, keys[i])
                else MaterialAlertDialogBuilder(a).setTitle("How often?")
                    .setTiles(arrayOf("Every week\nOn the days you pick", "Once\nOn a day you pick")) { _, o -> if (o == 0) time(a, keys[i]) else day(a, keys[i]) }
                    .setNegativeButton("Cancel", null).show()
            }
            .setNegativeButton("Cancel", null).show()
    }

    private fun day(a: MainActivity, action: String) {
        val from = com.google.android.material.datepicker.CalendarConstraints.Builder()
            // A day early: the router's clock can be behind the phone's.
            .setValidator(com.google.android.material.datepicker.DateValidatorPointForward.from(System.currentTimeMillis() - 2 * 86_400_000L)).build()
        com.google.android.material.datepicker.MaterialDatePicker.Builder.datePicker().setTitleText("On which day?")
            .setCalendarConstraints(from).setSelection(java.time.LocalDate.now().plusDays(1).toEpochDay() * 86_400_000L).build().apply {
                addOnPositiveButtonClickListener { ms -> time(a, action, java.time.LocalDate.ofEpochDay(ms / 86_400_000L).toString()) }
                show(a.supportFragmentManager, "sched_day")
            }
    }

    /** Asks when to do [action], and saves it. [date]: once on that day, instead of every week. */
    fun time(a: MainActivity, action: String, date: String? = null) {
        MaterialTimePicker.Builder().setTimeFormat(TimeFormat.CLOCK_24H).setHour(4).setMinute(0)
            .setTitleText("At what time?").build().apply {
                addOnPositiveButtonClickListener {
                    val time = "%02d:%02d".format(hour, minute)
                    if (date != null) { save(a, action, JSONObject().put("time", time).put("date", date)); return@addOnPositiveButtonClickListener }
                    val checked = BooleanArray(7) { true }
                    MaterialAlertDialogBuilder(a).setTitle("On these days")
                        .setMultiChoiceItems(DAYS, checked) { _, d, on -> checked[d] = on }
                        .setPositiveButton("Save") { _, _ ->
                            val ds = (1..7).filter { checked[it - 1] }.joinToString("")
                            save(a, action, JSONObject().put("time", time).put("days", ds.ifEmpty { "1234567" }))
                        }.setNegativeButton("Cancel", null).show()
                }
                show(a.supportFragmentManager, "sched")
            }
    }

    private fun save(a: MainActivity, action: String, body: JSONObject) {
        val save = { a.act("Scheduled") { a.api.post("schedule_add", body.put("action", action)) } }
        if (action == "wifi_off") a.confirm("Turn all WiFi off?",
            "Every WiFi device disconnects, including extenders and mesh points that connect over WiFi. " +
            "Add a \"Turn WiFi on\" schedule too, or WiFi stays off until the router restarts.", "Schedule") { save() }
        else save()
    }
}

/** Monthly data limit for one device. */
object DataLimit {
    fun edit(a: MainActivity, d: Device, used: Long?) {
        val cur = d.limitMb
        val actions = arrayOf("Alert me at 80% and 100%", "Alert, and pause its internet at 100%")
        var pick = if (d.limitAction == "pause") 1 else 0
        a.formDialog("Monthly data limit for ${d.label}",
            listOf(Triple("Limit in GB", if (cur > 0) trimGb(cur) else "", NUMBER or android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL)),
            ok = "Next",
            message = (if (used != null) "Used this month: ${formatBytes(used)}.\n" else "") +
                "Counts from the start of each month. Leave empty to remove the limit.") { (gb) ->
            val g = gb.replace(',', '.').toDoubleOrNull()
            if (g == null || g <= 0) {
                if (cur > 0) a.act("Limit removed") { a.api.post("device_set", JSONObject().put("mac", d.mac).put("limit", JSONObject.NULL)) }
                return@formDialog
            }
            MaterialAlertDialogBuilder(a).setTitle("When it's reached")
                .setSingleChoiceItems(actions, pick) { _, i -> pick = i }
                .setPositiveButton("Save") { _, _ ->
                    val mb = (g * 1024).toLong().coerceAtLeast(1)
                    a.act("Limit set") { a.api.post("device_set", JSONObject().put("mac", d.mac)
                        .put("limit", JSONObject().put("mb", mb).put("action", if (pick == 1) "pause" else "alert"))) }
                }.setNegativeButton("Cancel", null).show()
        }
    }

    /** Daily limit: in MB or GB a day, reset at midnight. */
    fun editDaily(a: MainActivity, d: Device) {
        val actions = arrayOf("Alert me at 80% and 100%", "Alert, and pause its internet until midnight")
        var pick = if (d.dayAction == "pause") 1 else 0
        a.act {
            val today = try { a.api.get("today").optJSONObject("devices")?.optLong(d.mac) } catch (e: Exception) { null }
            a.runOnUiThread {
                a.formDialog("Daily data limit for ${d.label}",
                    listOf(Triple("Limit per day in MB (1024 = 1 GB)", if (d.dayMb > 0) "${d.dayMb}" else "", NUMBER)),
                    ok = "Next",
                    message = (if (today != null) "Used today: ${formatBytes(today)}.\n" else "") +
                        "Starts again every midnight. Leave empty to remove the limit.") { (mbText) ->
                    val mb = mbText.toLongOrNull()
                    if (mb == null || mb <= 0) {
                        if (d.dayMb > 0) a.act("Daily limit removed") { a.api.post("device_set", JSONObject().put("mac", d.mac).put("day_limit", JSONObject.NULL)) }
                        return@formDialog
                    }
                    MaterialAlertDialogBuilder(a).setTitle("When it's reached")
                        .setSingleChoiceItems(actions, pick) { _, i -> pick = i }
                        .setPositiveButton("Save") { _, _ ->
                            a.act("Daily limit set") { a.api.post("device_set", JSONObject().put("mac", d.mac)
                                .put("day_limit", JSONObject().put("mb", mb).put("action", if (pick == 1) "pause" else "alert"))) }
                        }.setNegativeButton("Cancel", null).show()
                }
            }
        }
    }

    fun mbText(mb: Long): String = if (mb >= 1024) "${trimGb(mb)} GB" else "$mb MB"

    fun trimGb(mb: Long): String = (mb / 1024.0).let { if (it == Math.floor(it)) "${it.toLong()}" else "%.1f".format(it) }
}

/** Lag test history: one bar per test, height = extra delay under load; colour = grade. */
@SuppressLint("ViewConstructor")
class BloatHistoryGraph(context: Context, private val tests: List<JSONObject>) : View(context) {
    private val paints = mapOf(
        "good" to Paint().apply { color = context.color(R.color.approved) },
        "mid" to Paint().apply { color = context.color(R.color.waiting) },
        "bad" to Paint().apply { color = context.color(R.color.blocked) },
    )

    override fun onDraw(canvas: Canvas) {
        if (tests.isEmpty()) return
        val n = maxOf(tests.size, 12)
        val w = width.toFloat() / n
        val h = height.toFloat()
        tests.forEachIndexed { i, t ->
            val idle = t.optDouble("idle_ms", 0.0)
            val extra = maxOf(t.optDouble("down_ms", idle), t.optDouble("up_ms", idle)) - idle
            val frac = (0.12 + 0.88 * minOf(extra, 200.0) / 200.0).toFloat()
            val p = when (t.optString("grade")) { "A+", "A" -> "good"; "B", "C" -> "mid"; else -> "bad" }
            val x = i * w
            canvas.drawRect(x, h - h * frac, x + w * 0.8f, h, paints.getValue(p))
        }
    }

    companion object {
        fun summary(tests: List<JSONObject>): String {
            if (tests.isEmpty()) return "No tests yet"
            val fmt = SimpleDateFormat("d MMM", Locale.getDefault())
            return "${tests.size} tests since ${fmt.format(Date(tests.first().optLong("time") * 1000))} · " +
                "last ${tests.last().optString("grade")}"
        }
    }
}

fun JSONArray.strings(): List<String> = (0 until length()).map { optString(it) }

/** Runs a package job on the router (install or update, one or several packages) and shows its progress. */
object PkgJob {
    /** Start a package job (outside the Store) and show its progress in a small dialog. */
    fun run(a: MainActivity, action: String, names: List<String>, title: String, done: String, extra: JSONObject? = null, onOk: () -> Unit = {}) {
        a.lifecycleScope.launch {
            try {
                val body = JSONObject().put("name", names.joinToString(" "))
                extra?.keys()?.forEach { body.put(it, extra.get(it)) }
                a.api.post(action, body)
            } catch (e: Exception) { a.toast(e.message?.take(160) ?: "failed"); return@launch }
            PkgQueue.watch(a, started = true)
            kotlinx.coroutines.delay(700)
            if (PkgQueue.job?.has("items") == false) { watchLegacy(a, title, done); return@launch }
            val head = android.widget.TextView(a).apply { setPadding(a.dp(20), a.dp(8), a.dp(20), 0) }
            val bar = com.google.android.material.progressindicator.LinearProgressIndicator(a).apply {
                trackCornerRadius = a.dp(3); setPadding(a.dp(20), a.dp(10), a.dp(20), a.dp(8))
            }
            val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; addView(head); addView(bar) }
            val dlg = MaterialAlertDialogBuilder(a).setTitle(title).setView(box)
                .setPositiveButton("Hide", null).show()
            fun show(j: JSONObject) {
                dlg.setTitle(PkgQueue.title(j))
                val items = j.optJSONArray("items")?.objects().orEmpty()
                val cur = items.firstOrNull { it.optString("state") == "running" }
                head.text = cur?.let { PkgQueue.statusText(it) } ?: "Starting…"
                val pct = if (items.size > 1) j.optInt("percent") else cur?.let { PkgQueue.percent(it) }
                if ((pct == null) != bar.isIndeterminate) { bar.visibility = View.INVISIBLE; bar.isIndeterminate = pct == null; bar.visibility = View.VISIBLE }
                if (pct != null) bar.setProgressCompat(pct, true)
            }
            val onUpdate: (JSONObject) -> Unit = { show(it) }
            lateinit var onDone: (JSONObject) -> Unit
            onDone = { j ->
                PkgQueue.listeners -= onUpdate; PkgQueue.finishedListeners -= onDone
                val ok = j.optString("state") == "done"
                if (dlg.isShowing) dlg.dismiss()
                if (ok) onOk()
                a.toast(if (ok) done else "Didn't work: open Store for details")
                StorePage.Cache.clear(a)
                a.current?.force = true
                a.refresh()
            }
            PkgQueue.listeners += onUpdate
            PkgQueue.finishedListeners += onDone
            dlg.setOnDismissListener { PkgQueue.listeners -= onUpdate }
            PkgQueue.job?.let { if (it.optString("state") == "running") show(it) else onDone(it) }
        }
    }

    /** Routers before 2.9.6 have no queue: show the raw output until the job ends. */
    fun watchLegacy(a: MainActivity, title: String, done: String = "Done") {
        a.lifecycleScope.launch {
            val out = android.widget.TextView(a).apply {
                typeface = android.graphics.Typeface.MONOSPACE; textSize = 11f
                setPadding(a.dp(20), a.dp(8), a.dp(20), 0); text = "Starting…"
            }
            val bar = com.google.android.material.progressindicator.LinearProgressIndicator(a).apply {
                isIndeterminate = true; setPadding(a.dp(20), a.dp(8), a.dp(20), 0)
            }
            val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; addView(bar); addView(out) }
            val dlg = MaterialAlertDialogBuilder(a).setTitle(title)
                .setView(ScrollView(a).apply { addView(box) })
                .setCancelable(false).setPositiveButton("Hide", null).show()
            while (true) {
                val j = try { a.api.get("pkg_job") } catch (e: Exception) { kotlinx.coroutines.delay(2000); continue }
                out.text = j.optString("output").trim().ifEmpty { "Working…" }.takeLast(2500)
                if (j.optString("state") == "running") { kotlinx.coroutines.delay(1500); continue }
                bar.visibility = View.GONE
                val ok = j.optString("state") == "done"
                dlg.setTitle(if (ok) "Done" else "Didn't work")
                a.toast(if (ok) done else "Failed: see the output")
                StorePage.Cache.clear(a)
                a.current?.force = true
                a.refresh()
                break
            }
        }
    }
}
