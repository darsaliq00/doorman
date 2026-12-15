package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.FileProvider
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.progressindicator.LinearProgressIndicator
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * New Doorman releases on GitHub: a card on Home when the app or the router
 * part is older, with buttons that update each one. The app downloads the new
 * APK and hands it to Android's installer; the router updates its package
 * from the same release through the package queue. The app also carries the
 * router package of its own version: a router that is older gets that one
 * straight from the phone, without internet.
 */
object Updater {
    private const val REPO = "darsaliq00/doorman"
    private const val CHECK_EVERY = 6 * 3600_000L

    class Release(val version: String, val apkUrl: String?, val apkSize: Long, val notes: String, val page: String)

    @Volatile var latest: Release? = null; private set
    @Volatile var router: JSONObject? = null; private set
    private var checkedAt = 0L
    private var askedFresh: String? = null
    private var dismissed: String? = null

    fun appVersion(c: Context): String = c.packageManager.getPackageInfo(c.packageName, 0).versionName ?: "0"

    /** "2.10.1" > "2.9.8", component by component. */
    fun newer(a: String, b: String): Boolean {
        val x = a.split('.', '-').map { it.toIntOrNull() ?: 0 }
        val y = b.split('.', '-').map { it.toIntOrNull() ?: 0 }
        for (i in 0 until maxOf(x.size, y.size)) {
            val p = x.getOrElse(i) { 0 }; val q = y.getOrElse(i) { 0 }
            if (p != q) return p > q
        }
        return false
    }

    /** Called from Home's load(): asks GitHub at most every 6 hours, the router every time. */
    suspend fun check(a: MainActivity, force: Boolean = false) {
        // No answer (no internet): not again for five minutes.
        if (force || System.currentTimeMillis() - checkedAt > (if (latest == null) 300_000L else CHECK_EVERY)) {
            latest = try { fetchLatest() } catch (e: Exception) { latest }
            checkedAt = System.currentTimeMillis()
        }
        router = try { a.api.get("agent_version", if (force) "fresh=1" else "") } catch (e: Exception) { null }
        // The router keeps GitHub's answer for hours. When the phone already knows
        // a newer release, have the router look again (once per release).
        val v = latest?.version ?: return
        val known = router?.takeIf { it.has("installed") && !it.isNull("latest") }?.optString("latest")
        if (router?.has("installed") == true && askedFresh != v && (known == null || newer(v, known))) {
            askedFresh = v
            router = try { a.api.get("agent_version", "fresh=1") } catch (e: Exception) { router }
        }
    }

    /** Home doesn't wait for this: without internet it can take a while. */
    fun checkInBackground(a: MainActivity, force: Boolean) {
        a.lifecycleScope.launch {
            check(a, force)
            if (a.current is HomePage) a.redraw()
            autoUpdate(a)
        }
    }

    // --- The router package inside this app ---

    /** F-Droid builds don't carry it. */
    fun carriesPackage(c: Context): Boolean = try {
        c.assets.list("router").orEmpty().any { it.contains("-" + appVersion(c) + "-") }
    } catch (e: java.io.IOException) { false }

    /** The router is older than this app, takes packages from it (3.4.5 and newer) and this app has one. */
    private fun canSend(a: MainActivity): Boolean {
        val have = router?.optString("installed").orEmpty()
        return a.role == "owner" && have.isNotEmpty() && newer(appVersion(a), have) && !newer("3.4.5", have) && carriesPackage(a)
    }

    private fun sendPackage(a: MainActivity) {
        a.lifecycleScope.launch {
            val pkg = try {
                // apk on OpenWrt 25 and newer (and snapshots), ipk before.
                val v = a.api.get("info").optString("version")
                val ext = if ((v.substringBefore('.').toIntOrNull() ?: 99) >= 25) "apk" else "ipk"
                withContext(Dispatchers.IO) { RouterPackage.bundled(a, ext) }
            } catch (e: Exception) { a.toast("Can't update the router: ${e.message}"); return@launch } ?: return@launch
            PkgJob.run(a, "pkg_upload", listOf(pkg.first), "Updating the router", "Router updated",
                JSONObject().put("data", android.util.Base64.encodeToString(pkg.second, android.util.Base64.NO_WRAP))) {
                // Don't offer it again while the router is still looking for updates.
                router = JSONObject().put("installed", appVersion(a)).put("update", false)
            }
        }
    }

