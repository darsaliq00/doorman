package com.msinfotech.doorman

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.widget.RemoteViews
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private fun json(vararg p: Pair<String, Any?>) = JSONObject().apply { p.forEach { (k, v) -> put(k, v) } }
private fun JSONObject.list(k: String) = optJSONArray(k)?.objects().orEmpty()

/** How many rows of [each] dp fit under a first line, at least one. */
private fun Pen.rows(each: Int, under: Int = 58) = if (height == 0) 2 else ((height - under) / each).coerceAtLeast(1)

/** Who's home: the devices with "Home or away alerts" on, or else the phones. One person per family profile. */
class PeopleWidget : DoormanWidget() {
    override val kind = "people"
    override val live = true

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val snap = api.list()
        val known = snap.devices.filter { it.state == "approved" }
        val told = known.filter { it.presence == true }
        val some = told.ifEmpty { known.filter { DeviceTypes.of(c, it).kind == DeviceTypes.Kind.PHONE } }
        val news = api.events(0).optJSONArray("events")?.objects().orEmpty().filter { it.optString("kind") in listOf("came_home", "left_home") }
            .associateBy { it.optJSONObject("data")?.optString("mac").orEmpty() }          // the last one of each
        val away = (snap.presenceAfter ?: 5) * 60
        // A phone that sleeps is quiet for a while: that isn't leaving yet.
        fun home(d: Device) = d.online || Widgets.now() - d.lastSeen < away && news[d.mac]?.optString("kind") != "left_home"
        val people = some.groupBy { it.profile ?: it.mac }.values.map { ds ->
            val at = ds.filter { home(it) }
            val said = (at.ifEmpty { ds }).mapNotNull { d -> news[d.mac]?.takeIf { (it.optString("kind") == "came_home") == at.isNotEmpty() } }
                .map { e -> e.optJSONObject("data")?.optLong("at")?.takeIf { it > 0 } ?: e.optLong("time") }
            json("name" to (ds[0].profileName ?: DeviceTypes.label(c, ds[0])), "home" to at.isNotEmpty(),
                "since" to if (at.isNotEmpty()) said.minOrNull() ?: 0 else said.maxOrNull() ?: ds.maxOf { it.lastSeen })
        }
        return json("people" to JSONArray(people.sortedWith(compareBy({ !it.optBoolean("home") }, { it.optString("name").lowercase() }))))
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val all = d.list("people")
        if (all.isEmpty()) return w.message("Turn on \"Home or away alerts\" for your family's phones in Devices", tap = w.app("Devices"))
        val v = w.layout(R.layout.wg_people)
        w.head(v, R.drawable.ic_m_group, "Who's home", "${all.count { it.optBoolean("home") }} of ${all.size}")
        v.removeAllViews(R.id.wg_list)
        all.take(if (w.width == 0) 4 else ((w.width - 32) / 76).coerceIn(1, 7)).forEach { p ->
            val x = w.layout(R.layout.wg_person); val name = p.optString("name"); val home = p.optBoolean("home"); val since = p.optLong("since")
            val (back, ink) = LOOKS[Math.floorMod(name.hashCode(), LOOKS.size)]
            x.setTextViewText(R.id.wg_letter, name.firstOrNull { it.isLetterOrDigit() }?.uppercase() ?: "?")
            x.setInt(R.id.wg_letter, "setBackgroundResource", back)
            w.tint(x, R.id.wg_letter, ink)
            w.show(x, R.id.wg_dot, home)
            x.setTextViewText(R.id.wg_name, name)
            x.setTextViewText(R.id.wg_sub, if (since <= 0) (if (home) "home" else "away") else (if (home) "since " else "left ") + Pen.clock(since))
            v.addView(R.id.wg_list, x)
        }
        return v
    }

    private companion object {
        val LOOKS = listOf(R.drawable.wg_av_blue to R.color.on_soft, R.drawable.wg_av_green to R.color.approved, R.drawable.wg_av_orange to R.color.i_orange, R.drawable.wg_av_red to R.color.blocked)
    }
}

