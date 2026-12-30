package com.msinfotech.doorman

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.SweepGradient
import android.graphics.Typeface
import android.os.SystemClock
import android.view.MotionEvent
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

// The pictures of the WiFi radar, and the rules behind them.

/** One dot: [id] stays the same from look to look, so the dot stays on its side. */
data class Blip(val id: String, val name: String, val dbm: Int, val own: Boolean = false)

/** Where the dots go. The distance is the signal; the angle only spreads them out. */
object Scatter {
    /** 0 in the middle, 1 at the edge. */
    fun distance(dbm: Int) = 0.2f + 0.74f * (1 - signalPart(dbm))

    /** An angle for every dot: from its id, and moved along when another one is already there. */
    fun angles(list: List<Blip>): Map<String, Float> {
        val out = linkedMapOf<String, Float>(); val taken = mutableListOf<Pair<Float, Float>>()
        for (b in list.sortedBy { it.id }) {
            val r = distance(b.dbm); val first = ((b.id.hashCode() * 2654435761L ushr 8) and 0xffff) * 360f / 65536
            fun room(deg: Float): Float { val a = Math.toRadians(deg.toDouble()); return taken.minOfOrNull { hypot(it.first - r * cos(a).toFloat(), it.second - r * sin(a).toFloat()) } ?: 9f }
            val tries = (0 until 24).map { (first + (if (it % 2 == 0) 1 else -1) * ((it + 1) / 2) * 15f + 360) % 360 }
            val deg = tries.firstOrNull { room(it) >= 0.3f } ?: tries.maxByOrNull { room(it) }!!
            val a = Math.toRadians(deg.toDouble())
            taken += r * cos(a).toFloat() to r * sin(a).toFloat(); out[b.id] = deg
        }
        return out
    }
}

/** Turning around once: which side has the strongest signal? */
class Turn(private val each: Int) {
    private val sum = DoubleArray(PARTS); private val count = IntArray(PARTS)

    companion object {
        const val PARTS = 12
        /** With less than this between the best and the worst side it is only noise. */
        const val CLEAR = 3.0
        fun part(deg: Double) = (((deg % 360 + 360) % 360) / (360.0 / PARTS)).toInt() % PARTS
        /** -180 to 180. */
        fun between(from: Double, to: Double) = ((to - from) % 360 + 540) % 360 - 180

        fun words(rel: Double): String = when {
            abs(rel) <= 22.5 -> "Straight ahead"; abs(rel) <= 67.5 -> "Ahead, to the ${side(rel)}"; abs(rel) <= 112.5 -> "To the ${side(rel)}"
            abs(rel) <= 157.5 -> "Behind you, to the ${side(rel)}"; else -> "Behind you"
        }
        private fun side(rel: Double) = if (rel > 0) "right" else "left"
    }

    /** [deg] strongest side, with the signal there and on the other side; [clear] when they really differ. */
    class Found(val deg: Double, val best: Int, val worst: Int, val clear: Boolean)

    fun add(deg: Double, dbm: Int) { val p = part(deg); sum[p] += dbm; count[p]++ }
    fun done(p: Int) = count[p] >= each
    val share get() = (0 until PARTS).sumOf { min(count[it], each) }.toFloat() / (PARTS * each)
    fun value(p: Int): Double? = if (count[p] == 0) null else sum[p] / count[p]

    /** The direction of the first wave through all sides: one odd reading doesn't turn it. */
    fun found(): Found? {
        if ((0 until PARTS).any { !done(it) }) return null
        val v = DoubleArray(PARTS) { value(it)!! }; val mid = v.average(); var x = 0.0; var y = 0.0
        for (i in 0 until PARTS) { val a = Math.toRadians((i + 0.5) * 360 / PARTS); x += (v[i] - mid) * cos(a); y += (v[i] - mid) * sin(a) }
        val deg = (Math.toDegrees(atan2(y, x)) + 360) % 360; val high = 2 * sqrt(x * x + y * y) / PARTS
        return Found(deg, Math.round(mid + high).toInt(), Math.round(mid - high).toInt(), 2 * high >= CLEAR)
    }
}

