package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.InputType
import android.text.TextPaint
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import com.google.android.material.chip.Chip
import com.google.android.material.chip.ChipGroup
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt

/** A room of the walk test on the map: its place and size in cells. */
data class MapRoom(val name: String, val dbm: Int, val mbps: Double, val x: Int, val y: Int, val w: Int, val h: Int, val floor: Int = 0) {
    val cx get() = x + w / 2f
    val cy get() = y + h / 2f
    fun hits(o: MapRoom) = floor == o.floor && x < o.x + o.w && o.x < x + w && y < o.y + o.h && o.y < y + h
    fun inside() = x >= 0 && y >= 0 && w >= 2 && h >= 2 && x + w <= HousePlan.COLS && y + h <= HousePlan.ROWS
}

/** Where the rooms and the router are, as the person put them. No view here, only the rules. */
class HousePlan(val rooms: List<MapRoom>, val router: Pair<Float, Float>?, val floors: List<String> = listOf(GROUND), val routerFloor: Int = 0) {
    companion object {
        const val COLS = 6
        const val ROWS = 24
        const val GROUND = "Ground floor"
        const val MOST = 6
        /** One floor up or down counts like this many cells: a ceiling takes more than a wall. */
        const val CEILING = 4f

        /** [saved]: {"rooms": {name: [x, y, w, h]}, "router": [x, y], "floors": [names, the lowest first]}, with the
         *  number of the floor after the place when it isn't the lowest. Rooms without a place go into the first free one. */
        fun of(saved: JSONObject, measured: List<Triple<String, Int, Double>>): HousePlan {
            val at = saved.optJSONObject("rooms") ?: JSONObject(); val out = mutableListOf<MapRoom>()
            val floors = saved.optJSONArray("floors")?.strings()?.filter { it.isNotBlank() }?.take(MOST)?.ifEmpty { null } ?: listOf(GROUND)
            for ((name, dbm, mbps) in measured) {
                val p = at.optJSONArray(name)?.takeIf { it.length() in 4..5 } ?: continue
                val r = MapRoom(name, dbm, mbps, p.optInt(0), p.optInt(1), p.optInt(2), p.optInt(3), p.optInt(4).coerceIn(floors.indices))
                if (r.inside() && out.none { it.hits(r) }) out += r
            }
            for ((name, dbm, mbps) in measured) if (out.none { it.name == name }) free(out, MapRoom(name, dbm, mbps, 0, 0, 3, 3))?.let { out += it }
            val r = saved.optJSONArray("router")?.takeIf { it.length() in 2..3 }?.let { it.optDouble(0).toFloat().coerceIn(0f, COLS.toFloat()) to it.optDouble(1).toFloat().coerceIn(0f, ROWS.toFloat()) }
            return HousePlan(measured.mapNotNull { m -> out.firstOrNull { it.name == m.first } }, r, floors, (saved.optJSONArray("router")?.optInt(2) ?: 0).coerceIn(floors.indices))
        }

        fun stored(prefs: Prefs, home: String): HousePlan {
            val rooms = try { JSONArray(prefs.walk(home)).objects() } catch (e: org.json.JSONException) { emptyList() }
            val saved = try { JSONObject(prefs.walkMap(home)) } catch (e: org.json.JSONException) { JSONObject() }
            val measured = rooms.map { Triple(it.optString("name"), it.optInt("signal"), it.optDouble("mbps", 0.0)) }
            // Rooms that only the room radar knows have a signal, but no speed.
            val taught = try { JSONObject(prefs.taught(home)) } catch (e: org.json.JSONException) { JSONObject() }
            return of(saved, measured + taught.keys().asSequence().filter { n -> measured.none { it.first == n } }.map { Triple(it, taught.optInt(it), 0.0) })
        }

        private fun free(have: List<MapRoom>, r: MapRoom): MapRoom? {
            for (y in 0..ROWS - r.h) for (x in 0..COLS - r.w) r.copy(x = x, y = y).let { t -> if (have.none { it.hits(t) }) return t }
            return null
        }
    }

