package com.msinfotech.doorman

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** The four steps of a WiFi signal: one word, one colour and one number of bars everywhere. */
enum class Level(val word: String, val color: Int, val fill: Int, val bars: Int) {
    BEST("Very good", R.color.approved, R.color.approved_bg, 4),
    GOOD("Good", R.color.online, R.color.approved_bg, 3),
    FAIR("Fair", R.color.waiting, R.color.waiting_bg, 2),
    WEAK("Weak", R.color.blocked, R.color.blocked_bg, 1);

    companion object {
        /** From here up a signal is fair, good, very good. */
        val STEPS = listOf(-72, -66, -58)
        fun of(dbm: Int) = when { dbm >= STEPS[2] -> BEST; dbm >= STEPS[1] -> GOOD; dbm >= STEPS[0] -> FAIR; else -> WEAK }

        /** What a signal is enough for, judged by the signal alone. */
        val USES = listOf("Browsing" to -78, "Video calls" to -70, "4K video" to -66, "Gaming" to -66)
    }
}

private const val LOW = -90
private const val HIGH = -30

/** 0 to 1 on the scale of the meter and the bars. */
fun signalPart(dbm: Int) = ((dbm - LOW).toFloat() / (HIGH - LOW)).coerceIn(0f, 1f)

abstract class Drawn(c: Context) : View(c) {
    protected val dp = resources.displayMetrics.density
    protected val sp = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 1f, resources.displayMetrics)
    protected fun fill(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = context.color(color) }
    protected fun pen(color: Int, width: Float) = fill(color).apply { style = Paint.Style.STROKE; strokeWidth = width * dp; strokeJoin = Paint.Join.ROUND; strokeCap = Paint.Cap.ROUND }
    protected fun type(color: Int, size: Float, bold: Boolean = false) = fill(color).apply {
        textSize = size * sp; textAlign = Paint.Align.CENTER; if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
    }
}

/** Four bars like on a phone, in the colour of the level. */
fun signalBars(canvas: Canvas, context: Context, dbm: Int, x: Float, y: Float, size: Float) {
    val l = Level.of(dbm); val w = size / 5.4f; val p = Paint(Paint.ANTI_ALIAS_FLAG)
    for (i in 0..3) {
        p.color = context.color(if (i < l.bars) l.color else R.color.line)
        val h = size * (0.3f + i * 0.2f); val left = x + i * w * 1.42f
        canvas.drawRoundRect(left, y + size - h, left + w, y + size, w / 3, w / 3, p)
    }
}

internal class Bars(c: Context, private val dbm: Int) : Drawn(c) {
    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }
    override fun onDraw(canvas: Canvas) = signalBars(canvas, context, dbm, 0f, 0f, height.toFloat())
}

/** The half circle with a needle. */
private class Gauge(c: Context) : Drawn(c) {
    private var shown = LOW.toFloat()
    private var value: Int? = null
    private var move: ValueAnimator? = null
    private val arc = pen(R.color.line, 14f).apply { strokeCap = Paint.Cap.BUTT }
    private val big = type(R.color.ink, 46f, true); private val small = type(R.color.ink_soft, 13f)
    private val needle = fill(R.color.ink).apply { strokeJoin = Paint.Join.ROUND }

    fun set(v: Int?) {
        if (v == value) return
        value = v; move?.cancel()
        if (v == null) { invalidate(); return }
        move = ValueAnimator.ofFloat(shown, v.toFloat()).apply { duration = 500; addUpdateListener { shown = it.animatedValue as Float; invalidate() }; start() }
    }

    override fun onDetachedFromWindow() { move?.cancel(); super.onDetachedFromWindow() }