/** Data today, this month and in the last 7 days, and who used the most today. */
class DataWidget : DoormanWidget() {
    override val kind = "data"

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val h = api.need("history", "days=31"); val t = api.need("today")
        if (!h.optBoolean("available") || !t.optBoolean("available")) throw WidgetNote(if (h.optBoolean("small")) "This router is too small to count data" else "Data isn't counted yet: open Data use in Doorman")
        val names = api.list().devices.associateBy { it.mac }
        val month = SimpleDateFormat("yyyyMM", Locale.US); val now = month.format(Date())
        val days = h.list("days"); val today = t.optLong("total")
        fun sum(x: JSONObject) = x.optLong("down") + x.optLong("up")
        val per = t.optJSONObject("devices") ?: JSONObject()
        return json("today" to today,
            "month" to days.dropLast(1).filter { month.format(Date(it.optLong("t") * 1000)) == now }.sumOf { sum(it) } + today,
            "days" to JSONArray(days.takeLast(7).dropLast(1).map { json("t" to it.optLong("t"), "n" to sum(it)) } + json("t" to Widgets.now(), "n" to today)),
            "top" to JSONArray(per.keys().asSequence().map { it to per.optLong(it) }.filter { it.second > 0 }.sortedByDescending { it.second }.take(6)
                .map { (m, n) -> json("name" to (names[m]?.let { DeviceTypes.label(c, it) } ?: m), "n" to n) }.toList()))
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_data)
        w.head(v, R.drawable.ic_m_data_usage, "Data today")
        w.page(v, "Data use")
        v.setTextViewText(R.id.wg_big, formatBytes(d.optLong("today")))
        v.setTextViewText(R.id.wg_sub, "${formatBytes(d.optLong("month"))} in ${SimpleDateFormat("LLLL", Locale.getDefault()).format(Date((if (w.at > 0) w.at else Widgets.now()) * 1000))}")
        val days = d.list("days"); val most = days.maxOfOrNull { it.optLong("n") }?.coerceAtLeast(1) ?: 1
        val wide = w.px((((if (w.width == 0) 320 else w.width) - 48) / 2f).coerceAtLeast(60f)); val high = w.px(((if (w.height == 0) 150 else w.height) - 116f).coerceIn(34f, 160f))
        w.picture(v, R.id.wg_bars, wide.toInt(), high.toInt()) { c, canvas ->
            val step = wide / days.size.coerceAtLeast(1); val p = Paint(Paint.ANTI_ALIAS_FLAG); val foot = w.px(14f)
            val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = c.getColor(R.color.ink_soft); textSize = w.px(10f); textAlign = Paint.Align.CENTER }
            days.forEachIndexed { i, x ->
                val tall = ((high - foot) * x.optLong("n") / most).coerceAtLeast(w.px(2f)); val r = w.px(3f)
                p.color = c.getColor(R.color.i_blue); p.alpha = if (i == days.lastIndex) 255 else 120
                canvas.drawRoundRect(RectF(step * i + step * .14f, high - foot - tall, step * i + step * .86f, high - foot), r, r, p)
                val day = SimpleDateFormat("EE", Locale.getDefault()).format(Date(x.optLong("t") * 1000))
                // One letter where the bars stand close together.
                canvas.drawText(if (step < w.px(23f)) day.take(1) else if (i == days.lastIndex) "now" else day.take(3), step * (i + .5f), high - w.px(2f), text)
            }
        }
        v.removeAllViews(R.id.wg_list)
        val top = d.list("top")
        top.take(w.rows(33)).forEach { x ->
            val r = w.layout(R.layout.wg_use)
            r.setTextViewText(R.id.wg_name, x.optString("name"))
            r.setTextViewText(R.id.wg_sub, formatBytes(x.optLong("n")))
            r.setProgressBar(R.id.wg_bar, 100, (x.optLong("n") * 100 / top[0].optLong("n").coerceAtLeast(1)).toInt(), false)
            v.addView(R.id.wg_list, r)
        }
        return v
    }
}

