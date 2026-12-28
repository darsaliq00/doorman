package com.msinfotech.doorman

import android.content.Intent
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/** Picking, adding, renaming and removing routers (tap the title bar). */
object Routers {
    fun pick(a: MainActivity) {
        val p = Prefs(a)
        val list = p.routers
        val cur = p.current?.id
        val items = list.map { r ->
            val notes = listOfNotNull("✓  This is the one you see now".takeIf { r.id == cur }, "Paused: looked at only while it's open here".takeIf { r.paused })
            r.name + (if (notes.isEmpty()) "" else "\n" + notes.joinToString("\n"))
        } + listOf("‖  Pause or resume a router", "＋  Add a router", "✎  Rename this router", "✕  Remove this router")
        MaterialAlertDialogBuilder(a)
            .setTitle("Routers")
            .setTiles(items.toTypedArray()) { _, i ->
                when {
                    i < list.size -> if (list[i].id != cur) { p.currentId = list[i].id; a.switchRouter() }
                    i == list.size -> watching(a)
                    i == list.size + 1 -> a.startActivity(Intent(a, SetupActivity::class.java).putExtra(SetupActivity.ADD, true))
                    i == list.size + 2 -> rename(a)
                    else -> remove(a)
                }
            }
            .setNegativeButton("Close", null)
            .show()
    }

    fun pausedText(a: MainActivity): String {
        val names = Prefs(a).routers.filter { it.paused }.map { it.name }
        return if (names.isEmpty()) "No background checks or alerts for the ones you pick" else "Paused: " + names.joinToString(", ")
    }

    /** Which routers the app watches in the background; the others only while the app is open. */
    fun watching(a: MainActivity) {
        val p = Prefs(a)
        val list = p.routers
        val on = list.map { !it.paused }.toBooleanArray()
        MaterialAlertDialogBuilder(a)
            .setTitle("Watch in the background")
            .setMultiChoiceItems(list.map { it.name }.toTypedArray(), on) { _, i, v -> on[i] = v }
            .setPositiveButton("Save") { _, _ ->
                val now = p.routers.map { r -> list.indexOfFirst { it.id == r.id }.let { if (it < 0) r else r.copy(paused = !on[it]) } }
                p.routers = now
                GuardService.start(a)
                val off = now.filter { it.paused }.map { it.name }
                a.toast(if (!p.alertsOn) "Saved. Background alerts are off for all routers: Router → Alerts turns them on."
                    else if (off.isEmpty()) "Watching every router"
                    else "Paused: ${off.joinToString(", ")}. No alerts until you open it here; the router itself keeps working.")
                a.redraw()
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun rename(a: MainActivity) {
        val p = Prefs(a)
        val r = p.current ?: return
        a.formDialog("Rename router", listOf(Triple("Name", r.name, TEXT))) { (name) ->
            if (name.isNotBlank()) { p.saveRouter(r.copy(name = name.take(30))); a.showRouterName() }
        }
    }

    private fun remove(a: MainActivity) {
        val p = Prefs(a)
        val r = p.current ?: return
        a.confirm("Remove ${r.name}?", "The app forgets this router and its token. Doorman keeps running on the router; " +
            "you can add it again later with its QR code." +
            (if (AutoBackup.files(a, r.id).isEmpty()) "" else " Its settings backups saved in this app are deleted."), "Remove") {
            p.removeRouter(r.id)
            AutoBackup.forget(a, r.id)
            GuardService.start(a)
            if (p.routers.isEmpty()) a.startActivity(Intent(a, SetupActivity::class.java).putExtra(SetupActivity.ADD, true))
            else a.switchRouter()
        }
    }
}
