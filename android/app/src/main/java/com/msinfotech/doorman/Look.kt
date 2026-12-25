package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatDelegate
import androidx.core.content.ContextCompat

/** How the app looks: light or dark, pitch black for AMOLED screens, and its colour. */
object Look {
    /** A colour to pick: [overlay] is laid over the theme, [color] shows it. */
    class Style(val id: String, val title: String, val overlay: Int?, val color: Int, val from: Int, val to: Int)

    val styles = listOf(
        Style("blue", "Blue", null, R.color.brand, R.color.hero_from, R.color.hero_to),
        Style("teal", "Teal", R.style.Look_Teal, R.color.teal_brand, R.color.teal_hero_from, R.color.teal_hero_to),
        Style("green", "Green", R.style.Look_Green, R.color.green_brand, R.color.green_hero_from, R.color.green_hero_to),
        Style("violet", "Violet", R.style.Look_Violet, R.color.violet_brand, R.color.violet_hero_from, R.color.violet_hero_to),
        Style("rose", "Rose", R.style.Look_Rose, R.color.rose_brand, R.color.rose_hero_from, R.color.rose_hero_to),
        Style("graphite", "Grey", R.style.Look_Graphite, R.color.graphite_brand, R.color.graphite_hero_from, R.color.graphite_hero_to))

    fun style(context: Context) = styles.firstOrNull { it.id == Prefs(context).lookStyle } ?: styles[0]

    enum class Mode(val title: String, val night: Int) {
        SYSTEM("System", AppCompatDelegate.MODE_NIGHT_FOLLOW_SYSTEM), LIGHT("Light", AppCompatDelegate.MODE_NIGHT_NO),
        DARK("Dark", AppCompatDelegate.MODE_NIGHT_YES), BLACK("Pitch black", AppCompatDelegate.MODE_NIGHT_YES)
    }

    fun mode(context: Context): Mode = Prefs(context).let { p ->
        when (p.nightMode) {
            AppCompatDelegate.MODE_NIGHT_NO -> Mode.LIGHT
            AppCompatDelegate.MODE_NIGHT_YES -> if (p.pitchBlack) Mode.BLACK else Mode.DARK
            else -> Mode.SYSTEM
        }
    }

    /** One line for the menu. */
    fun text(context: Context): String {
        val m = mode(context)
        return (if (m == Mode.SYSTEM) "Follows the phone" + if (Prefs(context).pitchBlack) ", pitch black" else "" else m.title) +
            " · " + style(context).title.lowercase()
    }

    fun dark(context: Context) = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

    /** Lay the picked look over a screen's theme, before it has content. */
    fun apply(context: Context) {
        if (Prefs(context).pitchBlack) context.theme.applyStyle(R.style.Look_Black, true)
        style(context).overlay?.let { context.theme.applyStyle(it, true) }
    }

    fun pick(a: MainActivity, mode: Mode) {
        val p = Prefs(a)
        if (mode == mode(a)) return
        p.nightMode = mode.night
        // Following the phone, or light: pitch black stays as it was, for the next time it's dark.
        if (mode == Mode.DARK || mode == Mode.BLACK) p.pitchBlack = mode == Mode.BLACK
        val was = dark(a)
        val willBe = if (mode == Mode.SYSTEM) dark(a.applicationContext) else mode != Mode.LIGHT
        AppCompatDelegate.setDefaultNightMode(mode.night)       // draws the open screens again if light and dark change
        if (was == willBe) a.recreate()
    }

    private val attrs = mapOf(
        R.color.page to R.attr.dmPage, R.color.tile to R.attr.dmTile, R.color.dialog to R.attr.dmDialog, R.color.line to R.attr.dmLine,
        R.color.brand to R.attr.dmBrand, R.color.brand_container to R.attr.dmBrandContainer,
        R.color.brand_on_container to R.attr.dmBrandOnContainer, R.color.on_brand to R.attr.dmOnBrand,
        R.color.soft to R.attr.dmSoft, R.color.on_soft to R.attr.dmOnSoft,
        R.color.hero_from to R.attr.dmHeroFrom, R.color.hero_to to R.attr.dmHeroTo)