/** Online or not, ping, the last break, and the last 24 hours as a strip. */
class HealthWidget : DoormanWidget() {
    override val kind = "health"
    override val live = true

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val i = api.need("info"); val h = api.need("health", "hours=24&minutes=1440")
        val o = try { api.need("outages") } catch (e: WidgetNote) { JSONObject() }        // needs a newer Doorman than the rest
        val now = i.optLong("time").takeIf { it > 0 } ?: Widgets.now(); val from = now - 86400
        val part = CharArray(PARTS) { '-' }
        fun at(t: Long) = ((t - from) * PARTS / 86400).toInt()
        for (m in h.list("minutes")) {
            val n = at(m.optLong("time")); if (n !in 0 until PARTS) continue
            val lost = (m.optJSONObject("net") ?: m.optJSONObject("isp"))?.optInt("lost") ?: 0
            if (lost >= 3) part[n] = 'o' else if (part[n] == '-') part[n] = 'g'
        }
        val down = o.optJSONObject("current"); val old = o.list("entries")
        for (e in old + listOfNotNull(down?.let { json("start" to it.optLong("start"), "end" to now) }))
            if (e.optLong("end") > from) for (n in at(e.optLong("start")).coerceAtLeast(0)..at(e.optLong("end")).coerceAtMost(PARTS - 1)) part[n] = 'r'
        val up = i.optJSONObject("wan")?.optBoolean("up") == true && down == null
        return json("up" to up, "since" to down?.optLong("start"), "recorded" to o.optBoolean("on"), "strip" to String(part),
            "ping" to h.list("minutes").lastOrNull()?.optJSONObject("net")?.optDouble("avg")?.takeIf { it > 0 && now - h.list("minutes").last().optLong("time") < 1200 },
            "last" to old.firstOrNull()?.let { json("start" to it.optLong("start"), "end" to it.optLong("end")) })
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_health); val up = d.optBoolean("up")
        w.page(v, "Outages"); w.note(v)
        v.setImageViewResource(R.id.wg_dot, if (up) R.drawable.wg_dot_on else R.drawable.wg_dot_bad)
        v.setTextViewText(R.id.wg_big, if (up) "Online" else "Down")
        w.tint(v, R.id.wg_big, if (up) R.color.ink else R.color.blocked)
        v.setTextViewText(R.id.wg_ping, if (up && d.has("ping")) "%.0f ms".format(d.optDouble("ping")) else "")
        val last = d.optJSONObject("last")
        v.setTextViewText(R.id.wg_sub, when {
            !up -> d.optLong("since").let { if (it > 0) "since ${Pen.clock(it)}" else "" }
            last != null -> "last break ${Pen.clock(last.optLong("start"))}, ${span(last.optLong("end") - last.optLong("start"))}"
            d.optBoolean("recorded") -> "no breaks yet"
            else -> ""
        })
        val strip = d.optString("strip"); val wide = w.px(((if (w.width == 0) 320 else w.width) - 32f).coerceAtLeast(100f)); val high = w.px(14f)
        w.picture(v, R.id.wg_strip, wide.toInt(), high.toInt()) { c, canvas ->
            val step = wide / strip.length.coerceAtLeast(1); val p = Paint(Paint.ANTI_ALIAS_FLAG); val r = w.px(2f)
            strip.forEachIndexed { i, x ->
                p.color = c.getColor(when (x) { 'g' -> R.color.approved; 'o' -> R.color.waiting; 'r' -> R.color.blocked; else -> R.color.line })
                // Breaks are taller than the rest, so they show without telling the colours apart.
                val top = if (x == 'r') 0f else if (x == 'o') high * .15f else high * .3f
                canvas.drawRoundRect(RectF(step * i, top, step * (i + 1) - w.px(1.5f), high), r, r, p)
            }
        }
        return v
    }

    private fun span(s: Long) = if (s < 60) "$s s" else if (s < 3600) "${s / 60} min" else formatDuration(s)
    private companion object { const val PARTS = 48 }
}

/** Temperature, free memory, how long it runs. */
class RouterWidget : DoormanWidget() {
    override val kind = "router"

    override suspend fun fetch(c: Context, api: Api): JSONObject = api.need("info").let { i ->
        json("temp" to i.optDouble("temperature").takeIf { !it.isNaN() }?.toInt(), "free" to i.optJSONObject("memory")?.optLong("available"), "up" to i.optLong("uptime"))
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_router); val hot = d.optInt("temp") >= HOT; val gone = w.bad != null
        w.page(v, "Router status")
        w.icon(v, R.id.wg_icon, R.drawable.ic_m_router, 26, if (hot || gone) R.color.i_orange else R.color.approved)
        v.setTextViewText(R.id.wg_big, if (!d.has("temp")) "Running" else "${d.optInt("temp")}°C" + if (hot) ", hot" else "")
        w.tint(v, R.id.wg_big, if (hot) R.color.i_orange else R.color.ink)
        v.setTextViewText(R.id.wg_sub, if (gone) w.note else "${formatBytes(d.optLong("free"))} free\nup ${formatDuration(d.optLong("up"))}")
        return v
    }

    private companion object { const val HOT = 85 }        // where the router's own alert starts (alerts.uc)
}

