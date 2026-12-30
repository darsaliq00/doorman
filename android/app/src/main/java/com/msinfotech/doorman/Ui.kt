package com.msinfotech.doorman

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.core.content.ContextCompat
import com.google.android.material.button.MaterialButton
import com.google.android.material.button.MaterialButtonToggleGroup
import com.google.android.material.card.MaterialCardView
import com.google.android.material.color.MaterialColors
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout

/** Small helpers to build the settings-style screens in code. */
fun Context.dp(v: Int) = (v * resources.displayMetrics.density).toInt()

fun Context.attrColor(attr: Int) = MaterialColors.getColor(this, attr, 0)

fun Context.toast(msg: String) = Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()

fun LinearLayout.vertical(pad: Int = 0): LinearLayout = LinearLayout(context).apply {
    orientation = LinearLayout.VERTICAL
    setPadding(context.dp(pad), context.dp(pad), context.dp(pad), context.dp(pad))
}.also { addView(it) }

fun ViewGroup.sectionTitle(text: String): TextView = TextView(context).apply {
    this.text = text
    setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelLarge)
    setTextColor(context.attrColor(androidx.appcompat.R.attr.colorPrimary))
    setPadding(context.dp(8), context.dp(16), context.dp(8), context.dp(8))
}.also { addView(it) }

/**
 * A group of rows. Every row that can be tapped is a card of its own; a group
 * with only text (or a [tint]) is one card.
 */
fun ViewGroup.card(tint: Int? = null, block: LinearLayout.() -> Unit = {}): LinearLayout {
    val card = MaterialCardView(context).apply {
        layoutParams = ViewGroup.MarginLayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            .apply { bottomMargin = context.dp(8) }
        radius = context.dp(RADIUS).toFloat()
        strokeWidth = 0
        if (tint != null) setCardBackgroundColor(tint)
    }
    val inner = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    card.addView(inner)
    addView(card)
    inner.block()
    val rows = (0 until inner.childCount).map { inner.getChildAt(it) }
    if (tint == null && rows.any { it.tag == TILE }) {
        card.setCardBackgroundColor(android.graphics.Color.TRANSPARENT)
        rows.filter { it.tag == ROW }.forEach { (it as LinearLayout).asTile() }
        (rows.last().layoutParams as? ViewGroup.MarginLayoutParams)?.bottomMargin = 0
    }
    return inner
}

/** The blue card at the top of a page, for white text. */
fun ViewGroup.heroCard(block: LinearLayout.() -> Unit) {
    val inner = card(android.graphics.Color.TRANSPARENT, block)
    inner.setBackgroundResource(R.drawable.hero)
}

private const val RADIUS = 20
private const val TILE = "tile"
private const val ROW = "row"

/** Makes a row a card of its own, apart from the ones above and below it. */
fun LinearLayout.asTile(): LinearLayout = apply {
    if (tag == TILE) return@apply
    tag = TILE
    fun shape(color: Int) = android.graphics.drawable.GradientDrawable().apply {
        cornerRadius = context.dp(RADIUS).toFloat()
        setColor(color)
    }
    background = android.graphics.drawable.RippleDrawable(
        ColorStateList.valueOf(context.attrColor(androidx.appcompat.R.attr.colorControlHighlight)),
        shape(context.color(R.color.tile)), shape(android.graphics.Color.WHITE))
    setPadding(context.dp(16), context.dp(12), context.dp(14), context.dp(12))
    minimumHeight = context.dp(60)
    layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        .apply {
            // In a card the card has the margin; in a dialog the row needs its own.
            val side = if (parent?.parent is MaterialCardView) 0 else context.dp(16)
            val first = side > 0 && (parent as? ViewGroup)?.getChildAt(0) === this@asTile
            setMargins(side, if (first) context.dp(8) else 0, side, context.dp(8))
        }
}

/**
 * A dialog's list of choices, each a card of its own. A label's first line
 * is the title, the rest is smaller text under it.
 */
fun MaterialAlertDialogBuilder.setTiles(labels: Array<String>, onPick: (android.content.DialogInterface, Int) -> Unit): MaterialAlertDialogBuilder {
    val c = context
    // Icons for all choices or for none, so the texts line up.
    val icons = labels.map { RowIcon.of(it) }.takeIf { l -> l.all { it != null } }
    val adapter = object : android.widget.BaseAdapter() {
        override fun getCount() = labels.size
        override fun getItem(i: Int) = labels[i]
        override fun getItemId(i: Int) = i.toLong()
        override fun getView(i: Int, old: View?, parent: ViewGroup?): View =
            LinearLayout(c).apply {
                orientation = LinearLayout.VERTICAL
                row(labels[i].substringBefore('\n'), labels[i].substringAfter('\n', ""), icon = icons?.get(i)?.drawable).asTile()
            }
    }
    setAdapter(adapter) { d, i -> onPick(d, i) }
    return this
}

