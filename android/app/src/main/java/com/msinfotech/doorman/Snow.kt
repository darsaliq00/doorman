package com.msinfotech.doorman

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.os.PowerManager
import android.view.View
import android.view.ViewGroup
import java.time.LocalDate
import java.time.Month
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.sin
import kotlin.random.Random

/**
 * Snow over the main screen, which gathers on the bar at the bottom
 * (Router → Theme → Snow). By itself it falls in December and the first days
 * of January; the switch turns it off for good, or on at any time of the year.
 */
object Snow {
    fun season(day: LocalDate = LocalDate.now()) = day.month == Month.DECEMBER || day.month == Month.JANUARY && day.dayOfMonth <= 6

    fun on(context: Context) = Prefs(context).snow ?: season()

    fun set(a: MainActivity, on: Boolean) {
        // The same as without a choice: then it also ends by itself after the season.
        Prefs(a).snow = if (on == season()) null else on
        show(a)
    }

    /** Put the snow over the screen, or take it away. */
    fun show(a: MainActivity) {
        val root = a.findViewById<ViewGroup>(android.R.id.content)
        val old = root.findViewWithTag<View>(TAG)
        if (!on(a)) { old?.let { root.removeView(it) }; return }
        if (old == null) root.addView(SnowView(a, a.findViewById(R.id.nav)).apply { tag = TAG },
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    private const val TAG = "snow"
}

/** Falls in front of everything and takes no touches. [ground] is what the snow stays on. */
@SuppressLint("ViewConstructor")
private class SnowView(context: Context, private val ground: View) : View(context) {
    private class Flake(var x: Float, var y: Float, val size: Float, val speed: Float, val sway: Float, var phase: Float, val star: Boolean)

    private val dp = resources.displayMetrics.density
    private val power = context.getSystemService(PowerManager::class.java)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.snow); strokeCap = Paint.Cap.ROUND }
    private val lying = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = context.color(R.color.snow_lying) }
    private val shape = Path()
    private var flakes = emptyArray<Flake>()
    private var last = 0L
    private var asked = 0L
    private var rest = false
    private val at = IntArray(2)

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    /** No snow with battery saver, or where the phone's animations are turned off. */
    private fun resting(now: Long): Boolean {
        if (asked == 0L || now - asked > 2_000_000_000) { asked = now; rest = power.isPowerSaveMode || !ValueAnimator.areAnimatorsEnabled() }
        return rest
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        // As thick on a tablet as on a phone: one flake for every 90 x 90 dp.
        val n = (w / dp * (h / dp) / 8100).toInt().coerceIn(20, 140)
        flakes = Array(n) { flake(w, Random.nextFloat() * h * 0.8f) }
        val columns = (w / (STEP * dp)).toInt() + 2
        if (heights.size != columns) heights = FloatArray(columns)
    }

    /** Small ones are far away: slower and paler. */
    private fun flake(w: Int, y: Float): Flake {
        val near = Random.nextFloat()
        return Flake(Random.nextFloat() * w, y, (1.1f + 1.7f * near) * dp, (24 + 34 * near) * dp, (5 + 12 * Random.nextFloat()) * dp,
            Random.nextFloat() * 6.28f, near > 0.8f)
    }

    override fun onDraw(canvas: Canvas) {
        val now = System.nanoTime()
        if (resting(now)) { last = 0; postInvalidateDelayed(5000); return }
        // After a pause it goes on where it was.
        val s = if (last == 0L) 0f else min((now - last) / 1e9f, 0.1f)
        last = now
        ground.getLocationInWindow(at); val groundY = at[1]
        getLocationInWindow(at); val floor = (groundY - at[1]).toFloat()

        for (i in flakes.indices) {
            val f = flakes[i]
            f.phase += s * 1.3f
            f.x += cos(f.phase) * f.sway * s
            f.y += f.speed * s
            val c = (f.x / (STEP * dp)).toInt()
            if (f.y >= floor - heights[c.coerceIn(0, heights.size - 1)] * dp) { land(c, f.size / dp); flakes[i] = flake(width, -4 * dp) }
        }
        for (f in flakes) {
            paint.alpha = (110 + 45 * f.size / dp).toInt().coerceAtMost(235)
            if (f.star) star(canvas, f) else canvas.drawCircle(f.x, f.y, f.size, paint)
        }
        drawLying(canvas, floor)
        postInvalidateDelayed(12)       // 60 pictures a second are enough, also on a 120 Hz screen
    }

    private fun star(canvas: Canvas, f: Flake) {
        paint.strokeWidth = 1.1f * dp
        val r = f.size * 1.5f
        for (i in 0..2) {
            val a = f.phase * 0.4f + i * PI.toFloat() / 3
            canvas.drawLine(f.x - cos(a) * r, f.y - sin(a) * r, f.x + cos(a) * r, f.y + sin(a) * r, paint)
        }
    }

    /** A flake leaves a small heap, lower where much lies already; steep edges slide down. */
    private fun land(column: Int, size: Float) {
        for (i in column - 4..column + 4) if (i in heights.indices) {
            val d = (i - column) / 2f
            heights[i] += 0.5f * size * exp(-d * d) * (1 - heights[i] / DEEPEST).coerceAtLeast(0f)
        }
        for (i in column - 8..column + 8) if (i in heights.indices && i + 1 in heights.indices) {
            val d = heights[i] - heights[i + 1]
            if (abs(d) > STEEP) { val move = (abs(d) - STEEP) / 2 * if (d > 0) 1 else -1; heights[i] -= move; heights[i + 1] += move }
        }
    }

    private fun drawLying(canvas: Canvas, floor: Float) {
        val w = STEP * dp
        shape.rewind(); shape.moveTo(0f, floor)
        shape.lineTo(0f, floor - heights[0] * dp)
        for (i in 1 until heights.size) {
            // Through the middle between two columns, so the top is round.
            val y0 = floor - heights[i - 1] * dp; val y1 = floor - heights[i] * dp
            shape.quadTo((i - 1) * w, y0, (i - 0.5f) * w, (y0 + y1) / 2)
        }
        shape.lineTo(heights.size * w, floor); shape.close()
        canvas.drawPath(shape, lying)
    }

    companion object {
        private const val STEP = 4f          // dp between two columns
        private const val DEEPEST = 11f      // dp
        private const val STEEP = 0.9f       // dp from one column to the next

        /** How deep it lies, in dp. Kept while the app runs, so picking another theme doesn't clear it. */
        private var heights = FloatArray(1)
    }
}