    /** With "Update the router with the app" on: once per version and router. */
    private fun autoUpdate(a: MainActivity) {
        val p = Prefs(a)
        if (!p.routerFollowsApp || p.lockMode == AppLock.ACTIONS || !canSend(a)) return
        val key = "${p.current?.id}:${appVersion(a)}"
        if (p.routerUpdateTried == key) return
        p.routerUpdateTried = key
        sendPackage(a)
    }

    private suspend fun fetchLatest(): Release = withContext(Dispatchers.IO) {
        val c = URL("https://api.github.com/repos/$REPO/releases/latest").openConnection() as HttpURLConnection
        c.connectTimeout = 10_000; c.readTimeout = 15_000
        c.setRequestProperty("Accept", "application/vnd.github+json")
        val j = JSONObject(c.inputStream.bufferedReader().use { it.readText() })
        val apk = j.optJSONArray("assets")?.objects().orEmpty().firstOrNull { it.optString("name") == "Doorman.apk" }   // the GitHub build
        Release(
            version = j.optString("tag_name").removePrefix("v"),
            apkUrl = apk?.optString("browser_download_url"),
            apkSize = apk?.optLong("size") ?: 0,
            notes = j.optString("body"),
            page = j.optString("html_url"),
        )
    }

    private fun appBehind(a: MainActivity) = latest?.let { it.apkUrl != null && newer(it.version, appVersion(a)) } == true
    private fun routerBehind(a: MainActivity) = router?.optBoolean("update") == true || canSend(a)

    /** The update card at the top of Home, when anything is out of date. */
    fun card(a: MainActivity, root: LinearLayout) {
        val rel = latest
        val app = BuildConfig.SELF_UPDATE && appBehind(a)   // F-Droid updates the app itself
        val rt = routerBehind(a) && a.role != "viewer"
        if (!app && !rt) return
        val version = if (rel != null && newer(rel.version, appVersion(a))) rel.version else appVersion(a)
        if (dismissed == version) return
        root.card(a.attrColor(com.google.android.material.R.attr.colorTertiaryContainer)) {
            row(if (app) "Doorman $version is out" else "Doorman $version for your router", listOfNotNull(
                if (app) "This phone has ${appVersion(a)}" else null,
                if (rt) "The router has ${router?.optString("installed")}" else null,
            ).joinToString(" · "), icon = R.drawable.ic_refresh, onClick = rel?.let { { notes(a, it) } })
            val btns = buildList<Pair<String, () -> Unit>> {
                if (app && rel != null) add("Update app" to { updateApp(a, rel) })
                if (rt) add("Update router" to { updateRouter(a) })
                add("Later" to { dismissed = version; a.redraw() })
            }
            buttons(*btns.toTypedArray())
        }
    }

