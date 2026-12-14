package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * Data used per hour or per day: one bar each, download with upload on top.
 * Touching a bar shows its numbers through [onPick].
 */
@SuppressLint("ViewConstructor")
class UsageGraph(
    context: Context, private val points: List<JSONObject>, private val hourly: Boolean,
    private val onPick: (JSONObject) -> Unit,
) : View(context) {
    private val downPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.chart_down) }
    private val upPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.chart_up) }
    private val grid = Paint().apply { color = context.color(R.color.line); strokeWidth = 1f }
    private val band = Paint().apply { color = context.color(R.color.soft) }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.color(R.color.ink_soft)
        textSize = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 11f, resources.displayMetrics)
    }
    private var picked = -1

    private fun down(i: Int) = points[i].optLong("down")
    private fun up(i: Int) = points[i].optLong("up")

    /** A round step (1, 2 or 5 of KB, MB, GB...) so that two steps cover the tallest bar. */
    private val step: Double = run {
        val half = max(points.indices.maxOfOrNull { down(it) + up(it) } ?: 0L, 2048L) / 2.0
        val unit = 1024.0.pow(floor(ln(half) / ln(1024.0)))
        val x = half / unit
        val p = 10.0.pow(floor(log10(x)))
        unit * p * listOf(1.0, 2.0, 5.0, 10.0).first { it * p >= x - 1e-9 }
    }

    private fun tick(bytes: Double): String {
        val units = listOf("B", "KB", "MB", "GB", "TB")
        var v = bytes; var i = 0
        while (v >= 1000 && i < units.lastIndex) { v /= 1024; i++ }
        return (if (v < 10 && v % 1 > 0.05) "%.1f " else "%.0f ").format(v) + units[i]
    }

    private fun label(i: Int) = SimpleDateFormat(if (hourly) "HH:mm" else "d MMM", Locale.getDefault())
        .format(Date(points[i].optLong("t") * 1000))

    private val left = max(ink.measureText(tick(step)), ink.measureText(tick(step * 2))) + context.dp(8)

    override fun onDraw(canvas: Canvas) {
        if (points.isEmpty()) return
        val top = ink.textSize; val bottom = height - ink.textSize * 1.7f
        val h = bottom - top
        val slot = (width - left) / points.size
        if (picked >= 0) canvas.drawRect(left + picked * slot, top, left + (picked + 1) * slot, bottom, band)
        for (k in 0..2) {
            val y = bottom - h * k / 2
            canvas.drawLine(left, y, width.toFloat(), y, grid)
            val s = if (k == 0) "0" else tick(step * k)
            canvas.drawText(s, left - context.dp(8) - ink.measureText(s), y + ink.textSize * 0.35f, ink)
        }
        val bar = min(slot - context.dp(2), context.dp(24).toFloat()).coerceAtLeast(1f)
        val gap = context.dp(2).toFloat()
        val r = min(context.dp(4).toFloat(), bar / 2)
        for (i in points.indices) {
            if (down(i) + up(i) <= 0) continue
            val x = left + i * slot + (slot - bar) / 2
            // A little data still shows as a thin line.
            val dh = (h * down(i) / (step * 2)).toFloat().coerceAtLeast(context.dp(1).toFloat())
            val uh = (h * up(i) / (step * 2)).toFloat()
            val showUp = uh >= gap * 1.5f
            column(canvas, x, bottom - dh, x + bar, bottom, if (showUp) 0f else r, downPaint)
            if (showUp) column(canvas, x, bottom - dh - uh, x + bar, bottom - dh - gap, r, upPaint)
        }
        for (i in listOf(0, points.size / 2, points.size - 1)) {
            val s = label(i); val w = ink.measureText(s)
            canvas.drawText(s, (left + (i + 0.5f) * slot - w / 2).coerceIn(left, width - w), height - ink.textSize * 0.35f, ink)
        }
    }

    /** A bar with round corners at its end only. */
    private fun column(c: Canvas, l: Float, t: Float, r: Float, b: Float, radius: Float, p: Paint) {
        val rad = min(radius, b - t)
        if (rad <= 0f) { c.drawRect(l, t, r, b, p); return }
        c.drawPath(Path().apply {
            addRoundRect(RectF(l, t, r, b), floatArrayOf(rad, rad, rad, rad, 0f, 0f, 0f, 0f), Path.Direction.CW)
        }, p)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (points.isEmpty()) return false
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE -> {
                val i = ((e.x - left) / (width - left) * points.size).toInt().coerceIn(0, points.lastIndex)
                if (i != picked) {
                    // Sliding along the bars doesn't scroll the page.
                    if (e.actionMasked == MotionEvent.ACTION_MOVE) parent.requestDisallowInterceptTouchEvent(true)
                    picked = i; onPick(points[i]); invalidate()
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> parent.requestDisallowInterceptTouchEvent(false)
        }
        return true
    }

    companion object {
        private fun format(p: String, seconds: Long) = SimpleDateFormat(p, Locale.getDefault()).format(Date(seconds * 1000))

        /** Adds the graph with its line of numbers above and the legend below. */
        fun add(box: LinearLayout, points: List<JSONObject>, hourly: Boolean) {
            val c = box.context
            val down = points.sumOf { it.optLong("down") }; val up = points.sumOf { it.optLong("up") }
            val span = if (hourly) "Last 24 hours" else "Last 30 days"
            val head = TextView(c).apply {
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineSmall)
                setPadding(c.dp(18), c.dp(8), c.dp(18), 0)
            }
            val sub = TextView(c).apply {
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
                setTextColor(c.color(R.color.ink_soft))
                setPadding(c.dp(18), 0, c.dp(18), c.dp(8))
            }
            fun show(whenText: String, d: Long, u: Long) {
                head.text = formatBytes(d + u)
                sub.text = "$whenText · ↓ ${formatBytes(d)} ↑ ${formatBytes(u)}"
            }
            show(span, down, up)
            box.addView(head); box.addView(sub)
            val graph = UsageGraph(c, points, hourly) { p ->
                val t = p.optLong("t")
                show(if (hourly) format("EEE HH:mm", t) + "–" + format("HH:mm", t + 3600) else format("EEE d MMM", t),
                    p.optLong("down"), p.optLong("up"))
            }
            graph.contentDescription = "$span: ${formatBytes(down)} downloaded, ${formatBytes(up)} uploaded"
            box.addView(graph, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, c.dp(170)).apply {
                marginStart = c.dp(14); marginEnd = c.dp(16)
            })
            box.addView(legend(c))
        }

        private fun legend(c: Context) = LinearLayout(c).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(c.dp(18), c.dp(8), c.dp(18), c.dp(6))
            for ((name, color) in listOf("Download" to R.color.chart_down, "Upload" to R.color.chart_up)) {
                addView(View(c).apply {
                    setBackgroundResource(R.drawable.bg_pill)
                    backgroundTintList = ColorStateList.valueOf(c.color(color))
                }, LinearLayout.LayoutParams(c.dp(10), c.dp(10)))
                addView(TextView(c).apply {
                    text = name
                    setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodySmall)
                    setPadding(c.dp(6), 0, c.dp(16), 0)
                })
            }
        }
    }
}