    private fun with(rooms: List<MapRoom> = this.rooms, router: Pair<Float, Float>? = this.router, floors: List<String> = this.floors, routerFloor: Int = this.routerFloor) = HousePlan(rooms, router, floors, routerFloor)

    fun on(floor: Int) = rooms.filter { it.floor == floor }
    /** "Bedroom, 1st floor"; only the room in a home with one floor. */
    fun full(room: String) = rooms.firstOrNull { it.name == room }?.takeIf { floors.size > 1 }?.let { "$room, ${floors[it.floor]}" } ?: room

    /** [name] goes to another floor, into its first free place. Null when that is full. */
    fun toFloor(name: String, floor: Int): HousePlan? {
        val to = free(on(floor), rooms.first { it.name == name }.copy(floor = floor)) ?: return null
        return with(rooms.map { if (it.name == name) to else it })
    }
    fun addFloor(name: String, below: Boolean) = if (below) with(rooms.map { it.copy(floor = it.floor + 1) }, floors = listOf(name) + floors, routerFloor = routerFloor + 1) else with(floors = floors + name)
    fun rename(floor: Int, name: String) = with(floors = floors.mapIndexed { i, f -> if (i == floor) name else f })

    /** Its rooms go to the floor below, or above when it was the lowest. Null when they don't fit, or it is the only one. */
    fun removeFloor(floor: Int): HousePlan? {
        if (floors.size < 2) return null
        val to = if (floor > 0) floor - 1 else 1; var p = this
        for (r in on(floor)) p = p.toFloor(r.name, to) ?: return null
        fun down(f: Int) = if (f > floor) f - 1 else f
        return p.with(p.rooms.map { it.copy(floor = down(it.floor)) }, floors = floors.filterIndexed { i, _ -> i != floor }, routerFloor = down(if (routerFloor == floor) to else routerFloor))
    }

    /** [name] moved or resized. Dropped on one other room they change places; null when it doesn't fit. */
    fun move(name: String, to: MapRoom): HousePlan? {
        if (!to.inside()) return null
        val old = rooms.first { it.name == name }; val hit = rooms.filter { it.name != name && it.hits(to) }
        if (hit.isEmpty()) return with(rooms.map { if (it.name == name) to else it })
        if (hit.size > 1 || to.w != old.w || to.h != old.h) return null
        val o = hit[0]
        return with(rooms.map { when (it.name) { name -> it.copy(x = o.x, y = o.y, w = o.w, h = o.h); o.name -> it.copy(x = old.x, y = old.y, w = old.w, h = old.h); else -> it } })
    }

    fun place(x: Float, y: Float, floor: Int) = with(router = x.coerceIn(0.4f, COLS - 0.4f) to y.coerceIn(0.4f, bottom(floor) - 0.4f), routerFloor = floor)
    fun bottom(floor: Int) = on(floor).maxOfOrNull { it.y + it.h } ?: 3
    private fun routerRoom() = router?.let { (x, y) -> rooms.firstOrNull { it.floor == routerFloor && x >= it.x && x < it.x + it.w && y >= it.y && y < it.y + it.h } }

    /**
     * The room for one more access point: near the weak rooms, but where the signal is
     * still good, and not where the router already is. Null without weak rooms or a router.
     */
    fun best(): MapRoom? {
        router ?: return null
        val weak = rooms.filter { Level.of(it.dbm) == Level.WEAK }
        if (weak.isEmpty()) return null
        val can = rooms.filter { it !in weak && it != routerRoom() }
        val good = can.filter { it.dbm >= Level.STEPS[1] }.ifEmpty { can }
        return good.minByOrNull { r -> weak.maxOf { hypot(it.cx - r.cx, it.cy - r.cy) + CEILING * abs(it.floor - r.floor) } }
    }