    override fun onDraw(canvas: Canvas) {
        val r = min(width / 2f - 22 * dp, height - 46 * dp); val cx = width / 2f; val cy = r + 16 * dp
        val box = RectF(cx - r, cy - r, cx + r, cy + r); val v = value; val now = v?.let { Level.of(it) }
        val ends = listOf(LOW) + Level.STEPS + HIGH
        for (i in 0..3) {
            val l = Level.entries[3 - i]; val from = 180f * signalPart(ends[i]); val to = 180f * signalPart(ends[i + 1])
            arc.color = context.color(l.color); arc.alpha = if (l == now) 255 else 90; arc.strokeWidth = (if (l == now) 24 else 14) * dp
            canvas.drawArc(box, 180 + from + 0.8f, to - from - 1.6f, false, arc)
        }
        canvas.drawText("Weak", cx - r, cy + 22 * dp, small); canvas.drawText("Very good", cx + r - 8 * dp, cy + 22 * dp, small)
        if (v == null) { canvas.drawText("Not on WiFi", cx, cy - 20 * dp, type(R.color.ink, 20f, true)); return }
        val a = Math.PI * (1 - ((shown - LOW) / (HIGH - LOW)).coerceIn(0f, 1f))
        fun at(d: Float, turn: Double) = (cx + d * cos(a + turn)).toFloat() to (cy - d * sin(a + turn)).toFloat()
        val tip = at(r - 20 * dp, 0.0); val one = at(r - 38 * dp, -0.09); val two = at(r - 38 * dp, 0.09)
        canvas.drawPath(Path().apply { moveTo(tip.first, tip.second); lineTo(one.first, one.second); lineTo(two.first, two.second); close() }, needle)
        canvas.drawText("−${abs(v)}", cx, cy - 20 * dp, big); canvas.drawText("dBm", cx, cy, small)
    }
}

/** One line with a few marks at the left, newest at the right. */
internal class Trace(c: Context, private val from: String, private val to: String, private val fixed: Pair<Double, Double>?) : Drawn(c) {
    private var list: List<Double> = emptyList()
    private val line = pen(R.color.chart_down, 2f); private val dot = fill(R.color.chart_down); private val ring = fill(R.color.tile)
    private val grid = pen(R.color.line, 1f); private val ink = type(R.color.ink_soft, 11f)

    fun set(l: List<Double>) { list = l; invalidate() }

    override fun onDraw(canvas: Canvas) {
        val low = fixed?.first ?: 0.0
        val high = fixed?.second ?: run { val m = max(list.maxOrNull() ?: 0.0, 10.0); val p = Math.pow(10.0, Math.floor(Math.log10(m))); listOf(1.0, 2.0, 5.0, 10.0).first { it * p >= m } * p }
        val left = 38 * dp; val right = width - 8 * dp; val top = 10 * dp; val foot = height - 20 * dp
        fun y(v: Double) = (foot - (v.coerceIn(low, high) - low) / (high - low) * (foot - top)).toFloat()
        ink.textAlign = Paint.Align.RIGHT
        for (k in 0..2) {
            val v = low + (high - low) * k / 2
            canvas.drawLine(left, y(v), right, y(v), grid)
            canvas.drawText((if (v < 0) "−" else "") + "%.0f".format(abs(v)), left - 6 * dp, y(v) + ink.textSize / 3, ink)
        }
        canvas.drawText(to, right, height - 3 * dp, ink); ink.textAlign = Paint.Align.LEFT; canvas.drawText(from, left, height - 3 * dp, ink)
        if (list.isEmpty()) return
        fun x(i: Int) = if (list.size < 2) right else left + (right - left) * i / (list.size - 1)
        canvas.drawPath(Path().apply { list.forEachIndexed { i, v -> if (i == 0) moveTo(x(0), y(v)) else lineTo(x(i), y(v)) } }, line)
        canvas.drawCircle(x(list.lastIndex), y(list.last()), 6 * dp, ring); canvas.drawCircle(x(list.lastIndex), y(list.last()), 4.5f * dp, dot)
    }
}

/** The ring that fills while a room is measured. */
private class Ring(c: Context) : Drawn(c) {
    private var part = 0f
    private var speed: Double? = null
    private val back = pen(R.color.soft, 15f); private val front = pen(R.color.brand, 15f)
    private val big = type(R.color.ink, 50f, true); private val small = type(R.color.ink_soft, 14f)

    fun set(part: Float, speed: Double?) { this.part = part.coerceIn(0f, 1f); this.speed = speed; invalidate() }