/** The round dark screen, the same in the light and the dark look. */
abstract class Disc(c: Context) : Drawn(c) {
    protected val ink = type(R.color.ink, 12.5f, true).apply { color = 0xFFFFFFFF.toInt() }
    private val dim = type(R.color.ink, 11f).apply { color = 0xB3FFFFFF.toInt() }
    private val ring = pen(R.color.line, 1f).apply { color = 0x8C5A9BEA.toInt() }
    private val back = Paint(Paint.ANTI_ALIAS_FLAG); private var backFor = 0f
    private val white = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFFFFFF.toInt() }
    private val icon = androidx.appcompat.content.res.AppCompatResources.getDrawable(c, R.drawable.ic_router)?.mutate()?.apply { setTint(0xFF1F6FDB.toInt()) }
    protected val cx get() = width / 2f
    protected val cy get() = height / 2f
    protected val r get() = min(width, height) / 2f - 4 * dp

    override fun onMeasure(w: Int, h: Int) { val s = min(MeasureSpec.getSize(w), context.dp(420)); setMeasuredDimension(MeasureSpec.getSize(w), s) }

    protected fun disc(canvas: Canvas, marks: Boolean, near: Boolean = marks) {
        if (backFor != r) { backFor = r; back.shader = RadialGradient(cx, cy, r, 0xFF1C4F9A.toInt(), 0xFF0A1F42.toInt(), Shader.TileMode.CLAMP) }
        canvas.drawCircle(cx, cy, r, back)
        for (i in 1..4) canvas.drawCircle(cx, cy, r * i / 4, ring)
        if (marks) { if (near) canvas.drawText("near", cx, cy + r * 0.25f - 4 * dp, dim); canvas.drawText("far", cx, cy + r - 8 * dp, dim) }
    }

    protected fun router(canvas: Canvas, x: Float, y: Float, size: Float) {
        canvas.drawCircle(x, y, size, white); val s = (size * 0.6f).toInt()
        icon?.setBounds(x.toInt() - s, y.toInt() - s, x.toInt() + s, y.toInt() + s); icon?.draw(canvas)
    }

    protected fun you(canvas: Canvas) { canvas.drawCircle(cx, cy, 8 * dp, white); canvas.drawText("You", cx, cy + 25 * dp, ink) }
}

/** Dots around the middle, with the turning beam. [routerInside]: the router is the middle, otherwise the phone. */
class RadarView(c: Context, private val routerInside: Boolean, private val tapped: (Blip) -> Unit) : Disc(c) {
    private var list: List<Blip> = emptyList(); private var angles: Map<String, Float> = emptyMap()
    private val beam = Paint(Paint.ANTI_ALIAS_FLAG); private var beamFor = 0f
    private val dot = Paint(Paint.ANTI_ALIAS_FLAG); private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF0A1F42.toInt() }
    private var turning: ValueAnimator? = null

    fun set(l: List<Blip>) {
        list = l.sortedByDescending { it.dbm }.take(MOST); angles = Scatter.angles(list); invalidate()
        contentDescription = "Radar with ${l.size} dots. The list below says the same in words."
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (ValueAnimator.areAnimatorsEnabled()) turning = ValueAnimator.ofFloat(0f, 1f).apply { duration = ROUND; repeatCount = ValueAnimator.INFINITE; addUpdateListener { invalidate() }; start() }
    }
    override fun onDetachedFromWindow() { turning?.cancel(); turning = null; super.onDetachedFromWindow() }

    private fun place(b: Blip): Pair<Float, Float> {
        val a = Math.toRadians((angles[b.id] ?: 0f).toDouble()); val d = r * Scatter.distance(b.dbm)
        return cx + d * sin(a).toFloat() to cy - d * cos(a).toFloat()
    }

    override fun onDraw(canvas: Canvas) {
        disc(canvas, true, near = routerInside)
        val now = if (turning != null) SystemClock.uptimeMillis() % ROUND * 360f / ROUND else -1f
        if (now >= 0) {
            if (beamFor != r) { beamFor = r; beam.shader = SweepGradient(cx, cy, intArrayOf(0x004C9BFF, 0x004C9BFF, 0x884C9BFF.toInt()), floatArrayOf(0f, 0.84f, 1f)) }
            canvas.save(); canvas.rotate(now - 90, cx, cy); canvas.drawCircle(cx, cy, r, beam); canvas.restore()
        }
        if (routerInside) router(canvas, cx, cy, 19 * dp) else you(canvas)
        val used = mutableListOf(RectF(cx - 22 * dp, cy - 20 * dp, cx + 22 * dp, cy + 28 * dp), RectF(cx - 14 * dp, cy + r * 0.25f - 14 * dp, cx + 14 * dp, cy + r * 0.25f), RectF(cx - 10 * dp, cy + r - 18 * dp, cx + 10 * dp, cy + r))
        val at = list.map { it to place(it) }
        at.forEach { (_, p) -> used += RectF(p.first - 7 * dp, p.second - 7 * dp, p.first + 7 * dp, p.second + 7 * dp) }
        at.forEach { (b, p) ->
            val (x, y) = p; val color = COLORS[Level.of(b.dbm).bars - 1]
            // Lights up when the beam passes.
            val since = if (now < 0) 1f else ((now - (angles[b.id] ?: 0f) + 360) % 360) / 360
            dot.color = color; dot.alpha = (150 - 95 * since).toInt(); canvas.drawCircle(x, y, 12 * dp, dot)
            canvas.drawCircle(x, y, 7.5f * dp, edge); dot.alpha = 255; canvas.drawCircle(x, y, 5.5f * dp, dot)
        }
        // The weak ones first: they are what one looks for among the own devices.
        (if (routerInside) at.reversed() else at).forEach { (b, p) ->
            val text = if (b.name.length > 15) b.name.take(14) + "…" else b.name; val w = ink.measureText(text) / 2 + 2 * dp
            // Under the dot, above it, or only in the list when both are taken.
            for (y in listOf(p.second + 25 * dp, p.second - 16 * dp)) {
                // Inside the round screen: white on a white card can't be read.
                val far = maxOf(abs(y - 10 * dp - cy), abs(y + 2 * dp - cy)); val half = sqrt(maxOf(0f, r * r - far * far)) - w
                if (half < 0) continue
                val x = p.first.coerceIn(cx - half, cx + half)
                val box = RectF(x - w, y - 12 * dp, x + w, y + 4 * dp)
                if (box.bottom > height || box.top < 0 || used.any { RectF.intersects(it, box) }) continue
                used += box; canvas.drawText(text, x, y, ink); break
            }
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val hit = list.minByOrNull { val p = place(it); hypot(p.first - e.x, p.second - e.y) }?.takeIf { val p = place(it); hypot(p.first - e.x, p.second - e.y) < 26 * dp } ?: return false
        if (e.action == MotionEvent.ACTION_UP) { playSoundEffect(android.view.SoundEffectConstants.CLICK); tapped(hit) }
        return true
    }

    companion object {
        private const val ROUND = 4000L
        const val MOST = 24
        private val COLORS = intArrayOf(0xFFFF7A70.toInt(), 0xFFFFB340.toInt(), 0xFFA6E22E.toInt(), 0xFF4FD67A.toInt())
    }
}