    fun json(): JSONObject = JSONObject().put("rooms", JSONObject().apply { rooms.forEach { put(it.name, JSONArray(listOf(it.x, it.y, it.w, it.h) + listOf(it.floor).filter { f -> f > 0 })) } })
        .apply { router?.let { put("router", JSONArray(listOf<Number>(it.first.toDouble(), it.second.toDouble()) + listOf(routerFloor).filter { f -> f > 0 })) } }
        .apply { if (floors != listOf(GROUND)) put("floors", JSONArray(floors)) }
}

/** The rooms of the walk test as a map: how good the WiFi is where. */
class HouseMapPage(a: MainActivity) : SubPage(a) {
    override val title = "House map"
    private val prefs = Prefs(a)
    private val home get() = prefs.current?.id ?: ""
    private var edit = false
    private var floor = -1

    override suspend fun load() {}

    private fun plan() = HousePlan.stored(prefs, home)

    override fun render(root: LinearLayout) {
        val p = plan(); val placed = p.router != null; val many = p.floors.size > 1
        if (floor !in p.floors.indices) floor = p.routerFloor
        if (p.rooms.isEmpty()) { root.card { row("No rooms yet", "Measure a few rooms with the walk test first.") }; return }
        if (edit) root.note("Drag the rooms to where they are in your home, and the router to its place. Drag a corner to make a room bigger. A room dropped on another one changes places with it." + if (many) " Tap a room to put it on another floor." else " More than one floor? Tap Floors.")
        else if (!placed) root.card(a.color(R.color.waiting_bg)) { row("Put the rooms in their places", "The phone can't know how your home is built. Tap Move rooms, and drag the rooms and the router.") }
        floorChips(root, p.floors, floor) { floor = it; a.redraw() }
        val view = HouseMapView(a, p, edit, floor, { r -> if (many) pickFloor(r) }) { n -> keep(n) }
        root.card { setPadding(a.dp(10), a.dp(10), a.dp(10), a.dp(10)); addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)) }
        if (p.on(floor).isEmpty()) root.note("No room is on this floor yet. " + if (edit) "Go to another floor, tap a room there, and pick this one." else "Tap Move rooms to put some here.")
        if (many && placed && floor != p.routerFloor) root.note("The router is on: ${p.floors[p.routerFloor]}.")
        if (edit) {
            root.card {
                buttons("Done" to { edit = false; if (plan().router == null) keep(view.withRouter()); a.redraw() })
                if (many && floor != p.routerFloor) buttons("Router is on this floor" to { keep(plan().place(HousePlan.COLS / 2f, 0.8f, floor)); a.redraw() }, outlined = true)
                buttons("Floors" to { floors() }, outlined = true)
            }
            return
        }
        if (placed) {
            val weak = p.rooms.filter { Level.of(it.dbm) == Level.WEAK }.joinToString { p.full(it.name) }; val best = p.best()
            when {
                weak.isEmpty() -> root.card { row("No weak rooms", "No access point needed for the rooms you measured.", icon = R.drawable.ic_m_check_circle) }
                best == null -> root.card(a.color(R.color.waiting_bg)) { row("Weak: $weak", "Measure the rooms in between too, to see where an access point fits.", icon = R.drawable.ic_m_info) }
                else -> root.card(a.color(R.color.waiting_bg)) { row("Weak: $weak", "An access point or mesh router fits in ${p.full(best.name)}: closest to the weak rooms with a signal that is still ${Level.of(best.dbm).word.lowercase()}.", icon = R.drawable.ic_m_info) }
            }
            root.note("Blue: your router. Dashed circle: a good place for one more access point, worked out from the rooms you measured. Walls and floors in between can change it, so measure again after you put one there.")
        }
        root.card { buttons("Move rooms" to { edit = true; a.redraw() }, "Share picture" to { share(p) }, outlined = true); buttons("Floors" to { floors() }, outlined = true) }
    }

    private fun keep(p: HousePlan) = prefs.setWalkMap(home, p.json().toString())

    private fun pickFloor(room: String) {
        val p = plan(); val now = p.rooms.firstOrNull { it.name == room }?.floor ?: return
        MaterialAlertDialogBuilder(a).setTitle("On which floor is $room?").setSingleChoiceItems(p.floors.toTypedArray(), now) { d, i ->
            d.dismiss()
            if (i != now) plan().toFloor(room, i)?.let { keep(it); floor = i; a.redraw() } ?: a.toast("No room there")
        }.setNegativeButton("Cancel", null).show()
    }

    private fun floors() {
        val p = plan(); val name = p.floors[floor]
        val does = mutableListOf<Pair<String, () -> Unit>>()
        if (p.floors.size < HousePlan.MOST) {
            does += "Add a floor above" to { named("Name of the new floor", UP.firstOrNull { it !in p.floors } ?: "") { keep(plan().addFloor(it, false)); floor = plan().floors.lastIndex } }
            does += "Add a floor below" to { named("Name of the new floor", DOWN.firstOrNull { it !in p.floors } ?: "") { keep(plan().addFloor(it, true)); floor = 0 } }
        }
        does += "Rename: $name" to { named("Name of this floor", name) { keep(plan().rename(floor, it)) } }
        if (p.floors.size > 1) does += "Remove: $name" to {
            a.confirm("Remove $name?", "Its rooms go to ${p.floors[if (floor > 0) floor - 1 else 1]}. Nothing you measured is lost.", "Remove") {
                plan().removeFloor(floor)?.let { keep(it); floor = (floor - 1).coerceAtLeast(0); a.redraw() } ?: a.toast("Its rooms don't fit on the other floor")
            }
        }
        MaterialAlertDialogBuilder(a).setTitle("Floors").setTiles(does.map { it.first }.toTypedArray()) { _, i -> does[i].second() }.setNegativeButton("Close", null).show()
    }

    private fun named(title: String, now: String, save: (String) -> Unit) = a.formDialog(title, listOf(Triple("Name", now, InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES))) { (n) ->
        val t = n.trim().take(24)
        when { t.isEmpty() || t == now && t in plan().floors -> {}; t in plan().floors -> a.toast("There is a floor with this name"); else -> { save(t); a.redraw() } }
    }

    /** The map as a picture, in the colours the app has now. */
    private fun share(p: HousePlan) = a.act {
        val f = File(a.cacheDir, "reports").apply { mkdirs() }.resolve("wifi-house-map.png")
        val w = 1080; val pad = 40; val head = 110
        // The highest floor on top, like in the house. Empty ones are left out.
        val views = p.floors.indices.reversed().filter { p.on(it).isNotEmpty() }.map { f -> f to HouseMapView(a, p, false, f).also { v ->
            v.measure(View.MeasureSpec.makeMeasureSpec(w - 2 * pad, View.MeasureSpec.EXACTLY), View.MeasureSpec.UNSPECIFIED); v.layout(0, 0, v.measuredWidth, v.measuredHeight) } }
        val title = if (p.floors.size > 1) 70 else 0
        val b = Bitmap.createBitmap(w, head + views.sumOf { it.second.measuredHeight + title + pad }, Bitmap.Config.ARGB_8888); val c = Canvas(b)
        c.drawColor(a.color(R.color.page))
        c.drawText("WiFi at home", pad.toFloat(), 74f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = a.color(R.color.ink); textSize = 48f; typeface = Typeface.DEFAULT_BOLD })
        c.translate(pad.toFloat(), head.toFloat())
        val small = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = a.color(R.color.ink_soft); textSize = 38f; typeface = Typeface.DEFAULT_BOLD }
        for ((f, v) in views) {
            if (title > 0) c.drawText(p.floors[f], 0f, 46f, small)
            c.translate(0f, title.toFloat()); v.draw(c); c.translate(0f, (v.measuredHeight + pad).toFloat())
        }
        f.outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) }
        a.sharePicture(f, "WiFi at home")
    }

    private companion object {
        val UP = listOf("1st floor", "2nd floor", "3rd floor", "4th floor", "5th floor")
        val DOWN = listOf("Basement", "Basement 2")
    }
}

