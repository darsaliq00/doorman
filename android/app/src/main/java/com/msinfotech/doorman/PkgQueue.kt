package com.msinfotech.doorman

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The router's package queue (install / update / remove, one at a time), as
 * the Store shows it: per-package state, download percentage, overall
 * progress. Polls the router while something runs, also with the app in the
 * background, and mirrors the progress in a notification like an app store.
 */
object PkgQueue {
    private const val CH = "packages"
    private const val NOTIF_ID = 7

    /** The router's last answer to pkg_job (null before the first). */
    var job: JSONObject? = null
        private set
    val running get() = job?.optString("state") == "running"

    /** Called on the main thread after every poll; the Store updates its rows. */
    val listeners = mutableSetOf<(JSONObject) -> Unit>()
    /** Called once when a queue finishes (state done or failed). */
    val finishedListeners = mutableSetOf<(JSONObject) -> Unit>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var poller: Job? = null
    private var routerId: String? = null

    fun item(name: String): JSONObject? = job?.optJSONArray("items")?.objects()?.lastOrNull { it.optString("name") == name }

    /**
     * Start (or keep) watching the queue on the current router. [started]: a
     * job was just started, so it counts even if it is over before the first look.
     */
    fun watch(context: Context, started: Boolean = false) {
        val app = context.applicationContext
        val rid = Prefs(app).current?.id
        if (poller?.isActive == true && rid == routerId) return
        poller?.cancel()
        routerId = rid
        if (started) job = null
        poller = scope.launch {
            val api = Api(app, rid)
            var wasRunning = started
            var errors = 0
            while (isActive) {
                val j = try { api.get("pkg_job").also { errors = 0 } } catch (e: Exception) {
                    if (++errors > 20) break
                    delay(2000); continue
                }
                job = j
                listeners.toList().forEach { it(j) }
                val state = j.optString("state")
                if (state == "running") {
                    wasRunning = true
                    notifyProgress(app, j)
                    delay(1000)
                    continue
                }
                if (wasRunning) {
                    finishedListeners.toList().forEach { it(j) }
                    notifyDone(app, j)
                }
                break
            }
        }
    }

    /** Check once (the Store opening) and keep watching if something runs. */
    fun resume(context: Context) = watch(context)

    // --- Text for a package's progress, shared by the Store rows and the notification ---

    fun statusText(it: JSONObject): String {
        val action = it.optString("action")
        return when (it.optString("state")) {
            "queued" -> "Waiting…"
            "running" -> when (it.optString("phase")) {
                "update" -> "Checking for updates…"
                "download" -> if (it.optLong("total") > 0)
                    "Downloading ${formatBytes(it.optLong("done"))} of ${formatBytes(it.optLong("total"))} · ${it.optInt("percent")}%"
                    else "Downloading…"
                "install" -> if (action == "update") "Updating…" else "Installing…"
                "remove" -> "Removing…"
                else -> "Starting…"
            }
            "done" -> when (action) { "remove" -> "Removed"; "update" -> "Updated ✓"; else -> "Installed ✓" }
            "failed" -> "Didn't work. Tap Details"
            "cancelled" -> "Cancelled"
            else -> ""
        }
    }

    /** Percent for a determinate bar, or null when only "busy" can be shown. */
    fun percent(it: JSONObject): Int? =
        if (it.optString("state") == "running" && it.optString("phase") == "download" && !it.isNull("percent") && it.optLong("total") > 0)
            it.optInt("percent") else null

    fun title(j: JSONObject): String {
        val items = j.optJSONArray("items")?.objects().orEmpty()
        val n = items.size
        val cur = items.indexOfFirst { it.optString("state") == "running" }
        val verb = when (items.firstOrNull()?.optString("action")) { "update" -> "Updating"; "remove" -> "Removing"; else -> "Installing" }
        return when {
            n == 0 -> "Working on packages…"
            n == 1 -> "$verb ${items[0].optString("name")}"
            cur >= 0 -> "$verb ${cur + 1} of $n · ${items[cur].optString("name")}"
            else -> "$verb $n packages"
        }
    }

    // --- Notification ---

    private fun allowed(c: Context) =
        ContextCompat.checkSelfPermission(c, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    private fun channel(c: Context) {
        c.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CH, "Package installs", NotificationManager.IMPORTANCE_LOW)
                .apply { description = "Progress of installs and updates on the router" })
    }

    private fun notifyProgress(c: Context, j: JSONObject) {
        if (!allowed(c)) return
        channel(c)
        val cur = j.optJSONArray("items")?.objects()?.firstOrNull { it.optString("state") == "running" }
        val pct = j.optInt("percent", 0)
        val n = NotificationCompat.Builder(c, CH)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title(j))
            .setContentText(cur?.let { statusText(it) } ?: "Working…")
            .setProgress(100, pct, cur == null || (percent(cur) == null && j.optInt("count") <= 1))
            .setOngoing(true).setOnlyAlertOnce(true).setSilent(true)
            .setContentIntent(Notify.openApp(c))
            .build()
        try { NotificationManagerCompat.from(c).notify(NOTIF_ID, n) } catch (e: SecurityException) {}
    }

    private fun notifyDone(c: Context, j: JSONObject) {
        if (!allowed(c)) return
        channel(c)
        val items = j.optJSONArray("items")?.objects().orEmpty()
        val ok = items.count { it.optString("state") == "done" }
        val bad = items.count { it.optString("state") == "failed" }
        val text = when {
            items.isEmpty() -> if (j.optString("state") == "done") "Done" else "Didn't work"
            bad == 0 -> "$ok of ${items.size} done"
            else -> "$ok done, $bad didn't work"
        }
        val n = NotificationCompat.Builder(c, CH)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle(if (bad == 0 && j.optString("state") == "done") "Packages ready" else "Some packages didn't install")
            .setContentText(text)
            .setAutoCancel(true).setSilent(true)
            .setContentIntent(Notify.openApp(c))
            .build()
        try { NotificationManagerCompat.from(c).notify(NOTIF_ID, n) } catch (e: SecurityException) {}
    }
}