    /** The theme's name for a colour that a look can change, or null. */
    fun attr(color: Int): Int? = attrs[color]
}

/** Router → Theme: small pictures of the app to pick from, and its colour. */
class LookPage(a: MainActivity) : SubPage(a) {
    override val title = RouterPage.LOOK
    override suspend fun load() {}

    override fun render(root: LinearLayout) {
        val picked = Look.mode(a)
        root.sectionTitle("Light or dark")
        root.card {
            addView(LinearLayout(context).apply {
                setPadding(a.dp(8), a.dp(14), a.dp(8), a.dp(12))
                Look.Mode.entries.forEach { m ->
                    addView(choice(LookPreview(context, m, Look.style(a), m == picked), m.title, m == picked) { Look.pick(a, m) },
                        LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                }
            })
        }
        if (picked == Look.Mode.SYSTEM) root.card {
            switchRow("Pitch black at night", "True black when the phone is dark. Saves battery on AMOLED screens.", Prefs(a).pitchBlack) { on ->
                Prefs(a).pitchBlack = on
                if (Look.dark(a)) a.recreate() else a.redraw()
            }
        }
        root.note(when (picked) {
            Look.Mode.SYSTEM -> "Changes together with the phone's own light and dark mode."
            Look.Mode.BLACK -> "Black pixels are off on an AMOLED screen, which saves battery."
            else -> "Stays like this, whatever the phone does."
        })

        root.sectionTitle("Colour")
        root.card {
            addView(LinearLayout(context).apply {
                setPadding(a.dp(6), a.dp(14), a.dp(6), a.dp(12))
                Look.styles.forEach { s ->
                    val on = s == Look.style(a)
                    addView(choice(Swatch(context, s, on), s.title, on) {
                        if (!on) { Prefs(a).lookStyle = s.id; a.recreate() }
                    }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                }
            })
        }
        root.note("Green, orange and red for devices and warnings stay the same in every colour.")

        root.sectionTitle("Winter")
        root.card {
            switchRow("Snow", "Falls over the app and gathers on the bar at the bottom", Snow.on(a)) { on -> Snow.set(a, on); a.redraw() }
        }
        root.note((if (Snow.on(a) && Prefs(a).snow == null) "Ends by itself after 6 January. " else "") + "No snow while the phone's battery saver is on.")
    }

    private fun choice(picture: View, name: String, on: Boolean, pick: () -> Unit) = LinearLayout(a).apply {
        orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL
        isClickable = true; isFocusable = true; isSelected = on
        contentDescription = name + if (on) ", picked" else ""
        setOnClickListener { pick() }
        addView(picture)
        addView(TextView(context).apply {
            text = name; gravity = Gravity.CENTER; maxLines = 1
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelMedium)
            setTextColor(if (on) a.color(R.color.brand) else a.color(R.color.ink_soft))
            setPadding(0, a.dp(8), 0, 0)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        })
    }
}

/** A small Doorman screen in one of the looks. "System" is half light, half dark. */
@SuppressLint("ViewConstructor")
private class LookPreview(context: Context, private val mode: Look.Mode, private val style: Look.Style, private val on: Boolean) : View(context) {
    private val dp = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val clip = Path()
    private val box = RectF()

    private class Colors(val page: Int, val tile: Int, val text: Int, val from: Int, val to: Int)

    /** The colours of the light or the dark theme, whichever is on now. */
    private fun colors(night: Boolean, black: Boolean): Colors {
        val c = context.createConfigurationContext(Configuration(resources.configuration).apply {
            uiMode = uiMode and Configuration.UI_MODE_NIGHT_MASK.inv() or if (night) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        })
        fun get(id: Int) = ContextCompat.getColor(c, id)
        return Colors(if (black) 0xFF000000.toInt() else get(R.color.page), if (black) 0xFF1B1E24.toInt() else get(R.color.tile),
            get(R.color.ink_soft), get(style.from), get(style.to))
    }

