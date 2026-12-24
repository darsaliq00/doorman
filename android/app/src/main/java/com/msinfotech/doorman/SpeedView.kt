package com.msinfotech.doorman

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.os.SystemClock
import android.util.AttributeSet
import android.view.View
import android.view.animation.DecelerateInterpolator
import androidx.core.graphics.ColorUtils
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** The last speeds of every device, for the waves behind the numbers. Filled by each answer from the router. */
object SpeedLog {
    private const val HOME = ""           // everything together
    const val KEEP = 18
    private const val BUSY = 2_000L       // bit/s; less is only background chatter

    private val log = HashMap<String, ArrayDeque<Rate>>()
    private var router: String? = null
    private var at = 0L

    /** Goes up with each reading. */
    @Volatile var count = 0; private set

    @Synchronized fun add(from: String?, rates: Map<String, Rate>) {
        val now = SystemClock.elapsedRealtime()
        if (from != router || now - at > 30_000) log.clear()        // another router, or too long ago to belong together
        val again = now - at < 1_000 && log.isNotEmpty()            // two pages asked at the same moment
        router = from; at = now
        val all = rates + (HOME to Rate(rates.values.sumOf { it.down }, rates.values.sumOf { it.up }))
        for (k in log.keys + all.keys) {
            val l = log.getOrPut(k) { ArrayDeque() }
            if (again && l.isNotEmpty()) l.removeLast()
            l.addLast(all[k] ?: Rate(0, 0))
            while (l.size > KEEP) l.removeFirst()
        }
        count++
    }

    /** Oldest first. [mac] null: the whole home. */
    @Synchronized fun of(mac: String?): List<Rate> = log[mac ?: HOME]?.toList().orEmpty()

    /** Whether it did something in the last minute or so. */
    fun busy(mac: String) = of(mac).any { it.down >= BUSY || it.up >= BUSY }
}

/**
 * Live speed the Doorman way: a capsule in two halves, download and upload,
 * next to each other or in a list on top of each other, each with its last
 * minute as a soft wave behind the number. In the colours
 * of the data graphs, or white on the blue cards ([onBlue]).
 */
class SpeedView @JvmOverloads constructor(context: Context, attrs: AttributeSet? = null) : View(context, attrs) {
    var onBlue = false
        set(v) { field = v; invalidate() }
    /** In dp, and sp for the texts: the capsule's height, its ends, the triangle, the space after it, the number and its unit. */
    enum class Size(val tall: Int, val pad: Int, val mark: Int, val space: Int, val number: Float, val unit: Float) {
        ROW(20, 8, 6, 4, 11f, 9f), TOP(26, 10, 7, 5, 13f, 10.5f), HOME(34, 13, 9, 5, 17f, 12f)
    }

    /** [Size.ROW] in a list, with download over upload, [Size.TOP] at the top of a page, [Size.HOME] on Home. */
    var size = Size.ROW
        set(v) { field = v; requestLayout() }

    private inner class Half(val tint: Int, val down: Boolean) {
        var number = "0"; var unit = "kbps"
        var points = FloatArray(0)
        var width = 0f

        fun set(readings: List<Rate>) {
            val speeds = readings.map { if (down) it.down else it.up }
            val now = speeds.lastOrNull() ?: 0L
            speedParts(now).let { (n, u) -> number = n; unit = u }
            // Against its own highest, so a wave shows on slow and fast lines; under 1 Mbps it stays low.
            val top = maxOf(speeds.maxOrNull() ?: 0L, 1_000_000L).toFloat()
            points = FloatArray(SpeedLog.KEEP) { i -> speeds.getOrNull(speeds.size - SpeedLog.KEEP + i)?.let { sqrt(it / top) } ?: 0f }
        }
    }

    private val download = Half(context.color(R.color.chart_down), true)
    private val upload = Half(context.color(R.color.chart_up), false)
    private val halves = listOf(download, upload)