/** A row: title, optional subtitle, optional trailing text. With [onClick] it is a button. */
fun LinearLayout.row(
    title: String, subtitle: String? = null, trailing: String? = null,
    icon: Int? = null, onClick: (() -> Unit)? = null,
): LinearLayout {
    val row = LinearLayout(context).apply {
        tag = ROW
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(context.dp(16), context.dp(12), context.dp(16), context.dp(12))
        if (onClick != null) setOnClickListener { onClick() }
    }
    val drawable = icon ?: if (onClick != null) RowIcon.of(title)?.drawable else null
    if (drawable != null) row.addView(context.iconBadge(drawable))
    row.addView(context.rowTexts(title, subtitle))
    if (trailing != null) row.addView(TextView(context).apply {
        text = trailing
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelLarge)
        setTextColor(context.attrColor(androidx.appcompat.R.attr.colorPrimary))
        setPadding(context.dp(8), 0, 0, 0)
    })
    else if (onClick != null) row.addView(ImageView(context).apply {
        setImageResource(R.drawable.ic_m_chevron_right)
        imageTintList = ColorStateList.valueOf(context.color(R.color.ink_soft))
        alpha = 0.6f
        layoutParams = LinearLayout.LayoutParams(context.dp(20), context.dp(20)).apply { marginStart = context.dp(8) }
    })
    addView(row)
    if (onClick != null) row.asTile()
    return row
}

private fun Context.rowTexts(title: String, subtitle: String?) = LinearLayout(this).apply {
    orientation = LinearLayout.VERTICAL
    layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
    addView(TextView(context).apply {
        text = title
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleMedium)
    })
    if (!subtitle.isNullOrEmpty()) addView(TextView(context).apply {
        text = subtitle
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
        setTextColor(context.color(R.color.ink_soft))
        setPadding(0, context.dp(2), 0, 0)
    })
}

/** An icon on a soft round patch of its own colour. */
private fun Context.iconBadge(drawable: Int) = ImageView(this).apply {
    setImageResource(drawable)
    val tint = color(RowIcon.colorOf(drawable))
    imageTintList = ColorStateList.valueOf(tint)
    setBackgroundResource(R.drawable.bg_pill)
    backgroundTintList = ColorStateList.valueOf(androidx.core.graphics.ColorUtils.setAlphaComponent(tint, 34))
    setPadding(dp(9), dp(9), dp(9), dp(9))
    layoutParams = LinearLayout.LayoutParams(dp(40), dp(40)).apply { marginEnd = dp(14) }
}

fun LinearLayout.switchRow(title: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit): MaterialSwitch {
    val row = row(title, subtitle, icon = RowIcon.of(title)?.drawable)
    val sw = MaterialSwitch(context).apply { isChecked = checked }
    sw.setOnCheckedChangeListener { _, on -> onChange(on) }
    row.addView(sw, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        .apply { marginStart = context.dp(8) })
    row.setOnClickListener { if (sw.isEnabled) sw.toggle() }
    row.asTile()
    return sw
}

fun LinearLayout.buttons(vararg items: Pair<String, () -> Unit>, outlined: Boolean = false) {
    val bar = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(context.dp(12), context.dp(4), context.dp(12), context.dp(8))
    }
    items.forEachIndexed { i, (label, action) ->
        bar.addView(MaterialButton(context).apply {
            if (outlined || i > 0) {
                backgroundTintList = ColorStateList.valueOf(context.color(R.color.soft))
                setTextColor(context.color(R.color.on_soft))
            }
            text = label
            isAllCaps = false
            if (items.size > 1) setPadding(context.dp(8), paddingTop, context.dp(8), paddingBottom)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                .apply { if (i > 0) marginStart = context.dp(8) }
            setOnClickListener { action() }
        })
    }
    addView(bar)
}

/** Two choices side by side. */
fun LinearLayout.toggle(first: String, second: String, secondOn: Boolean, pick: (Boolean) -> Unit) = choose(listOf(first, second), if (secondOn) 1 else 0) { pick(it == 1) }