/** One square: how many devices are online, or since when the internet is down. */
class SmallWidget : DoormanWidget() {
    override val kind = "small"
    override val live = true

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val up = api.need("info").optJSONObject("wan")?.optBoolean("up") == true
        val down = try { api.need("outages").optJSONObject("current") } catch (e: WidgetNote) { null }
        return json("up" to (up && down == null), "since" to down?.optLong("start"), "n" to api.list().devices.count { it.online })
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_small); val up = d.optBoolean("up"); val gone = w.bad != null
        w.page(v)
        w.icon(v, R.id.wg_icon, R.drawable.ic_wifi, 24, if (gone) R.color.i_orange else if (up) R.color.approved else R.color.blocked)
        v.setTextViewText(R.id.wg_big, if (up) "${d.optInt("n")}" else "Down")
        w.tint(v, R.id.wg_big, if (up) R.color.ink else R.color.blocked)
        v.setTextViewText(R.id.wg_sub, if (gone) "at ${Pen.clock(w.at)}" else if (up) "online" else d.optLong("since").let { if (it > 0) "since ${Pen.clock(it)}" else "no internet" })
        return v
    }
}

/** Every router in the app, asked at the same time. */
class RoutersWidget : DoormanWidget() {
    override val kind = "routers"
    override val everyRouter = true

    override suspend fun fetch(c: Context, api: Api): JSONObject = coroutineScope {
        val before = Widgets.last(c, this@RoutersWidget, "all")?.list("routers").orEmpty().associateBy { it.optString("id") }
        json("routers" to JSONArray(Prefs(c).routers.map { r ->
            async {
                val one = Api(c, r.id); val old = before[r.id]
                try {
                    withTimeout(15_000) {
                        val i = one.need("info"); val mode = i.optString("mode")
                        json("id" to r.id, "name" to r.name, "kind" to when (mode) { "ap" -> "access point"; "switch" -> "switch"; else -> "" },
                            "net" to (mode == "ap" || mode == "switch" || i.optJSONObject("wan")?.optBoolean("up") == true),
                            "n" to if (mode == "switch") null else one.list().devices.count { it.online }, "up" to i.optLong("uptime"))
                    }
                } catch (e: Exception) {
                    json("id" to r.id, "name" to r.name, "kind" to old?.optString("kind").orEmpty(), "gone" to (old?.optLong("gone")?.takeIf { it > 0 } ?: Widgets.now()))
                }
            }
        }.awaitAll()))
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_routers); val all = d.list("routers"); val fit = w.rows(36)
        w.head(v, R.drawable.ic_m_lan, "Routers", if (all.size > fit) "${all.size - fit} more" else "")
        v.removeAllViews(R.id.wg_list)
        // What needs a look comes first when not all fit.
        (if (all.size > fit) all.sortedBy { !it.has("gone") } else all).take(fit).forEach { r ->
            val x = w.layout(R.layout.wg_place); val gone = r.optLong("gone"); val net = r.optBoolean("net")
            x.setImageViewResource(R.id.wg_dot, if (gone > 0) R.drawable.wg_dot_off else if (net) R.drawable.wg_dot_on else R.drawable.wg_dot_bad)
            x.setTextViewText(R.id.wg_name, r.optString("name"))
            x.setTextViewText(R.id.wg_kind, r.optString("kind"))
            x.setTextViewText(R.id.wg_sub, when {
                gone > 0 -> "not reachable since ${Pen.clock(gone)}"
                !net -> "no internet"
                r.has("n") -> r.optInt("n").let { "$it device${if (it == 1) "" else "s"}" }
                else -> "up ${formatDuration(r.optLong("up"))}"
            })
            w.tint(x, R.id.wg_sub, if (gone > 0) R.color.i_orange else if (!net) R.color.blocked else R.color.ink_soft)
            x.setOnClickPendingIntent(R.id.wg_row, w.app(router = r.optString("id")))
            v.addView(R.id.wg_list, x)
        }
        return v
    }
}

/** The family profiles: time left, pause, more time. */
class KidsWidget : DoormanWidget() {
    override val kind = "kids"
    override val live = true

    override suspend fun fetch(c: Context, api: Api): JSONObject = json("kids" to JSONArray(api.need("family").list("profiles").map { p ->
        json("id" to p.optString("id"), "name" to p.optString("name"), "paused" to p.optBoolean("paused"), "until" to p.optLong("pause_until"), "off" to p.optBoolean("paused_now"),
            "over" to (p.optJSONObject("over")?.optBoolean("time") == true), "bonus" to p.optLong("bonus_until"),
            "limit" to (p.optJSONObject("time")?.optInt("minutes") ?: 0), "used" to p.optInt("used"))
    }))

