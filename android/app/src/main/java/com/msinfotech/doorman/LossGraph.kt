package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.view.View
import org.json.JSONObject

/** One bar per minute: height = pings lost (to ISP or internet, whichever is worse). */
@SuppressLint("ViewConstructor")
class LossGraph(context: Context, private val minutes: List<JSONObject>) : View(context) {
    private val ok = Paint().apply { color = context.color(R.color.approved_bg) }
    private val bad = Paint().apply { color = context.color(R.color.blocked) }
    private val warn = Paint().apply { color = context.color(R.color.waiting) }

    override fun onDraw(canvas: Canvas) {
        if (minutes.isEmpty()) return
        val w = width.toFloat() / minutes.size
        val h = height.toFloat()
        minutes.forEachIndexed { i, m ->
            val lost = maxOf(m.optJSONObject("isp")?.optInt("lost") ?: 0, m.optJSONObject("net")?.optInt("lost") ?: 0)
            val x = i * w
            if (lost == 0) {
                canvas.drawRect(x, h - h * 0.08f, x + w * 0.85f, h, ok)
            } else {
                val bh = (h * (0.25f + 0.75f * minOf(lost, 10) / 10f))
                canvas.drawRect(x, h - bh, x + w * 0.85f, h, if (lost >= 3) bad else warn)
            }
        }
    }
}