/** The floors side by side, the lowest first. Nothing in a home with one. [add]: what stands after each name. */
fun floorChips(root: LinearLayout, floors: List<String>, now: Int, add: (Int) -> String = { "" }, pick: (Int) -> Unit) {
    if (floors.size < 2) return
    val c = root.context; val group = ChipGroup(c).apply { isSingleSelection = true; isSingleLine = true; setPadding(c.dp(6), c.dp(4), c.dp(6), 0) }
    floors.forEachIndexed { i, f -> group.addView(Chip(c, null, com.google.android.material.R.attr.chipStyle).apply {
        text = f + add(i); isCheckable = true; isChecked = i == now
        setOnClickListener { if (i != now) pick(i) else isChecked = true }
    }) }
    root.addView(HorizontalScrollView(c).apply { isHorizontalScrollBarEnabled = false; addView(group) })
}

/** Share a PNG from the folder "reports" in the app's cache. */
fun MainActivity.sharePicture(f: File, title: String) {
    val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.files", f)
    startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri)
        .apply { clipData = android.content.ClipData.newUri(contentResolver, title, uri) }.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "Share"))
}

@SuppressLint("ViewConstructor")
class HouseMapView(context: Context, private var plan: HousePlan, private val edit: Boolean, private val floor: Int = 0, private val tapped: (String) -> Unit = {}, private val changed: (HousePlan) -> Unit = {}) : View(context) {
    private val dp = resources.displayMetrics.density
    private val sp = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 1f, resources.displayMetrics)
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 2.5f * dp; color = context.color(R.color.brand) }
    private val dash = Paint(edge).apply { pathEffect = DashPathEffect(floatArrayOf(6 * dp, 4 * dp), 0f) }
    private val grid = Paint().apply { color = context.color(R.color.line); strokeWidth = dp }
    private val name = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.ink); textSize = 14.5f * sp; typeface = Typeface.create("sans-serif-medium", Typeface.BOLD) }
    private val text = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.ink); textSize = 12f * sp }
    private val icon = context.getDrawable(R.drawable.ic_router)!!.mutate()
    private val rowsShown get() = if (edit) (plan.bottom(floor) + 3).coerceAtMost(HousePlan.ROWS) else plan.bottom(floor)
    private val cell get() = width / HousePlan.COLS.toFloat()

    // What is under the finger: a room (moved or resized) or the router.
    private var held: MapRoom? = null
    private var shown: MapRoom? = null
    private var sizing = false
    private var routerHeld = false
    private var fromX = 0f
    private var fromY = 0f

    init { describe() }
    private fun describe() { contentDescription = "House map. " + plan.on(floor).joinToString { "${it.name}: ${Level.of(it.dbm).word}, ${"%.0f".format(it.mbps)} Mbps" } }

    private val routerHere get() = plan.routerFloor == floor
    private fun router() = plan.router ?: (HousePlan.COLS / 2f to 0.8f)
    /** Left where it was drawn, the router counts as placed there. */
    fun withRouter() = router().let { plan.place(it.first, it.second, plan.routerFloor) }

    override fun onMeasure(w: Int, h: Int) {
        val width = MeasureSpec.getSize(w)
        setMeasuredDimension(width, (width / HousePlan.COLS.toFloat() * rowsShown).toInt())
    }

    private fun box(r: MapRoom) = RectF(r.x * cell + 1.5f * dp, r.y * cell + 1.5f * dp, (r.x + r.w) * cell - 1.5f * dp, (r.y + r.h) * cell - 1.5f * dp)

    override fun onDraw(canvas: Canvas) {
        if (edit) {
            for (i in 0..HousePlan.COLS) canvas.drawLine(i * cell, 0f, i * cell, height.toFloat(), grid)
            for (i in 0..rowsShown) canvas.drawLine(0f, i * cell, width.toFloat(), i * cell, grid)
        }
        val now = shown
        plan.on(floor).forEach { if (it.name != now?.name) room(canvas, it, false) }
        if (now != null) room(canvas, now, true)
        if (routerHere && (plan.router != null || edit)) { val (x, y) = router(); badge(canvas, x * cell, y * cell, true) }
        if (!edit) plan.best()?.takeIf { it.floor == floor }?.let { badge(canvas, (it.x + it.w) * cell - 25 * dp, it.cy * cell + 4 * dp, false) }
    }

    private fun room(canvas: Canvas, r: MapRoom, up: Boolean) {
        val b = box(r); val l = Level.of(r.dbm); val round = 10 * dp
        fill.color = context.color(l.fill); canvas.drawRoundRect(b, round, round, fill)
        if (l == Level.BEST) { fill.color = context.color(l.color); fill.alpha = 45; canvas.drawRoundRect(b, round, round, fill) }
        if (up) canvas.drawRoundRect(b, round, round, edge)
        val x = b.left + 9 * dp; val wide = b.width() - 16 * dp
        canvas.drawText(TextUtils.ellipsize(r.name, name, wide, TextUtils.TruncateAt.END).toString(), x, b.top + 21 * dp, name)
        if (r.mbps > 0) canvas.drawText("%.0f Mbps".format(r.mbps), x, b.top + 38 * dp, text)
        if (b.height() > 72 * dp) {
            signalBars(canvas, context, r.dbm, x, b.bottom - 27 * dp, 18 * dp)
            canvas.drawText(TextUtils.ellipsize(l.word, text, wide - 28 * dp, TextUtils.TruncateAt.END).toString(), x + 28 * dp, b.bottom - 11 * dp, text)
        }
        if (edit) { fill.color = context.color(R.color.brand); canvas.drawCircle(b.right - 9 * dp, b.bottom - 9 * dp, 5 * dp, fill) }
    }

    private fun badge(canvas: Canvas, x: Float, y: Float, router: Boolean) {
        val r = 19 * dp; val i = (12 * dp).toInt()
        fill.color = context.color(if (router) R.color.brand else R.color.tile); canvas.drawCircle(x, y, r, fill)
        if (!router) canvas.drawCircle(x, y, r, dash)
        icon.setTint(context.color(if (router) R.color.on_brand else R.color.brand)); icon.setBounds(x.toInt() - i, y.toInt() - i, x.toInt() + i, y.toInt() + i); icon.draw(canvas)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (!edit) return false
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                val (rx, ry) = router()
                routerHeld = routerHere && hypot(e.x - rx * cell, e.y - ry * cell) < 26 * dp
                held = if (routerHeld) null else plan.on(floor).firstOrNull { box(it).contains(e.x, e.y) }
                if (!routerHeld && held == null) return false      // an empty place: the page scrolls
                sizing = held?.let { val b = box(it); e.x > b.right - 30 * dp && e.y > b.bottom - 30 * dp } ?: false
                shown = held; fromX = e.x; fromY = e.y
                parent.requestDisallowInterceptTouchEvent(true); invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                if (routerHeld) { plan = plan.place(e.x / cell, e.y / cell, floor); invalidate(); return true }
                val h = held ?: return true
                val dx = ((e.x - fromX) / cell).roundToInt(); val dy = ((e.y - fromY) / cell).roundToInt()
                shown = if (sizing) h.copy(w = (h.w + dx).coerceIn(2, HousePlan.COLS - h.x), h = (h.h + dy).coerceIn(2, max(2, rowsShown - h.y)))
                    else h.copy(x = (h.x + dx).coerceIn(0, HousePlan.COLS - h.w), y = (h.y + dy).coerceIn(0, max(0, rowsShown - h.h)))
                invalidate()
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val h = held; val s = shown
                if (e.actionMasked == MotionEvent.ACTION_UP && h != null && s != null && s != h) plan.move(h.name, s)?.let { plan = it; describe(); changed(it) } ?: context.toast("No room there")
                if (e.actionMasked == MotionEvent.ACTION_UP && h != null && s == h && hypot(e.x - fromX, e.y - fromY) < 10 * dp) tapped(h.name)
                if (routerHeld) changed(plan)
                held = null; shown = null; routerHeld = false
                parent.requestDisallowInterceptTouchEvent(false); requestLayout(); invalidate()
            }
        }
        return true
    }
}
