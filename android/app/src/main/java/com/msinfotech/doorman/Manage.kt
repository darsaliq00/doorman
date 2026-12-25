package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** The activity log with undo, and which alerts to show. */
object Manage {

    // --- Activity log ---

    fun activity(a: MainActivity) {
        a.act {
            val list = a.api.get("log", "n=100").optJSONArray("entries")?.objects().orEmpty()
            a.runOnUiThread { showLog(a, list) }
        }
    }

    private fun showLog(a: MainActivity, list: List<JSONObject>) {
        val fmt = SimpleDateFormat("d MMM HH:mm", Locale.getDefault())
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        lateinit var dialog: androidx.appcompat.app.AlertDialog
        if (list.isEmpty()) box.note("No changes yet. Everything changed from the app shows up here.")
        val canUndo = !a.rights.none
        list.forEach { e ->
            val undo = canUndo && e.optBoolean("can_undo")
            val sub = fmt.format(Date(e.optLong("time") * 1000)) + " · " + e.optString("who") +
                (if (e.optBoolean("undone")) " · undone" else "")
            box.row(e.optString("text").replaceFirstChar { it.uppercase() }, sub, trailing = if (undo) "Undo" else null,
                onClick = if (!undo) null else ({
                    a.confirm("Undo this change?", "\"${e.optString("text")}\" is put back as it was. " +
                        "If the router stops answering, it undoes the undo within 90 seconds.", "Undo") {
                        dialog.dismiss()
                        a.act("Undone") { a.api.change("undo", JSONObject().put("id", e.optLong("id"))) }
                    }
                }))
        }
        dialog = MaterialAlertDialogBuilder(a)
            .setTitle("Activity log")
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Close", null)
            .show()
    }

    // --- Which alerts to show (on this phone) ---

    fun alerts(a: MainActivity) {
        val p = Prefs(a)
        val kinds = GuardService.KINDS.keys.toList()
        val names = GuardService.KINDS.values.toTypedArray()
        val muted = p.mutedKinds.toMutableSet()
        val checked = kinds.map { it !in muted }.toBooleanArray()
        MaterialAlertDialogBuilder(a)
            .setTitle("Alerts on this phone")
            .setMultiChoiceItems(names, checked) { _, i, on -> if (on) muted.remove(kinds[i]) else muted.add(kinds[i]) }
            .setPositiveButton("Save") { _, _ -> p.mutedKinds = muted; a.toast("Saved") }
            .setNegativeButton("Cancel", null)
            .show()
    }
}
