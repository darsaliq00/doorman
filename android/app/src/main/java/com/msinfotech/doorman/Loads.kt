package com.msinfotech.doorman

import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject

/** Router → Downloads: the router fetches a file onto its USB drive, with the phone off or away (router: loads.uc). */
class LoadsPage(a: MainActivity) : SubPage(a) {
    override val title = "Downloads"
    private var data: JSONObject? = null

    override suspend fun load() { data = a.api.get("loads") }

    private fun list() = data?.optJSONArray("list")?.objects().orEmpty()
    private fun busy(x: JSONObject) = x.optString("state") in listOf("waiting", "running")

    override suspend fun tick(): Boolean {
        if (list().none { busy(it) }) return false
        return try { data = a.api.get("loads"); true } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { false }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (!d.has("list")) { root.card { row("Update the router for this", if (d.has("error") && d.optString("error") != "unknown action") d.optString("error") else NEEDS_4120) }; return }
        val drives = d.optJSONArray("drives")?.objects().orEmpty(); val all = list()
        if (drives.isEmpty()) root.card {
            row("No USB drive", if (!d.optBoolean("ports")) "This router has no USB port, so it has no place for downloads."
                else if (!d.optBoolean("support")) "The router can't read drives yet. Install that first in Router, Lights and USB." else "Plug a USB drive into the router. The files go there.", icon = R.drawable.ic_m_save)
        } else root.card {
            drives.forEach { row(it.optString("path").substringAfterLast('/'), if (it.isNull("free_kb")) "Free space unknown" else "${formatBytes(it.optLong("free_kb") * 1024)} free", icon = R.drawable.ic_m_save) }
            buttons("Download a file" to { ask(drives) })
        }
        if (all.isNotEmpty()) {
            root.sectionTitle("Files")
            root.card { all.forEach { x -> row(x.optString("name"), state(x), icon = icon(x)) { tap(x) } } }
        }
        root.note("Paste a direct link to a file. The router downloads it into the folder Downloads on the drive, one after another, also when this phone is off. " +
            "Links that need a login, and torrents, don't work. Files are never replaced: a second one gets a number.")
    }

    private fun icon(x: JSONObject) = when (x.optString("state")) { "done" -> R.drawable.ic_m_check_circle; "failed" -> R.drawable.ic_m_block; "stopped" -> R.drawable.ic_m_pause; else -> R.drawable.ic_m_update }

    private fun state(x: JSONObject): String {
        val size = x.optLong("size"); val total = x.optLong("total")
        return when (x.optString("state")) {
            "waiting" -> "Waiting"
            "running" -> if (total > 0) "${(size * 100 / total).coerceIn(0, 99)}% · ${formatBytes(size)} of about ${formatBytes(maxOf(size, total))}" else "${formatBytes(size)} so far"
            "done" -> "Done · ${formatBytes(size)}"
            "stopped" -> "Stopped"
            else -> "Failed: ${x.optString("error")}"
        } + " · from ${x.optString("from")}"
    }

    private fun tap(x: JSONObject) {
        val id = JSONObject().put("id", x.optInt("id")); val name = x.optString("name")
        if (busy(x)) a.confirm("Stop this download?", "$name: what is there so far is deleted.", "Stop") { a.act("Stopped") { a.api.post("load_stop", id) } }
        else a.confirm("Take it off the list?", if (x.optString("state") == "done") "$name stays on the drive, in Downloads." else name, "Take off") { a.act { a.api.post("load_del", id) } }
    }

    private fun ask(drives: List<JSONObject>) = a.formDialog("Download a file", listOf(Triple("Link", "", TEXT or android.text.InputType.TYPE_TEXT_VARIATION_URI), Triple("File name (empty = from the link)", "", TEXT)), "Download") { (url, name) ->
        fun add(path: String) = a.act("The router downloads it") { a.api.post("load_add", JSONObject().put("url", url).put("name", name).put("path", path)) }
        if (!url.startsWith("http://", true) && !url.startsWith("https://", true)) a.info("That's not a link", "It has to start with https:// or http://.")
        else if (drives.size == 1) add(drives[0].optString("path"))
        else MaterialAlertDialogBuilder(a).setTitle("On which drive?").setTiles(drives.map { it.optString("path").substringAfterLast('/') }.toTypedArray()) { _, i -> add(drives[i].optString("path")) }.show()
    }
}