    override fun onDraw(canvas: Canvas) {
        val r = min(width, height) / 2f - 10 * dp; val cx = width / 2f; val cy = height / 2f
        canvas.drawCircle(cx, cy, r, back)
        canvas.drawArc(cx - r, cy - r, cx + r, cy + r, -90f, 360 * part, false, front)
        canvas.drawText("from the router", cx, cy - 42 * dp, small)
        canvas.drawText(speed?.let { "%.0f".format(it) } ?: "…", cx, cy + 14 * dp, big)
        canvas.drawText("Mbps", cx, cy + 38 * dp, small)
    }
}

internal fun LinearLayout.line(text: String, size: Float, color: Int = R.color.ink, bold: Boolean = false, center: Boolean = false) = TextView(context).apply {
    this.text = text; textSize = size; setTextColor(context.color(color))
    if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
    if (center) gravity = Gravity.CENTER_HORIZONTAL
}.also { addView(it, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)) }

internal fun LinearLayout.high(v: View, dps: Int, top: Int = 0) = addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, context.dp(dps)).apply { topMargin = context.dp(top) })

internal fun LinearLayout.pad() = setPadding(context.dp(16), context.dp(14), context.dp(16), context.dp(14))

/** The signal right here, once a second for as long as it is on screen. [past] lives in the page, so a redraw keeps the line. */
class LiveMeter(private val root: LinearLayout, private val past: MutableList<Int>) {
    private val c = root.context
    private val gauge = Gauge(c); private val trace = Trace(c, "1 min ago", "now", -90.0 to -30.0)
    private lateinit var word: TextView; private lateinit var sub: TextView; private lateinit var trend: TextView
    private val chips = mutableListOf<TextView>()

    fun show() {
        root.card {
            pad(); high(gauge, 190)
            word = line("", 23f, bold = true, center = true); sub = line("", 13.5f, R.color.ink_soft, center = true)
        }
        root.card { pad(); line("Last minute", 14.5f, bold = true); trend = line("", 13f, R.color.ink_soft); high(trace, 120, 4) }
        root.card {
            pad(); line("The signal here is enough for", 13.5f, R.color.ink_soft)
            Level.USES.chunked(2).forEach { two ->
                addView(LinearLayout(c).apply {
                    two.forEach { chips += TextView(c).apply { textSize = 14f }.also { v -> addView(v, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { topMargin = c.dp(8) }) } }
                })
            }
        }
        val beat = object : Runnable { override fun run() { look(); gauge.postDelayed(this, 1000) } }
        gauge.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) { gauge.removeCallbacks(beat); beat.run() }
            override fun onViewDetachedFromWindow(v: View) { gauge.removeCallbacks(beat) }
        })
        if (gauge.isAttachedToWindow) beat.run() else draw(null)
    }

    private fun look() {
        val r = Walk.radio(c)
        if (r == null) past.clear() else { past += r.signal; while (past.size > 60) past.removeAt(0) }
        draw(r)
    }

    private fun draw(r: Walk.Radio?) {
        gauge.set(r?.signal); trace.set(past.map { it.toDouble() })
        word.text = r?.let { Level.of(it.signal).word } ?: "Connect this phone to your WiFi"
        sub.text = r?.let { "${it.band} · channel ${it.channel}" } ?: "Then walk through the house"
        val by = if (past.size < 10) 0 else past.takeLast(3).average().minus(past.take(3).average()).toInt()
        trend.text = when { past.size < 10 -> "Start walking"; by > 4 -> "Getting better: $by dB up"; by < -4 -> "Getting weaker: ${-by} dB down"; else -> "About the same" }
        gauge.contentDescription = r?.let { "Signal ${it.signal} dBm, ${word.text}" } ?: "Not on WiFi"
        Level.USES.forEachIndexed { i, (name, need) ->
            val ok = r != null && r.signal >= need
            chips[i].text = (if (ok) "✓  " else "✕  ") + name; chips[i].setTextColor(c.color(if (ok) R.color.ink else R.color.ink_soft))
            chips[i].contentDescription = name + if (ok) ": enough" else ": not enough"
        }
    }
}

/** What is on screen while a room is measured. */
class MeasureView(private val root: LinearLayout, private val room: String, private val cancel: () -> Unit) {
    private val ring = Ring(root.context); private val trace = Trace(root.context, "start", "now", null)
    private lateinit var wait: TextView; private lateinit var signal: TextView