    private fun notes(a: MainActivity, rel: Release) {
        MaterialAlertDialogBuilder(a).setTitle("What's new in ${rel.version}")
            .setMessage(rel.notes.replace(Regex("[#*`]"), "").trim().take(3000).ifEmpty { "No notes." })
            .setPositiveButton("Close", null)
            .setNeutralButton("Open on GitHub") { _, _ -> a.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(rel.page))) }
            .show()
    }

    /** Router → Check for updates: asks GitHub and the router now and says what's out of date. */
    fun checkNow(a: MainActivity) {
        a.lifecycleScope.launch {
            a.toast("Checking for updates…")
            check(a, force = true)
            val rel = latest
            if (rel == null) {
                if (canSend(a)) updateRouter(a) else a.toast("Couldn't reach GitHub. Check the phone's internet.")
                return@launch
            }
            val app = BuildConfig.SELF_UPDATE && appBehind(a)
            val rt = routerBehind(a)
            val lines = buildList {
                add("Latest: Doorman ${rel.version}")
                add("This phone: ${appVersion(a)}" + if (app) " (update available)" else "")
                router?.optString("installed")?.takeIf { it.isNotEmpty() }?.let { add("Router: $it" + if (rt) " (update available)" else "") }
            }.joinToString("\n")
            val d = MaterialAlertDialogBuilder(a).setTitle(if (app || rt) "Update available" else "Up to date")
                .setMessage(lines).setNegativeButton("Close", null)
                .setNeutralButton("What's new") { _, _ -> notes(a, rel) }
            when {
                app -> d.setPositiveButton("Update app") { _, _ -> updateApp(a, rel) }
                rt && a.role != "viewer" -> d.setPositiveButton("Update router") { _, _ -> updateRouter(a) }
            }
            dismissed = null
            d.show()
            a.redraw()
        }
    }

    /** Router → Install router package from file: a doorman .apk/.ipk picked on the phone. */
    fun installFromFile(a: MainActivity) {
        a.onRestoreSource = { uri ->
            val name = a.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getString(0) else null } ?: "package"
            val bytes = a.contentResolver.openInputStream(uri)?.use { it.readBytes() }
            if (bytes == null || bytes.size > 3_000_000) a.toast("That file can't be used (empty or over 3 MB).")
            else a.confirm("Install $name on the router?",
                "Use this to update Doorman by hand with a package from github.com/darsaliq00/doorman/releases: " +
                "doorman-X.Y.Z-r1.apk for OpenWrt 25 and newer, doorman_X.Y.Z-r1_all.ipk for older versions.", "Install") {
                PkgJob.run(a, "pkg_upload", listOf(name), "Installing $name", "Router updated",
                    JSONObject().put("data", android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)))
            }
        }
        a.openBackup.launch(arrayOf("application/octet-stream", "application/vnd.android.package-archive", "*/*"))
    }

    fun updateRouter(a: MainActivity) {
        if (canSend(a) && latest?.let { newer(it.version, appVersion(a)) } != true) {
            val auto = Prefs(a).routerFollowsApp
            MaterialAlertDialogBuilder(a).setTitle("Update the router?")
                .setMessage("This app sends Doorman ${appVersion(a)} to the router and installs it there. No internet needed. " +
                    "The app may lose the router for a few seconds while Doorman restarts." +
                    if (auto) "" else "\n\n\"Always\" also does it by itself after future app updates (Router → Update the router with the app).")
                .setPositiveButton("Update") { _, _ -> sendPackage(a) }
                .setNegativeButton("Cancel", null)
                .apply { if (!auto) setNeutralButton("Always") { _, _ -> Prefs(a).routerFollowsApp = true; sendPackage(a) } }
                .show()
            return
        }
        a.confirm("Update the router?", "The router downloads Doorman ${latest?.version ?: ""} from GitHub and installs it. " +
            "The app may lose the router for a few seconds while it restarts its service.", "Update") {
            PkgJob.run(a, "pkg_update", listOf("doorman"), "Updating the router", "Router updated")
        }
    }

    fun updateApp(a: MainActivity, rel: Release) {
        // Android asks once to allow installing from Doorman.
        if (Build.VERSION.SDK_INT >= 26 && !a.packageManager.canRequestPackageInstalls()) {
            a.confirm("Allow app updates", "Android needs your OK once to let Doorman install its own updates. " +
                "Turn on \"Allow from this source\", then come back and tap Update app again.", "Open settings") {
                a.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + a.packageName)))
            }
            return
        }
        val url = rel.apkUrl ?: return
        val text = TextView(a).apply { setPadding(a.dp(24), a.dp(8), a.dp(24), 0); text = "Downloading…" }
        val bar = LinearProgressIndicator(a).apply { trackCornerRadius = a.dp(3); setPadding(a.dp(24), a.dp(12), a.dp(24), a.dp(8)) }
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; addView(text); addView(bar) }
        val dlg = MaterialAlertDialogBuilder(a).setTitle("Doorman ${rel.version}").setView(box)
            .setCancelable(false).setNegativeButton("Cancel", null).show()
        val job = a.lifecycleScope.launch {
            try {
                val f = File(a.cacheDir, "updates/Doorman-${rel.version}.apk")
                withContext(Dispatchers.IO) {
                    f.parentFile?.mkdirs()
                    f.parentFile?.listFiles()?.forEach { if (it != f) it.delete() }
                    val c = URL(url).openConnection() as HttpURLConnection
                    c.connectTimeout = 15_000; c.readTimeout = 30_000
                    val total = c.contentLengthLong.takeIf { it > 0 } ?: rel.apkSize
                    var got = 0L; var shown = -1
                    c.inputStream.use { inp -> f.outputStream().use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = inp.read(buf); if (n < 0) break
                            out.write(buf, 0, n); got += n
                            val pct = if (total > 0) (got * 100 / total).toInt() else 0
                            if (pct != shown) { shown = pct; withContext(Dispatchers.Main) {
                                bar.setProgressCompat(pct, true)
                                text.text = "Downloading… ${formatBytes(got)} of ${formatBytes(total)}"
                            } }
                        }
                    } }
                }
                dlg.dismiss()
                val uri = FileProvider.getUriForFile(a, a.packageName + ".files", f)
                a.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                dlg.dismiss()
                a.toast("Download failed: " + (e.message ?: "no connection"))
            }
        }
        dlg.setOnDismissListener { if (job.isActive) job.cancel() }
    }
}