    override suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject): String {
        val id = arg.optString("id"); val name = arg.optString("name")
        if (act == "more") { api.post("bonus", json("id" to id, "minutes" to 30)); return "30 more minutes for $name" }
        val on = act == "pause"
        api.post("family_set", json("id" to id, "set" to json("paused" to on)))
        return if (on) "$name is paused" else "$name can use the internet"
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val all = d.list("kids")
        if (all.isEmpty()) return w.message("No family profiles yet: make one in Doorman, Devices, Family", tap = w.app("Family"))
        val v = w.layout(R.layout.wg_kids); val fit = w.rows(54)
        w.head(v, R.drawable.ic_m_timer, "Kids", if (all.size > fit) "${all.size - fit} more" else "")
        w.page(v, "Family")
        v.removeAllViews(R.id.wg_list)
        all.take(fit).forEach { p ->
            val x = w.layout(R.layout.wg_kid); val name = p.optString("name"); val off = p.optBoolean("off"); val bonus = p.optLong("bonus")
            val limit = p.optInt("limit"); val used = p.optInt("used"); val arg = json("id" to p.optString("id"), "name" to name)
            x.setTextViewText(R.id.wg_name, name)
            x.setTextViewText(R.id.wg_sub, when {
                bonus > 0 -> "extra time until ${OutagesPage.hm(bonus)}"
                p.optBoolean("paused") -> if (p.optLong("until") > 0) "paused until ${OutagesPage.hm(p.optLong("until"))}" else "paused"
                p.optBoolean("over") -> "time is up"
                off -> "off by the schedule"
                limit > 0 -> "${ScreenTime.text((limit - used).coerceAtLeast(0))} left"
                else -> "internet on"
            })
            w.tint(x, R.id.wg_sub, if (off) R.color.i_orange else R.color.ink_soft)
            w.show(x, R.id.wg_bar, limit > 0)
            if (limit > 0) x.setProgressBar(R.id.wg_bar, 100, ((limit - used).coerceAtLeast(0) * 100 / limit), false)
            // Extra time is time during a pause: with the internet on there is nothing to add to.
            w.show(x, R.id.wg_more, off || bonus > 0)
            w.tap(x, R.id.wg_more, "more", "Give $name 30 more minutes?", arg)
            // Only a pause made by hand can be taken back here; a schedule or used-up time takes "+30 min".
            val hand = p.optBoolean("paused")
            w.show(x, R.id.wg_pause, hand || !off)
            x.setTextViewText(R.id.wg_pause, if (hand) "Resume" else "Pause")
            w.tap(x, R.id.wg_pause, if (hand) "resume" else "pause", if (hand) "Give $name the internet back?" else "Pause the internet for $name?", arg)
            v.addView(R.id.wg_list, x)
        }
        return v
    }
}

/** The newest device that waits for a yes or no. */
class NewDeviceWidget : DoormanWidget() {
    override val kind = "new"
    override val live = true

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val s = api.list()
        return json("guard" to s.enforce, "known" to s.devices.count { it.state == "approved" }, "wait" to JSONArray(s.waiting.sortedByDescending { it.firstSeen }.map {
            json("mac" to it.mac, "name" to DeviceTypes.label(c, it), "at" to it.firstSeen, "icon" to DeviceTypes.of(c, it).kind.id)
        }))
    }

    override suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject): String =
        if (act == "approve" || act == "block") Notify.run(c, router, act, arg.optString("mac")) else ""

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_new); val no = Prefs(w.c).ignored(w.router); val all = d.list("wait").filter { it.optString("mac") !in no }
        val x = all.firstOrNull()
        w.page(v, "Devices")
        w.icon(v, R.id.wg_icon, x?.let { DeviceTypes.kindOf(it.optString("icon"))?.icon } ?: R.drawable.ic_shield, 28, if (x != null) R.color.i_orange else if (d.optBoolean("guard")) R.color.approved else R.color.ink_soft)
        w.show(v, R.id.wg_yes, x != null); w.show(v, R.id.wg_no, x != null)
        if (x == null) {
            v.setTextViewText(R.id.wg_big, if (d.optBoolean("guard")) "Nobody is waiting" else "Protection is off")
            v.setTextViewText(R.id.wg_sub, if (w.bad != null) w.note else if (d.optBoolean("guard")) "${d.optInt("known")} devices allowed · ${w.note}" else "Every new device gets in without asking")
            return v
        }
        val name = x.optString("name"); val arg = json("mac" to x.optString("mac"))
        v.setTextViewText(R.id.wg_big, name)
        v.setTextViewText(R.id.wg_sub, "wants to join · ${Pen.clock(x.optLong("at"))}" + (if (all.size > 1) " · ${all.size - 1} more" else "") + if (w.bad != null) " · ${w.note}" else "")
        w.tap(v, R.id.wg_yes, "approve", "Allow $name on your network?", arg)
        w.tap(v, R.id.wg_no, "block", "Block $name?", arg)
        return v
    }
}

