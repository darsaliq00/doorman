package com.msinfotech.doorman

import android.content.res.ColorStateList
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.card.MaterialCardView
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/** The row on Home that everyone fills with their own settings: anything the search finds. */
object Favourites {
    /** Marks the row, so "show me this setting" doesn't stop at the favourite of the same name. */
    const val TAG = "favourites"
    private const val PER_ROW = 3
    private const val MAX = 6

    fun row(a: MainActivity, root: LinearLayout) {
        val known = Search.titles(a.role)
        val mine = Prefs(a).favourites.filter { it in known }
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; tag = TAG }
        val tiles = mine.map { t -> tile(a, t, Search.icon(t)) { Search.run(a, t) } }.toMutableList()
        // A full row has no free place for "Edit": holding a favourite does the same.
        if (mine.isEmpty()) tiles += tile(a, "Add favourites", R.drawable.ic_m_favorite) { edit(a) }
        else if (mine.size % PER_ROW != 0) tiles += tile(a, "Edit", R.drawable.ic_m_edit) { edit(a) }
        tiles.chunked(PER_ROW).forEach { some ->
            val line = LinearLayout(a).apply { orientation = LinearLayout.HORIZONTAL }
            some.forEach { line.addView(it, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply {
                setMargins(a.dp(4), a.dp(4), a.dp(4), a.dp(4))
            }) }
            // Same widths as the tiles above; one "Add favourites" takes the whole row.
            if (mine.isNotEmpty()) repeat(PER_ROW - some.size) { line.addView(View(a), LinearLayout.LayoutParams(0, 1, 1f)) }
            box.addView(line)
        }
        root.addView(box)
    }

    private fun tile(a: MainActivity, title: String, icon: Int, onClick: () -> Unit) = MaterialCardView(a).apply {
        radius = a.dp(20).toFloat(); strokeWidth = 0; cardElevation = 0f
        setCardBackgroundColor(a.attrColor(com.google.android.material.R.attr.colorSurfaceContainer))
        setOnClickListener { onClick() }
        setOnLongClickListener { edit(a); true }
        addView(LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(a.dp(8), a.dp(12), a.dp(8), a.dp(12))
            minimumHeight = a.dp(84)
            addView(ImageView(a).apply {
                setImageResource(icon)
                imageTintList = ColorStateList.valueOf(a.color(RowIcon.colorOf(icon)))
            }, LinearLayout.LayoutParams(a.dp(24), a.dp(24)))
            addView(TextView(a).apply {
                text = title; maxLines = 2; gravity = Gravity.CENTER
                ellipsize = android.text.TextUtils.TruncateAt.END
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelMedium)
                setPadding(0, a.dp(6), 0, 0)
            })
        })
    }

    private fun edit(a: MainActivity) {
        val known = Search.titles(a.role)
        val saved = Prefs(a).favourites
        val picked = saved.filter { it in known }.toMutableList()
        // The ones in use first, in their order.
        val all = (picked + known.filter { it !in picked }).toTypedArray()
        val ticks = BooleanArray(all.size) { all[it] in picked }
        MaterialAlertDialogBuilder(a)
            .setTitle("Favourites on Home, up to $MAX")
            .setMultiChoiceItems(all, ticks) { d, i, on ->
                if (!on) picked -= all[i]
                else if (picked.size < MAX) picked += all[i]
                else {
                    ticks[i] = false        // the dialog reads it again when the list scrolls
                    (d as androidx.appcompat.app.AlertDialog).listView.setItemChecked(i, false)
                    a.toast("Up to $MAX. Untick one first.")
                }
            }
            .setPositiveButton("Save") { _, _ ->
                // Keep what this person can't use on this router (view only), it may work on another one.
                Prefs(a).favourites = picked + saved.filter { it !in known }
                a.redraw()
            }
            .setNegativeButton("Cancel", null)
            .show()
    }
}
