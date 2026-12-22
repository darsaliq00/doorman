package com.msinfotech.doorman

import android.content.Context
import android.util.Base64
import android.widget.LinearLayout
import android.widget.ScrollView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Router → Backup: the router's settings saved on this phone every week and
 * before each firmware upgrade. The files hold WiFi passwords, so they stay
 * in the app's private storage until the user saves one somewhere else.
 */
object AutoBackup {
    private const val KEEP = 8
    private const val WEEK = 7 * 86_400_000L
    private const val RETRY = 6 * 3_600_000L

    private fun dir(c: Context, router: String) = File(c.filesDir, "backups/" + router.replace(Regex("[^A-Za-z0-9]"), ""))

    fun files(c: Context, router: String): List<File> =
        dir(c, router).listFiles { f -> f.name.endsWith(".tar.gz") }.orEmpty().sortedByDescending { it.name }

    /** Take one now. Throws when the router can't. */
    suspend fun save(c: Context, router: String, why: String, background: Boolean): File {
        val r = Api(c, router).post("backup", quiet = background)
        val bytes = Base64.decode(r.getString("b64"), Base64.DEFAULT)
        return withContext(Dispatchers.IO) {
            val d = dir(c, router).apply { mkdirs() }
            val tmp = File(d, "new.tmp").apply { writeBytes(bytes) }
            val f = File(d, SimpleDateFormat("yyyy-MM-dd_HH-mm-ss", Locale.US).format(Date()) + "_$why.tar.gz")
            if (!tmp.renameTo(f)) throw IllegalStateException("couldn't write the backup")
            files(c, router).drop(KEEP).forEach { it.delete() }
            f
        }
    }

    /** Called now and then by the background watcher and when the app opens. */
    suspend fun ifDue(c: Context, router: String) {
        val p = Prefs(c)
        if (!p.autoBackup(router)) return
        val now = System.currentTimeMillis()
        val last = files(c, router).firstOrNull()?.lastModified() ?: 0
        if (now - last < WEEK || now - p.backupTried(router) < RETRY) return
        p.setBackupTried(router, now)
        try { save(c, router, "weekly", background = true) } catch (e: Exception) { }
    }

    fun forget(c: Context, router: String) { dir(c, router).deleteRecursively() }

    private fun name(f: File): String {
        val t = SimpleDateFormat("d MMM yyyy, HH:mm", Locale.getDefault()).format(Date(f.lastModified()))
        return t + if (f.name.contains("_upgrade")) "\nBefore a firmware upgrade" else if (f.name.contains("_now")) "\nSaved by hand" else "\nWeekly"
    }

    fun rows(a: MainActivity, box: LinearLayout) = with(box) {
        val id = Prefs(a).current?.id ?: return@with
        val list = files(a, id)
        switchRow("Automatic backup", "Every week and before each firmware upgrade, kept in this app", Prefs(a).autoBackup(id)) { on ->
            Prefs(a).setAutoBackup(id, on)
            if (on) a.act("Automatic backup is on") { if (list.isEmpty()) save(a, id, "now", background = false) }
            else a.redraw()
        }
        if (list.isNotEmpty()) row("Restore a saved backup", "${list.size} on this phone, newest " +
            SimpleDateFormat("d MMM, HH:mm", Locale.getDefault()).format(Date(list[0].lastModified()))) { pick(a, id) }
    }

    private fun pick(a: MainActivity, id: String) {
        val list = files(a, id)
        MaterialAlertDialogBuilder(a).setTitle("Saved backups")
            .setTiles(list.map { name(it) }.toTypedArray()) { _, i -> one(a, list[i]) }
            .setNegativeButton("Close", null).show()
    }

    private fun one(a: MainActivity, f: File) {
        MaterialAlertDialogBuilder(a).setTitle(name(f).substringBefore('\n'))
            .setTiles(arrayOf("Restore settings\nThe router restarts afterwards", "Save to a file\nIt contains your WiFi passwords", "Delete")) { _, i ->
                when (i) {
                    0 -> a.confirm("Restore these settings?", "Every router setting is replaced by this backup's, then the router restarts. " +
                        "Changes made since then are lost.", "Restore") {
                        a.act("Restoring, router restarts") {
                            a.api.post("restore", JSONObject().put("b64", Base64.encodeToString(f.readBytes(), Base64.NO_WRAP)))
                        }
                    }
                    1 -> AppLock.verify(a, "Save the backup") {
                        a.onBackupTarget = { uri ->
                            a.contentResolver.openOutputStream(uri)?.use { it.write(f.readBytes()) }
                            a.toast("Backup saved")
                        }
                        a.saveBackup.launch("router-backup-" + f.name.take(10) + ".tar.gz")
                    }
                    else -> a.confirm("Delete this backup?", "It is removed from this phone.", "Delete") { f.delete(); a.redraw() }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    /** Before a firmware upgrade: save first, and ask when that didn't work. */
    fun beforeUpgrade(a: MainActivity, go: () -> Unit) {
        val id = Prefs(a).current?.id
        if (id == null || !Prefs(a).autoBackup(id)) { go(); return }
        a.toast("Saving the settings first…")
        a.act {
            val e = try { save(a, id, "upgrade", background = false); null } catch (e: Exception) { e }
            a.runOnUiThread {
                if (e == null) go()
                else a.confirm("Upgrade without a backup?", "The settings couldn't be saved on this phone: ${e.message?.take(120)}", "Upgrade anyway") { go() }
            }
        }
    }
}