/** Up to four buttons the person picks (WidgetSetup). */
class ButtonsWidget : DoormanWidget() {
    override val kind = "taps"

    enum class Tap(val id: String, val title: String, val text: String, val icon: Int) {
        WIFI("wifi", "Restart WiFi", "Opens Doorman and asks first", R.drawable.ic_refresh), GUEST("guest", "Guest WiFi", "On and off", R.drawable.ic_wifi),
        LIGHTS("lights", "Router lights", "On and off", R.drawable.ic_m_lightbulb), WAKE("wake", "Wake a computer", "You pick which one", R.drawable.ic_m_power_settings_new),
        PAUSE("pause", "Pause device", "Opens Doorman to pick it", R.drawable.ic_m_pause), TERMINAL("terminal", "Terminal", "Opens the command line", R.drawable.ic_m_terminal),
        GAME("game", "Game mode", "On and off", R.drawable.ic_game)
    }

    fun picked(s: JSONObject?) = s?.optJSONArray("taps")?.strings()?.mapNotNull { i -> Tap.entries.firstOrNull { it.id == i } }?.ifEmpty { null } ?: listOf(Tap.WIFI, Tap.GUEST, Tap.LIGHTS, Tap.PAUSE)

    override suspend fun fetch(c: Context, api: Api): JSONObject = json("lights" to api.need("info").optBoolean("lights_on", true),
        "guest" to try { api.need("wifi").optJSONObject("guest")?.takeIf { it.optBoolean("exists") }?.optBoolean("enabled") } catch (e: WidgetNote) { null },
        "game" to try { api.need("game").optBoolean("on") } catch (e: WidgetNote) { null })

    override suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject): String {
        // The router is asked how it is now: the picture may be half an hour old.
        when (act) {
            "guest" -> return GuestWidget.turn(api)
            "lights" -> { val on = !api.need("info").optBoolean("lights_on", true); api.post("lights", json("on" to on)); return if (on) "Router lights on" else "Router lights off" }
            "game" -> { val on = !api.need("game").optBoolean("on"); api.post("game_set", json("on" to on)); return if (on) "Game mode on" else "Game mode off" }
            "wake" -> { api.wake(arg.optString("mac")); return "Waking ${arg.optString("name")}" }
        }
        return ""
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val v = w.layout(R.layout.wg_taps); val pc = w.setup?.optJSONObject("pc")
        w.page(v); v.removeAllViews(android.R.id.background)
        picked(w.setup).forEach { t ->
            val on = d.optBoolean(t.id) && t != Tap.LIGHTS || t == Tap.LIGHTS && d.optBoolean("lights")
            val x = w.round(t.icon, when (t) { Tap.WAKE -> "Wake ${pc?.optString("name") ?: "a PC"}"; Tap.LIGHTS -> if (on) "Lights on" else "Lights off"
                Tap.GUEST, Tap.GAME -> "${t.title} ${if (on) "on" else "off"}"; else -> t.title }, on)
            when (t) {
                Tap.WIFI, Tap.TERMINAL, Tap.PAUSE -> x.setOnClickPendingIntent(R.id.wg_row, w.app(shortcut = t.id))
                Tap.WAKE -> if (pc == null) x.setOnClickPendingIntent(R.id.wg_row, w.pick()) else w.tap(x, R.id.wg_row, "wake", "Wake ${pc.optString("name")}?", pc)
                else -> w.tap(x, R.id.wg_row, t.id, "Turn ${t.title.replaceFirstChar { it.lowercase() }} ${if (on) "off" else "on"}?")
            }
            v.addView(android.R.id.background, x)
        }
        return v
    }
}