/** The signal on every side of the person. Up is where the phone points now. */
class TurnView(c: Context) : Disc(c) {
    private var turn: Turn? = null; private var found: Turn.Found? = null; private var heading = 0.0
    private val area = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x806FB1FF.toInt() }
    private val border = pen(R.color.line, 2.5f).apply { color = 0xFF9CCBFF.toInt() }
    private val done = pen(R.color.line, 5f).apply { color = 0xFF4FD67A.toInt(); strokeCap = Paint.Cap.BUTT }
    private val way = pen(R.color.line, 4f).apply { color = 0xFFFFFFFF.toInt(); pathEffect = DashPathEffect(floatArrayOf(9 * dp, 8 * dp), 0f) }
    private val ahead = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFFFFFF.toInt() }

    fun set(turn: Turn?, found: Turn.Found?, heading: Double) { this.turn = turn; this.found = found; this.heading = heading; invalidate() }

    private fun at(deg: Double, d: Float): Pair<Float, Float> { val a = Math.toRadians(deg - heading); return cx + d * sin(a).toFloat() to cy - d * cos(a).toFloat() }

    override fun onDraw(canvas: Canvas) {
        disc(canvas, false)
        canvas.drawPath(Path().apply { moveTo(cx, cy - r + 9 * dp); lineTo(cx - 8 * dp, cy - r + 23 * dp); lineTo(cx + 8 * dp, cy - r + 23 * dp); close() }, ahead)
        val t = turn; val step = 360.0 / Turn.PARTS
        if (t != null) {
            val have = (0 until Turn.PARTS).mapNotNull { p -> t.value(p)?.let { p to it } }
            if (have.size > 2) {
                val low = have.minOf { it.second }; val span = maxOf(8.0, have.maxOf { it.second } - low); val shape = Path()
                have.forEachIndexed { i, (p, v) -> val (x, y) = at((p + 0.5) * step, r * (0.3 + 0.5 * (v - low) / span).toFloat()); if (i == 0) shape.moveTo(x, y) else shape.lineTo(x, y) }
                shape.close(); canvas.drawPath(shape, area); canvas.drawPath(shape, border)
            }
            if (found == null) { val b = r - 3 * dp; for (p in 0 until Turn.PARTS) if (t.done(p)) canvas.drawArc(cx - b, cy - b, cx + b, cy + b, (p * step - heading - 90 + 1).toFloat(), (step - 2).toFloat(), false, done) }
        }
        found?.takeIf { it.clear }?.let { f -> val (x, y) = at(f.deg, r * 0.8f); canvas.drawLine(cx, cy, x, y, way); router(canvas, x, y, 19 * dp) }
        you(canvas)
    }
}
