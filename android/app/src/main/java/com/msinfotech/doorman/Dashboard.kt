package com.msinfotech.doorman

import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.card.MaterialCardView
import org.json.JSONObject

/** Small building blocks for the compact Home dashboard. */

/** A status dot; [blink] makes it pulse like a router LED. */
fun Context.statusDot(color: Int, blink: Boolean, sizeDp: Int = 10): View = View(this).apply {
    setBackgroundResource(R.drawable.dot)
    backgroundTintList = ColorStateList.valueOf(color)
    layoutParams = LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp))
    if (blink) ObjectAnimator.ofFloat(this, "alpha", 1f, 0.25f).apply {
        duration = 900; repeatMode = ValueAnimator.REVERSE; repeatCount = ValueAnimator.INFINITE; start()
    }
}

/**
 * A grid of small tiles, [cols] per row. Each tile: a big value, a small
 * label, an optional accent colour, and a tap action.
 */
class Tile(val value: String, val label: String, val accent: Int? = null, val onClick: (() -> Unit)? = null)

fun LinearLayout.tiles(tiles: List<Tile>, cols: Int = 3) {
    val c = context
    tiles.chunked(cols).forEach { rowTiles ->
        val row = LinearLayout(c).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, 0, 0, 0)
        }
        rowTiles.forEach { t ->
            val card = MaterialCardView(c).apply {
                radius = c.dp(20).toFloat(); strokeWidth = 0; cardElevation = 0f
                setCardBackgroundColor(c.attrColor(com.google.android.material.R.attr.colorSurfaceContainer))
                isClickable = t.onClick != null
                t.onClick?.let { f -> setOnClickListener { f() } }
            }
            val box = LinearLayout(c).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(c.dp(14), c.dp(14), c.dp(12), c.dp(14))
                minimumHeight = c.dp(92)
            }
            box.addView(TextView(c).apply {
                text = t.value; maxLines = 1
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleLarge)
                t.accent?.let { setTextColor(it) }
            })
            box.addView(TextView(c).apply {
                text = t.label; maxLines = 2
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelMedium)
                alpha = 0.75f
            })
            card.addView(box)
            row.addView(card, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                setMargins(c.dp(4), c.dp(4), c.dp(4), c.dp(4))
            })
        }
        // Keep tile widths equal on a short last row.
        repeat(cols - rowTiles.size) { row.addView(View(c), LinearLayout.LayoutParams(0, 1, 1f)) }
        addView(row)
    }
}

/**
 * Ping over the last minutes: the line is the average ping to the internet
 * each minute (scale on the left), red bars are minutes that lost packets
 * (taller = more lost). Times run along the bottom.
 */
class PingGraph(context: Context, private val minutes: List<JSONObject>) : View(context) {
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.attrColor(androidx.appcompat.R.attr.colorPrimary); style = Paint.Style.STROKE
        strokeWidth = context.dp(2).toFloat(); strokeJoin = Paint.Join.ROUND
    }
    private val loss = Paint().apply { color = context.color(R.color.blocked); alpha = 170 }
    private val grid = Paint().apply { color = context.attrColor(com.google.android.material.R.attr.colorOutlineVariant); strokeWidth = 1f }
    private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = context.attrColor(com.google.android.material.R.attr.colorOnSurfaceVariant)
        textSize = context.dp(10).toFloat()
    }

    override fun onDraw(canvas: Canvas) {
        if (minutes.isEmpty()) return
        val left = label.measureText("000 ms") + context.dp(6)
        val bottom = height - label.textSize - context.dp(4)
        val w = width - left
        val pings = minutes.map { it.optJSONObject("net")?.optDouble("avg") ?: 0.0 }
        val top = maxOf(20.0, (pings.maxOrNull() ?: 0.0) * 1.15)
        // Scale: 0, half, top.
        for (f in listOf(0.0, 0.5, 1.0)) {
            val y = bottom - (bottom - label.textSize) * f.toFloat()
            canvas.drawLine(left, y, width.toFloat(), y, grid)
            canvas.drawText("%.0f ms".format(top * f), 0f, y + label.textSize / 3, label)
        }
        val step = w / maxOf(1, minutes.size - 1)
        // Lost packets: red bars from the bottom.
        minutes.forEachIndexed { i, m ->
            val lost = maxOf(m.optJSONObject("isp")?.optInt("lost") ?: 0, m.optJSONObject("net")?.optInt("lost") ?: 0)
            if (lost > 0) {
                val hgt = (bottom - label.textSize) * minOf(1f, 0.15f + lost / 20f)
                val x = left + i * step
                canvas.drawRect(x - step / 2 - 1, bottom - hgt, x + step / 2 + 1, bottom, loss)
            }
        }
        val path = Path()
        pings.forEachIndexed { i, p ->
            val x = left + i * step
            val y = bottom - ((p / top) * (bottom - label.textSize)).toFloat()
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        canvas.drawPath(path, line)
        // Times: first and last minute.
        val fmt = java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault())
        val t0 = fmt.format(java.util.Date(minutes.first().optLong("time") * 1000))
        val t1 = fmt.format(java.util.Date(minutes.last().optLong("time") * 1000))
        canvas.drawText(t0, left, height.toFloat() - context.dp(2), label)
        canvas.drawText(t1, width - label.measureText(t1), height.toFloat() - context.dp(2), label)
    }
}

/** "ping line · lost packets" legend under the graph. */
fun LinearLayout.pingLegend() {
    val c = context
    val row = LinearLayout(c).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(c.dp(18), 0, c.dp(18), c.dp(6)) }
    fun item(color: Int, text: String, bar: Boolean) {
        row.addView(View(c).apply { setBackgroundColor(color) }, LinearLayout.LayoutParams(c.dp(if (bar) 8 else 14), c.dp(if (bar) 10 else 3)).apply { marginEnd = c.dp(6) })
        row.addView(TextView(c).apply {
            this.text = text; setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelSmall)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { marginEnd = c.dp(14) })
    }
    item(c.attrColor(androidx.appcompat.R.attr.colorPrimary), "ping to the internet", false)
    item(c.color(R.color.blocked), "minutes with lost packets", true)
    addView(row)
}
