package com.msinfotech.doorman

import android.content.Intent
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/** Picking, adding, renaming and removing routers (tap the title bar). */
object Routers {
    fun pick(a: MainActivity) {
        val p = Prefs(a)
        val list = p.routers
        val cur = p.current?.id
        val items = list.map { it.name + (if (it.id == cur) "\n✓  This is the one you see now" else "") } +
            listOf("＋  Add a router", "✎  Rename this router", "✕  Remove this router")
        MaterialAlertDialogBuilder(a)
            .setTitle("Routers")
            .setTiles(items.toTypedArray()) { _, i ->
                when {
                    i < list.size -> if (list[i].id != cur) { p.currentId = list[i].id; a.switchRouter() }
                    i == list.size -> a.startActivity(Intent(a, SetupActivity::class.java).putExtra(SetupActivity.ADD, true))
                    i == list.size + 1 -> rename(a)
                    else -> remove(a)
                }
            }
            .setNegativeButton("Close", null)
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
