package com.msinfotech.doorman

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.widget.Button
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Doorman in the browser: the web app on the router (package doorman-web), at
 * http://doorman.lan. App settings and Router → Doorman in the browser install
 * it, and open it once it's there.
 */
object WebApp {
    private const val PKG = "doorman-web"
    private const val URL = "http://doorman.lan"
    private const val TITLE = "Doorman in the browser"
    private const val HOW = "Open $URL on any computer or phone on your home network and sign in with the router password, " +
        "or with a Doorman key for people you invited."
    private const val INSTALL = "Install Doorman web"
    private const val ASK = "It isn't on this router yet. The owner or an admin can install it."

    /** What the router knows about the web app; throws when it can't tell. */
    private suspend fun state(api: Api): JSONObject {
        val p = api.get("pkg_info", "name=$PKG")
        if (p.has("error")) throw IllegalStateException(p.optString("error"))
        return p
    }

    private fun reason(e: Exception): String {
        val m = e.message ?: "The router gave no answer."
        return when {
            // Doorman 4.0.0 and older don't know the package.
            m == "no such package" || m == "unknown action" ->
                "Update Doorman on the router to 4.0.1 or newer first (Router → Check for updates)."
            // 4.0.1 and 4.0.2 say this when GitHub didn't answer them.
            m.startsWith("no package for this router") ->
                "The router found no download for it. Update Doorman on the router (Router → Check for updates), then try again."
            else -> m.replaceFirstChar { it.uppercase() }
        }
    }

    private fun browse(a: Activity) = a.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(URL)))

    /** Router → Doorman in the browser. */
    fun open(a: MainActivity) {
        a.lifecycleScope.launch {
            val p = try { state(a.api) } catch (e: CancellationException) { throw e
            } catch (e: Exception) { a.info(TITLE, reason(e)); return@launch }
            when {
                p.optBoolean("installed") -> a.confirm(TITLE, "$HOW\n\nIt works only at home, on the router's own network.",
                    "Open it here") { browse(a) }
                a.role == "viewer" -> a.info(TITLE, ASK)
                else -> a.confirm("Install Doorman web?", "Puts Doorman's web app on the router, from its GitHub releases.\n\n$HOW", "Install") {
                    PkgJob.run(a, "pkg_install", listOf(PKG), "Installing Doorman web", "Installed: open $URL")
                }
            }
        }
    }

    /** The button in App settings and the line under it, for the current router. */
    class Settings(private val a: AppCompatActivity, private val button: Button, private val status: TextView) {
        private val api = Api(a)
        private val onUpdate: (JSONObject) -> Unit = { showProgress() }
        private val onDone: (JSONObject) -> Unit = { finished(it) }

        init {
            PkgQueue.listeners += onUpdate
            PkgQueue.finishedListeners += onDone
            a.lifecycle.addObserver(object : DefaultLifecycleObserver {
                override fun onDestroy(owner: LifecycleOwner) {
                    PkgQueue.listeners -= onUpdate
                    PkgQueue.finishedListeners -= onDone
                }
            })
            load()
        }

        private fun show(label: String, text: String, action: (() -> Unit)?) {
            button.text = label
            button.isEnabled = action != null
            button.setOnClickListener { action?.invoke() }
            status.text = text
        }

        /** True while the router is installing it (also when that was started in the Store). */
        private fun showProgress(): Boolean {
            val item = PkgQueue.item(PKG)?.takeIf { PkgQueue.running && it.optString("state") in listOf("queued", "running") } ?: return false
            show("Installing Doorman web", PkgQueue.statusText(item), null)
            return true
        }

        private fun load() {
            if (showProgress()) return
            show(INSTALL, "Checking whether it's on this router…", null)
            a.lifecycleScope.launch {
                try {
                    val p = state(api)
                    val viewer = api.get("whoami").optString("role") == "viewer"
                    when {
                        p.optBoolean("installed") -> show("Open Doorman web",
                            "On this router (${p.optString("installed_version")}). $HOW") { browse(a) }
                        viewer -> show(INSTALL, ASK, null)
                        else -> show(INSTALL, "Doorman on any computer at home, on a bigger screen. Not on this router yet.") { install() }
                    }
                } catch (e: CancellationException) { throw e
                } catch (e: Exception) { show("Try again", reason(e)) { load() } }
            }
        }

        private fun install() {
            show("Installing Doorman web", "Starting…", null)
            a.lifecycleScope.launch {
                try {
                    api.post("pkg_install", JSONObject().put("name", PKG))
                    PkgQueue.watch(a, started = true)
                } catch (e: CancellationException) { throw e
                } catch (e: Exception) { show("Try again", "Didn't work. ${reason(e)}") { install() } }
            }
        }

        private fun finished(job: JSONObject) {
            val mine = job.optJSONArray("items")?.objects()?.lastOrNull { it.optString("name") == PKG }
            if (mine?.optString("state") != "failed") { load(); return }
            val said = job.optString("output").lines().filter { it.isNotBlank() }.takeLast(3).joinToString("\n")
            show("Try again", "Didn't work. The router says:\n$said") { install() }
        }
    }
}