/** A round button with its name below, filled while it's on. */
private fun Pen.round(icon: Int, name: String, on: Boolean, able: Boolean = true) = layout(R.layout.wg_tap).also { x ->
    icon(x, R.id.wg_icon, icon, 24, if (on) R.color.on_brand else if (able) R.color.on_soft else R.color.ink_soft)
    x.setInt(R.id.wg_icon, "setBackgroundResource", if (on) R.drawable.wg_round_on else R.drawable.wg_round)
    x.setTextViewText(R.id.wg_name, name)
}

/** One device the person picks (WidgetSetup). */
class DeviceWidget : DoormanWidget() {
    override val kind = "device"
    override val live = true

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val per = try { api.need("today").takeIf { it.optBoolean("available") }?.optJSONObject("devices") ?: JSONObject() } catch (e: WidgetNote) { null }
        return json("devices" to JSONArray(api.list().devices.map { d ->
            json("mac" to d.mac, "name" to DeviceTypes.label(c, d), "icon" to DeviceTypes.of(c, d).kind.id, "online" to d.online, "seen" to d.lastSeen,
                "paused" to d.paused, "off" to d.pausedNow, "blocked" to (d.state == "blocked"), "n" to per?.optLong(d.mac))
        }))
    }

    override suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject): String {
        val on = act == "pause"
        api.setPaused(arg.optString("mac"), on)
        return "${arg.optString("name")} ${if (on) "paused" else "resumed"}"
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val mac = w.setup?.optString("mac").orEmpty()
        if (mac.isEmpty()) return w.message("Tap to pick a device", tap = w.pick())
        val x = d.list("devices").firstOrNull { it.optString("mac") == mac } ?: return w.message("This device is no longer known. Tap to pick another", tap = w.pick())
        val v = w.layout(R.layout.wg_device); val name = x.optString("name"); val on = x.optBoolean("online"); val hand = x.optBoolean("paused"); val off = x.optBoolean("off")
        w.page(v, "", mac)
        w.icon(v, R.id.wg_icon, (DeviceTypes.kindOf(x.optString("icon")) ?: DeviceTypes.Kind.OTHER).icon, 30)
        v.setTextViewText(R.id.wg_name, name)
        v.setImageViewResource(R.id.wg_dot, if (on) R.drawable.wg_dot_on else R.drawable.wg_dot_off)
        v.setTextViewText(R.id.wg_sub, if (w.bad != null) w.note else if (x.optBoolean("blocked")) "blocked" else if (hand || off) "paused" else if (on) "online" else "seen ${Pen.clock(x.optLong("seen"))}")
        w.tint(v, R.id.wg_sub, if (w.bad != null || hand || off) R.color.i_orange else R.color.ink_soft)
        v.setTextViewText(R.id.wg_big, if (x.has("n")) formatBytes(x.optLong("n")) else "")
        w.show(v, R.id.wg_today, x.has("n"))
        // Paused by a schedule or a profile: that isn't undone here.
        w.show(v, R.id.wg_pause, !x.optBoolean("blocked") && (hand || !off))
        v.setTextViewText(R.id.wg_pause, if (hand) "Resume" else "Pause")
        w.tap(v, R.id.wg_pause, if (hand) "resume" else "pause", if (hand) "Give $name the internet back?" else "Pause the internet of $name?", json("mac" to mac, "name" to name))
        return v
    }
}

/** The guest WiFi as a QR code to scan, and its switch. */
class GuestWidget : DoormanWidget() {
    override val kind = "guest"

    override suspend fun fetch(c: Context, api: Api): JSONObject {
        val g = api.need("wifi", "reveal=1").optJSONObject("guest") ?: throw WidgetNote("No guest WiFi on this router")
        val n = g.list("networks").let { l -> l.firstOrNull { it.optBoolean("enabled") } ?: l.firstOrNull() }
        return json("exists" to (g.optBoolean("exists") && n != null), "on" to g.optBoolean("enabled"), "ssid" to n?.optString("ssid"),
            // Without the right to see passwords there is nothing to show as a code.
            "code" to n?.takeIf { it.optString("key").isNotEmpty() && !it.isNull("key") || it.optString("encryption") == "none" }
                ?.let { WifiQr.text(it.optString("ssid"), it.optString("key"), it.optString("encryption"), it.optBoolean("hidden")) })
    }

