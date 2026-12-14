package com.msinfotech.doorman

import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/** WiFi → Login page for guests: they see your text and tap Connect before they get internet. */
object Portal {
    private var dismiss: (() -> Unit)? = null

    fun open(a: MainActivity) = a.act {
        val s = a.api.get("portal")
        a.runOnUiThread {
            when {
                s.has("error") -> a.info("Login page for guests", "This needs Doorman 3.7.0 on the router: Router → Check for updates.")
                s.optBoolean("on") -> show(a, s)
                a.role == "viewer" -> a.info("Login page for guests", "It's off.")
                else -> edit(a, s)
            }
        }
    }

    private fun show(a: MainActivity, s: JSONObject) {
        val canChange = a.role != "viewer"
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL }
        box.note("Guests see your page and tap Connect" + (if (s.optBoolean("has_code")) " (with the code)" else "") +
            " to get internet for ${hours(s.optInt("hours"))}.")
        val guests = s.optJSONArray("guests")?.objects().orEmpty()
        guests.forEach { g ->
            val mac = g.optString("mac")
            val name = g.optString("name").ifEmpty { mac }
            val kick: (() -> Unit)? = if (!canChange) null else ({
                dismiss?.invoke()
                a.confirm("Log $name out?", "It has to use the login page again.", "Log out") {
                    a.act("Logged out") { a.api.post("portal_kick", JSONObject().put("mac", mac)) }
                }
            })
            box.row(name, "${g.optString("ip")} · ${formatDuration(g.optLong("left"))} left", icon = R.drawable.ic_dev_phone, onClick = kick)
        }
        if (guests.isEmpty()) box.note("No guests are logged in.")
        if (canChange) {
            box.row("Edit the page", "Title, text, code and time") { dismiss?.invoke(); edit(a, s) }
            box.row("Turn off login page", "Guests get internet right away") {
                dismiss?.invoke()
                a.act("Login page is off") { a.api.post("portal_set", JSONObject().put("set", JSONObject().put("on", false))) }
            }
        }
        val dlg = MaterialAlertDialogBuilder(a).setTitle("Login page for guests")
            .setView(ScrollView(a).apply { addView(box) }).setNegativeButton("Close", null).show()
        dismiss = { dlg.dismiss() }
    }

    private fun hours(h: Int) = when {
        h == 1 -> "1 hour"
        h == 24 -> "1 day"
        h % 24 == 0 -> "${h / 24} days"
        else -> "$h hours"
    }

    private fun edit(a: MainActivity, s: JSONObject) = a.formDialog("Login page for guests", listOf(
        Triple("Title", s.optString("title"), TEXT),
        Triple("Text for your guests", s.optString("message"), TEXT),
        Triple("Code (empty = none)", s.optString("code"), TEXT),
        Triple("Hours of internet per login", s.optInt("hours", 12).toString(), NUMBER)),
        ok = if (s.optBoolean("on")) "Save" else "Turn on",
        message = "People on the guest WiFi see this page first. Their phone opens it by itself.") { (title, text, code, h) ->
        a.act("Login page is on") {
            a.api.post("portal_set", JSONObject().put("set", JSONObject().put("on", true).put("title", title)
                .put("message", text).put("code", code).put("hours", h.toIntOrNull() ?: 12)))
        }
    }
}