/** A few choices side by side. */
fun LinearLayout.choose(labels: List<String>, now: Int, pick: (Int) -> Unit) {
    val group = MaterialButtonToggleGroup(context).apply { isSingleSelection = true; isSelectionRequired = true }
    val ids = labels.map { label ->
        val b = MaterialButton(context, null, com.google.android.material.R.attr.materialButtonOutlinedStyle)
        b.id = View.generateViewId(); b.text = label; b.isAllCaps = false
        if (labels.size > 2) b.setPadding(context.dp(6), b.paddingTop, context.dp(6), b.paddingBottom)
        group.addView(b, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        b.id
    }
    group.check(ids[now])
    group.addOnButtonCheckedListener { _, id, on -> if (on) pick(ids.indexOf(id)) }
    addView(group, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
        .apply { setMargins(context.dp(14), context.dp(10), context.dp(14), context.dp(4)) })
}

fun LinearLayout.note(text: String): TextView = TextView(context).apply {
    this.text = text
    setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodySmall)
    alpha = 0.7f
    setPadding(context.dp(18), context.dp(4), context.dp(18), context.dp(12))
}.also { addView(it) }

fun LinearLayout.mono(text: String): TextView = TextView(context).apply {
    this.text = text
    typeface = Typeface.MONOSPACE
    textSize = 11f
    setPadding(context.dp(18), context.dp(6), context.dp(18), context.dp(14))
    setTextIsSelectable(true)
}.also { addView(it) }

/** A dialog with text fields; onOk gets the entered values in order. */
fun Context.formDialog(
    title: String, fields: List<Triple<String, String, Int>>, ok: String = "Save",
    message: String? = null, onOk: (List<String>) -> Unit,
) = formDialog(title, fields, ok, message, null, onOk)

/** The same, for a question that needs an answer: [no] when it is closed without one. */
fun Context.formDialogOr(title: String, fields: List<Triple<String, String, Int>>, no: () -> Unit, onOk: (List<String>) -> Unit) = formDialog(title, fields, "Sign in", null, no, onOk)

private fun Context.formDialog(title: String, fields: List<Triple<String, String, Int>>, ok: String, message: String?, no: (() -> Unit)?, onOk: (List<String>) -> Unit) {
    val box = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(22), dp(8), dp(22), 0)
        if (message != null) addView(TextView(context).apply {
            text = message
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
            setTextColor(context.color(R.color.ink_soft))
            setPadding(0, 0, 0, dp(12))
        })
    }
    val inputs = fields.map { (hint, value, type) ->
        val til = TextInputLayout(this).apply {
            this.hint = hint
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                .apply { bottomMargin = dp(8) }
            if (type and InputType.TYPE_TEXT_VARIATION_PASSWORD != 0)
                endIconMode = TextInputLayout.END_ICON_PASSWORD_TOGGLE
        }
        val et = TextInputEditText(til.context).apply {
            setText(value); inputType = type
            // Long text (a pasted config) scrolls inside the field instead of
            // making the window taller than the screen.
            if (type and InputType.TYPE_TEXT_FLAG_MULTI_LINE != 0) {
                minLines = 4; maxLines = 7; textSize = 13f; typeface = Typeface.MONOSPACE
                isVerticalScrollBarEnabled = true
                setOnTouchListener { v, e ->
                    v.parent.requestDisallowInterceptTouchEvent(e.actionMasked != android.view.MotionEvent.ACTION_UP)
                    false
                }
            }
        }
        til.addView(et)
        box.addView(til)
        et as EditText
    }
    MaterialAlertDialogBuilder(this)
        .setTitle(title)
        // Text and fields scroll together, so the buttons always stay on screen,
        // with the keyboard open too.
        .setView(android.widget.ScrollView(this).apply { addView(box) })
        .setPositiveButton(ok) { _, _ -> onOk(inputs.map { it.text.toString().trim() }) }
        .setNegativeButton("Cancel") { _, _ -> no?.invoke() }
        .setOnCancelListener { no?.invoke() }
        .show().window?.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
}

fun Context.confirm(title: String, message: String, ok: String, onOk: () -> Unit) {
    MaterialAlertDialogBuilder(this)
        .setTitle(title).setMessage(message)
        .setPositiveButton(ok) { _, _ -> onOk() }
        .setNegativeButton("Cancel", null)
        .show()
}

/** A message with only an OK button. */
fun Context.info(title: String, message: String) {
    MaterialAlertDialogBuilder(this).setTitle(title).setMessage(message).setPositiveButton("OK", null).show()
}

/** A colour of the app, as the look picked in Theme has it. */
fun Context.color(id: Int): Int = Look.attr(id)?.let { MaterialColors.getColorOrNull(this, it) } ?: ContextCompat.getColor(this, id)


fun View.gone() { visibility = View.GONE }

const val TEXT = InputType.TYPE_CLASS_TEXT
const val PASSWORD = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
const val NUMBER = InputType.TYPE_CLASS_NUMBER
const val IP = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