    private val dp = resources.displayMetrics.density
    private val sp = resources.displayMetrics.scaledDensity
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val bold = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        fontFeatureSettings = "tnum"        // digits of one width: nothing jumps
    }
    private val light = Paint(Paint.ANTI_ALIAS_FLAG)
    private val shape = Path()
    private val wave = Path()

    private var seen = -1
    private var fit = 1f              // smaller where there's too little room
    private var slide = 0f            // 1: the newest reading is still outside, 0: it's in
    private var animator: ValueAnimator? = null

    /** Show the newest speed of a device, or of the whole home. */
    fun show(mac: String?) {
        val now = SpeedLog.count
        if (now == seen) return
        val first = seen < 0
        seen = now
        val readings = SpeedLog.of(mac)
        halves.forEach { it.set(readings) }
        contentDescription = "Download ${download.number} ${download.unit}, upload ${upload.number} ${upload.unit}"
        requestLayout(); invalidate()
        animator?.cancel()
        if (first || !isAttachedToWindow) { slide = 0f; return }
        animator = ValueAnimator.ofFloat(1f, 0f).apply {
            duration = 700; interpolator = DecelerateInterpolator()
            addUpdateListener { slide = it.animatedValue as Float; invalidate() }
            start()
        }
    }

    override fun onDetachedFromWindow() {
        animator?.cancel(); slide = 0f
        super.onDetachedFromWindow()
    }

    private val stacked get() = size == Size.ROW
    private val gap get() = 3 * dp
    private val pad get() = size.pad * dp
    private val mark get() = size.mark * dp
    private val space get() = size.space * dp

    private fun sizes() {
        bold.textSize = size.number * sp
        light.textSize = size.unit * sp
    }

    override fun onMeasure(widthSpec: Int, heightSpec: Int) {
        sizes()
        for (h in halves) {
            val text = bold.measureText(h.number) + light.measureText(h.unit)
            // Room for "88.8 Mbps", so the capsule keeps its size most of the time.
            h.width = pad * 2 + mark + space + 3 * dp + maxOf(text, bold.measureText("88.8") + light.measureText("Mbps"))
        }
        if (stacked) halves.maxOf { it.width }.let { w -> halves.forEach { it.width = w } }
        val wanted = if (stacked) download.width else download.width + gap + upload.width
        val room = if (MeasureSpec.getMode(widthSpec) == MeasureSpec.UNSPECIFIED) wanted else MeasureSpec.getSize(widthSpec).toFloat()
        fit = (room / wanted).coerceIn(0.5f, 1f)
        val half = maxOf(size.tall * dp, bold.textSize * 1.2f + 6 * dp)
        setMeasuredDimension((wanted * fit).roundToInt(), ((if (stacked) half * 2 + gap else half) * fit).roundToInt())
    }

    override fun onDraw(canvas: Canvas) {
        sizes()
        canvas.save()
        canvas.scale(fit, fit)
        val height = if (stacked) (this.height / fit - gap) / 2 else this.height / fit
        for (h in halves) {
            draw(canvas, h, height)
            if (stacked) canvas.translate(0f, height + gap) else canvas.translate(h.width + gap, 0f)
        }
        canvas.restore()
    }

    private fun draw(canvas: Canvas, h: Half, height: Float) {
        val tint = if (onBlue) Color.WHITE else h.tint
        // Round outside, almost straight where the halves meet.
        val r = height / 2; val s = 5 * dp
        shape.rewind()
        shape.addRoundRect(0f, 0f, h.width, height, when {
            stacked && h.down -> floatArrayOf(r, r, r, r, s, s, s, s)
            stacked -> floatArrayOf(s, s, s, s, r, r, r, r)
            h.down -> floatArrayOf(r, r, s, s, s, s, r, r)
            else -> floatArrayOf(s, s, r, r, r, r, s, s)
        }, Path.Direction.CW)
        paint.color = ColorUtils.setAlphaComponent(tint, if (onBlue) 38 else 30)
        canvas.drawPath(shape, paint)

        // One reading more than fits: it slides out on the left while the newest comes in.
        val step = h.width / (h.points.size - 2).coerceAtLeast(1)
        wave.rewind()
        wave.moveTo(-step * 2, height)
        var px = 0f; var py = 0f
        h.points.forEachIndexed { i, v ->
            val x = h.width - (h.points.size - 1 - i - slide) * step
            val y = height - v * height * 0.72f
            // Through the middles between readings, bent towards the readings: soft, without steps.
            if (i == 0) wave.lineTo(x, y) else wave.quadTo(px, py, (px + x) / 2, (py + y) / 2)
            px = x; py = y
        }
        wave.lineTo(px, py)
        wave.lineTo(h.width + step, py); wave.lineTo(h.width + step, height); wave.close()
        wave.op(shape, Path.Op.INTERSECT)
        paint.color = ColorUtils.setAlphaComponent(tint, if (onBlue) 60 else 62)
        canvas.drawPath(wave, paint)

        paint.color = tint
        triangle(canvas, paint, pad + mark / 2, height / 2, mark, h.down)
        val base = height / 2 - (bold.ascent() + bold.descent()) / 2
        val at = pad + mark + space
        bold.color = if (onBlue) Color.WHITE else context.color(R.color.ink)
        light.color = if (onBlue) ColorUtils.setAlphaComponent(Color.WHITE, 215) else context.color(R.color.ink_soft)
        canvas.drawText(h.number, at, base, bold)
        canvas.drawText(h.unit, at + bold.measureText(h.number) + 3 * dp, base, light)
    }

    companion object {
        private val corner = Path()

        /** Doorman's mark for download (down) and upload (up), with its middle at [x], [y]. */
        fun triangle(canvas: Canvas, paint: Paint, x: Float, y: Float, size: Float, down: Boolean) {
            val w = size / 2; val h = size * 0.38f * (if (down) 1 else -1)
            corner.rewind()
            corner.moveTo(x - w, y - h); corner.lineTo(x + w, y - h); corner.lineTo(x, y + h); corner.close()
            canvas.drawPath(corner, paint)
        }
    }
}

/** A speed as its number and unit: "2.6" and "Mbps". */
fun speedParts(bps: Long): Pair<String, String> = when {
    bps >= 1_000_000_000 -> "%.2f".format(bps / 1e9) to "Gbps"
    bps >= 99_950_000 -> "%.0f".format(bps / 1e6) to "Mbps"
    bps >= 999_500 -> "%.1f".format(bps / 1e6) to "Mbps"
    else -> "%.0f".format(bps / 1e3) to "kbps"
}