    override suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject) = turn(api)

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        if (!d.optBoolean("exists")) return w.message("No guest WiFi yet: tap to make one", tap = w.app("Guest WiFi"))
        val v = w.layout(R.layout.wg_guest); val on = d.optBoolean("on"); val ssid = d.optString("ssid")
        w.page(v, "Guest WiFi")
        val code = d.optString("code")
        if (code.isEmpty()) w.icon(v, R.id.wg_qr, R.drawable.ic_m_group, 48, R.color.i_blue)
        else v.setImageViewBitmap(R.id.wg_qr, qr(code))
        v.setInt(R.id.wg_qr, "setImageAlpha", if (on) 255 else 60)
        v.setTextViewText(R.id.wg_name, if (w.bad != null) w.note else ssid)
        v.setImageViewResource(R.id.wg_switch, if (on) R.drawable.wg_switch_on else R.drawable.wg_switch_off)
        w.tap(v, R.id.wg_row, "turn", "Turn guest WiFi ${if (on) "off" else "on"}?")
        return v
    }

    companion object {
        suspend fun turn(api: Api): String {
            val g = api.need("wifi").optJSONObject("guest")
            if (g?.optBoolean("exists") != true) throw IllegalStateException("make a guest WiFi in Doorman first")
            val on = !g.optBoolean("enabled")
            api.post("guest_enable", json("on" to on))
            return if (on) "Guest WiFi on" else "Guest WiFi off"
        }

        /** Black on white in light and dark: cameras want it that way. Round corners like the widget. */
        private fun qr(text: String): Bitmap {
            val m = BarcodeEncoder().encode(text, BarcodeFormat.QR_CODE, 0, 0); val one = (420 / m.width).coerceAtLeast(2); val size = m.width * one
            val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888); val c = android.graphics.Canvas(out); val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
            c.drawRoundRect(RectF(0f, 0f, size.toFloat(), size.toFloat()), one * 3f, one * 3f, p)
            p.color = Color.BLACK; p.isAntiAlias = false
            for (y in 0 until m.height) for (x in 0 until m.width) if (m.get(x, y)) c.drawRect((x * one).toFloat(), (y * one).toFloat(), ((x + 1) * one).toFloat(), ((y + 1) * one).toFloat(), p)
            return out
        }
    }
}

/** Plugs and lights, each with a button; which ones, when there are many, is picked in WidgetSetup. */
class SmartWidget : DoormanWidget() {
    override val kind = "smart"

    override suspend fun fetch(c: Context, api: Api): JSONObject = json("parts" to JSONArray(parts(api)))

    override suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject): String {
        api.post("smart_turn", json("mac" to arg.optString("mac"), "part" to arg.optString("part"), "on" to (act == "on")))
        return "${arg.optString("name")} $act"
    }

    override fun draw(w: Pen, d: JSONObject): RemoteViews {
        val want = w.setup?.optJSONArray("parts")?.strings().orEmpty(); val all = d.list("parts")
        val some = if (want.isEmpty()) all.take(4) else all.filter { key(it) in want }
        if (some.isEmpty()) return w.message(if (all.isEmpty()) "No plugs or lights yet: tap to look for them" else "Tap to pick plugs and lights", tap = if (all.isEmpty()) w.app("Smart plugs and lights") else w.pick())
        val v = w.layout(R.layout.wg_taps)
        w.page(v, "Smart plugs and lights"); v.removeAllViews(android.R.id.background)
        some.forEach { p ->
            val on = p.optBoolean("on"); val here = p.optBoolean("here"); val name = p.optString("name")
            val x = w.round(if (p.optBoolean("light")) R.drawable.ic_m_lightbulb else R.drawable.ic_m_power_settings_new, if (here) name else "$name, no answer", on && here, here)
            if (here) w.tap(x, R.id.wg_row, if (on) "off" else "on", "Turn $name ${if (on) "off" else "on"}?", json("mac" to p.optString("mac"), "part" to p.optString("part"), "name" to name))
            v.addView(android.R.id.background, x)
        }
        return v
    }

    companion object {
        fun key(p: JSONObject) = "${p.optString("mac")} ${p.optString("part")}"

        suspend fun parts(api: Api): List<JSONObject> = api.need("smart").list("devices").flatMap { x ->
            val l = x.list("parts"); val name = x.optString("name"); val mac = x.optString("mac")
            if (l.isEmpty()) listOf(json("mac" to mac, "part" to "", "name" to name, "here" to false))
            else l.mapIndexed { i, p -> json("mac" to mac, "part" to p.optString("id"), "name" to if (l.size > 1) "$name ${i + 1}" else name, "here" to true, "on" to p.optBoolean("on"), "light" to (p.optString("type") == "light")) }
        }
    }
}