    private val looks = when (mode) {
        Look.Mode.LIGHT -> listOf(colors(false, false))
        Look.Mode.DARK -> listOf(colors(true, false))
        Look.Mode.BLACK -> listOf(colors(true, true))
        Look.Mode.SYSTEM -> listOf(colors(false, false), colors(true, Prefs(context).pitchBlack))
    }

    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension((66 * dp).toInt(), (108 * dp).toInt())

    override fun onDraw(canvas: Canvas) {
        val edge = 3 * dp
        box.set(edge, edge, width - edge, height - edge)
        clip.rewind(); clip.addRoundRect(box, 11 * dp, 11 * dp, Path.Direction.CW)
        canvas.save()
        canvas.clipPath(clip)
        screen(canvas, looks[0])
        if (looks.size > 1) {
            clip.rewind(); clip.moveTo(width.toFloat(), 0f); clip.lineTo(width.toFloat(), height.toFloat()); clip.lineTo(0f, height.toFloat()); clip.close()
            canvas.clipPath(clip)
            screen(canvas, looks[1])
        }
        canvas.restore()
        paint.shader = null
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = (if (on) 2.5f else 1f) * dp
        paint.color = context.color(if (on) R.color.brand else R.color.line)
        canvas.drawRoundRect(box, 11 * dp, 11 * dp, paint)
        paint.style = Paint.Style.FILL
    }

    private fun screen(canvas: Canvas, c: Colors) {
        fun bar(l: Float, t: Float, r: Float, b: Float, round: Float, color: Int) {
            paint.color = color
            canvas.drawRoundRect(l * dp, t * dp, r * dp, b * dp, round * dp, round * dp, paint)
        }
        paint.shader = null
        canvas.drawColor(c.page)
        bar(10f, 11f, 34f, 14f, 1.5f, c.text)
        paint.shader = LinearGradient(9 * dp, 20 * dp, 57 * dp, 44 * dp, c.from, c.to, Shader.TileMode.CLAMP)
        canvas.drawRoundRect(9 * dp, 20 * dp, 57 * dp, 44 * dp, 5 * dp, 5 * dp, paint)
        paint.shader = null
        bar(14f, 26f, 36f, 29f, 1.5f, 0xFFFFFFFF.toInt())
        bar(14f, 34f, 28f, 38f, 2f, 0x66FFFFFF); bar(30f, 34f, 44f, 38f, 2f, 0x66FFFFFF)
        for (y in listOf(49f, 67f, 85f)) {
            bar(9f, y, 57f, y + 14, 4.5f, c.tile)
            bar(13f, y + 4, 19f, y + 10, 3f, c.from)
            bar(23f, y + 5.5f, 45f, y + 8.5f, 1.5f, c.text)
        }
    }
}

/** A colour to pick: the blue card's gradient in it, with a ring around the picked one. */
@SuppressLint("ViewConstructor")
private class Swatch(context: Context, private val style: Look.Style, private val on: Boolean) : View(context) {
    private val dp = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension((44 * dp).toInt(), (44 * dp).toInt())

    override fun onDraw(canvas: Canvas) {
        val m = width / 2f
        paint.style = Paint.Style.FILL
        paint.shader = LinearGradient(0f, 0f, width.toFloat(), height.toFloat(), ContextCompat.getColor(context, style.from),
            ContextCompat.getColor(context, style.to), Shader.TileMode.CLAMP)
        canvas.drawCircle(m, m, (if (on) 15 else 18) * dp, paint)
        paint.shader = null
        if (!on) return
        paint.style = Paint.Style.STROKE; paint.strokeWidth = 2.5f * dp
        paint.color = ContextCompat.getColor(context, style.color)
        canvas.drawCircle(m, m, 19.5f * dp, paint)
    }
}
