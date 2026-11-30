package com.msinfotech.doorman

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.text.InputType
import android.util.TypedValue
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
    setPadding(context.dp(8), context.dp(18), context.dp(8), context.dp(6))
}.also { addView(it) }

/** A rounded card holding a vertical list of rows. */
fun ViewGroup.card(tint: Int? = null, block: LinearLayout.() -> Unit = {}): LinearLayout {
    val card = MaterialCardView(context).apply {
        layoutParams = ViewGroup.MarginLayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            .apply { bottomMargin = context.dp(10) }
        radius = context.dp(18).toFloat()
        strokeWidth = 0
        if (tint != null) setCardBackgroundColor(tint)
    }
    val inner = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    card.addView(inner)
    addView(card)
    inner.block()
    return inner
}

/** A tappable row: title, optional subtitle, optional trailing text. */
fun LinearLayout.row(
    title: String, subtitle: String? = null, trailing: String? = null,
    icon: Int? = null, onClick: (() -> Unit)? = null,
): LinearLayout {
    val row = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(context.dp(18), context.dp(14), context.dp(18), context.dp(14))
        minimumHeight = context.dp(56)
        if (onClick != null) {
            val tv = TypedValue()
            context.theme.resolveAttribute(android.R.attr.selectableItemBackground, tv, true)
            setBackgroundResource(tv.resourceId)
            setOnClickListener { onClick() }
        }
    }
    if (icon != null) row.addView(ImageView(context).apply {
        setImageResource(icon)
        imageTintList = ColorStateList.valueOf(context.attrColor(androidx.appcompat.R.attr.colorPrimary))
        layoutParams = LinearLayout.LayoutParams(context.dp(24), context.dp(24)).apply { marginEnd = context.dp(16) }
    })
    val texts = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
    }
    texts.addView(TextView(context).apply {
        text = title
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyLarge)
    })
    if (!subtitle.isNullOrEmpty()) texts.addView(TextView(context).apply {
        text = subtitle
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
        alpha = 0.75f
    })
    row.addView(texts)
    if (trailing != null) row.addView(TextView(context).apply {
        text = trailing
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelLarge)
        setTextColor(context.attrColor(androidx.appcompat.R.attr.colorPrimary))
        setPadding(context.dp(8), 0, 0, 0)
    })
    addView(row)
    return row
}

fun LinearLayout.switchRow(title: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit): MaterialSwitch {
    val row = row(title, subtitle)
    val sw = MaterialSwitch(context).apply { isChecked = checked }
    sw.setOnCheckedChangeListener { _, on -> onChange(on) }
    row.addView(sw)
    row.setOnClickListener { sw.toggle() }
    return sw
}

fun LinearLayout.buttons(vararg items: Pair<String, () -> Unit>, outlined: Boolean = false) {
    val bar = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(context.dp(14), context.dp(4), context.dp(14), context.dp(12))
    }
    items.forEachIndexed { i, (label, action) ->
        val style = if (outlined || i > 0) com.google.android.material.R.attr.materialButtonOutlinedStyle
                    else com.google.android.material.R.attr.materialButtonStyle
        bar.addView(MaterialButton(context, null, style).apply {
            text = label
            isAllCaps = false
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                .apply { if (i > 0) marginStart = context.dp(8) }
            setOnClickListener { action() }
        })
    }
    addView(bar)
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
) {
    val box = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(22), dp(8), dp(22), 0)
    }
    val inputs = fields.map { (hint, value, type) ->
        val til = TextInputLayout(this).apply {
            this.hint = hint
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                .apply { bottomMargin = dp(8) }
            if (type and InputType.TYPE_TEXT_VARIATION_PASSWORD != 0)
                endIconMode = TextInputLayout.END_ICON_PASSWORD_TOGGLE
        }
        val et = TextInputEditText(til.context).apply { setText(value); inputType = type }
        til.addView(et)
        box.addView(til)
        et as EditText
    }
    MaterialAlertDialogBuilder(this)
        .setTitle(title)
        .apply { if (message != null) setMessage(message) }
        .setView(box)
        .setPositiveButton(ok) { _, _ -> onOk(inputs.map { it.text.toString().trim() }) }
        .setNegativeButton("Cancel", null)
        .show()
}

fun Context.confirm(title: String, message: String, ok: String, onOk: () -> Unit) {
    MaterialAlertDialogBuilder(this)
        .setTitle(title).setMessage(message)
        .setPositiveButton(ok) { _, _ -> onOk() }
        .setNegativeButton("Cancel", null)
        .show()
}

fun Context.color(id: Int) = ContextCompat.getColor(this, id)

/** A locked "🔒 … — Pro" row that opens the upgrade screen. */
fun LinearLayout.proLock(a: MainActivity, feature: Pro.Feature, subtitle: String) {
    row("🔒 ${feature.title}", subtitle, trailing = "Pro") { a.openUpgrade() }
}

fun View.gone() { visibility = View.GONE }

const val TEXT = InputType.TYPE_CLASS_TEXT
const val PASSWORD = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
const val NUMBER = InputType.TYPE_CLASS_NUMBER
const val IP = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
