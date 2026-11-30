package com.msinfotech.doorman

import android.graphics.Bitmap
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** People (roles), the activity log with undo, and which alerts to show. */
object Manage {

    // --- People ---

    fun people(a: MainActivity) {
        a.act {
            val list = a.api.get("users").optJSONArray("users")?.objects().orEmpty()
            a.runOnUiThread { showPeople(a, list) }
        }
    }

    private fun showPeople(a: MainActivity, list: List<JSONObject>) {
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(0, a.dp(4), 0, 0) }
        lateinit var dialog: androidx.appcompat.app.AlertDialog
        list.forEach { u ->
            val role = u.optString("role")
            val id = u.optString("id")
            box.row(if (id == "owner") "You (owner)" else u.optString("name"), roleText(role),
                trailing = if (id == "owner") null else "Remove") {
                if (id == "owner") return@row
                a.confirm("Remove ${u.optString("name")}?", "Their Doorman app stops working with this router at once.", "Remove") {
                    dialog.dismiss()
                    a.act("Removed") { a.api.post("user_del", JSONObject().put("id", id)) }
                }
            }
        }
        box.note("Everyone also needs a way to reach the router over Tailscale: invite them to your tailnet, " +
            "or share just the router with them from the Tailscale admin page (Share node).")
        dialog = MaterialAlertDialogBuilder(a)
            .setTitle("People")
            .setView(ScrollView(a).apply { addView(box) })
            .setPositiveButton("Invite someone") { _, _ -> invite(a) }
            .setNegativeButton("Close", null)
            .show()
    }

    private fun roleText(role: String) = when (role) {
        "owner" -> "Everything, including people"
        "admin" -> "Admin: everything except managing people"
        else -> "Viewer: can look, can't change anything"
    }

    private fun invite(a: MainActivity) {
        val roles = arrayOf("Viewer (look only)", "Admin (can change settings)")
        var pick = 0
        MaterialAlertDialogBuilder(a).setTitle("Invite as")
            .setSingleChoiceItems(roles, 0) { _, i -> pick = i }
            .setPositiveButton("Next") { _, _ ->
                a.formDialog("Their name", listOf(Triple("Name", "", TEXT)), ok = "Invite") { (name) ->
                    if (name.isBlank()) { a.toast("Give a name"); return@formDialog }
                    a.act {
                        val r = a.api.post("user_add", JSONObject().put("name", name).put("role", if (pick == 1) "admin" else "viewer"))
                        a.runOnUiThread { showInvite(a, r) }
                    }
                }
            }
            .setNegativeButton("Cancel", null).show()
    }

    private fun showInvite(a: MainActivity, r: JSONObject) {
        val bmp: Bitmap = BarcodeEncoder().encodeBitmap(r.optString("pair_url"), BarcodeFormat.QR_CODE, 720, 720)
        MaterialAlertDialogBuilder(a)
            .setTitle("Invite ${r.optString("name")}")
            .setMessage("In their Doorman app: Routers → Add a router → Scan QR code.\n" +
                "This QR is their own key to your router; only show it to them.")
            .setView(ImageView(a).apply { setImageBitmap(bmp); setPadding(a.dp(24), a.dp(8), a.dp(24), 0) })
            .setPositiveButton("Done", null)
            .show()
    }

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
        val canUndo = a.role != "viewer"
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