    fun show() {
        root.card { pad(); line(room, 19f, bold = true, center = true); high(ring, 240, 10); wait = line("Stand still…", 17f, bold = true, center = true).apply { setPadding(0, context.dp(10), 0, 0) }; signal = line("", 13.5f, R.color.ink_soft, center = true) }
        root.card { pad(); line("Speed while measuring", 14.5f, bold = true); high(trace, 130, 4) }
        root.card { buttons("Cancel" to cancel, outlined = true) }
    }

    fun set(p: Walk.Progress) {
        ring.set(p.part, p.speeds.lastOrNull()); trace.set(p.speeds)
        val left = Math.ceil((1 - p.part) * Walk.SECONDS.toDouble()).toInt()
        wait.text = if (left > 0) "Stand still… $left ${if (left == 1) "second" else "seconds"} left" else "Almost done…"
        signal.text = p.signal?.let { "$it dBm, ${Level.of(it).word.lowercase()}".replace('-', '−') } ?: ""
    }
}

/** How many rooms are good, and which is the weakest. */
fun ViewGroup.roomsSummary(rooms: List<Pair<String, Int>>) = card {
    pad()
    val good = rooms.count { it.second >= Level.STEPS[1] }
    line("$good of ${rooms.size}", 28f, bold = true); line("rooms with good WiFi · weakest: ${rooms.minByOrNull { it.second }?.first}", 13.5f, R.color.ink_soft)
    addView(LinearLayout(context).apply {
        rooms.forEach { (_, s) ->
            addView(View(context).apply { background = android.graphics.drawable.GradientDrawable().apply { cornerRadius = context.dp(4).toFloat(); setColor(context.color(Level.of(s).color)) } },
                LinearLayout.LayoutParams(0, context.dp(9), 1f).apply { marginEnd = context.dp(2) })
        }
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = context.dp(12) })
}

/** A device or a network with its bars. */
internal fun LinearLayout.signalRow(name: String, dbm: Int, trailing: String, onClick: () -> Unit) {
    val r = row(name, "${Level.of(dbm).word} · $dbm dBm".replace('-', '−'), trailing, icon = null, onClick = onClick)
    if (r.getChildAt(0) is android.widget.ImageView) r.removeViewAt(0)      // no picture for a name that happens to be a row's
    r.addView(Bars(context, dbm), 0, LinearLayout.LayoutParams(context.dp(26), context.dp(20)).apply { marginEnd = context.dp(14) })
}

/** One room with its bars, speed, and how it was last time. */
fun ViewGroup.roomCard(name: String, dbm: Int, mbps: Double, more: String, before: Int?, onClick: () -> Unit) = card {
    val l = Level.of(dbm)
    pad(); isClickable = true; setOnClickListener { onClick() }
    setBackgroundResource(android.util.TypedValue().also { context.theme.resolveAttribute(android.R.attr.selectableItemBackground, it, true) }.resourceId)
    addView(LinearLayout(context).apply {
        gravity = Gravity.CENTER_VERTICAL
        addView(Bars(context, dbm), LinearLayout.LayoutParams(context.dp(28), context.dp(22)).apply { marginEnd = context.dp(10) })
        line(name, 17f, bold = true).layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        line("%.0f Mbps".format(mbps), 16f, bold = true).layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
    })
    high(object : Drawn(context) {
        val back = fill(R.color.line); val front = fill(l.color)
        override fun onDraw(canvas: Canvas) {
            val r = height / 2f
            canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), r, r, back)
            canvas.drawRoundRect(0f, 0f, max(width * signalPart(dbm), 2 * r), height.toFloat(), r, r, front)
        }
    }, 8, 8)
    val by = before?.let { dbm - it }
    line("${l.word} · $dbm dBm · $more".replace('-', '−') + when {
        by == null -> ""; by > 2 -> "\n▲ $by dB better than last time"; by < -2 -> "\n▼ ${-by} dB weaker than last time"; else -> "\nSame as last time"
    }, 13.5f, R.color.ink_soft).setPadding(0, context.dp(6), 0, 0)
}
