package com.msinfotech.doorman

import android.content.Intent
import android.net.Uri
import kotlinx.coroutines.launch
import androidx.lifecycle.lifecycleScope

/**
 * Router → Doorman in the browser: opens http://doorman.lan when the web
 * app is on the router, otherwise its page in the Store to install it.
 */
object WebApp {
    private const val PKG = "doorman-web"
    private const val URL = "http://doorman.lan"

    fun open(a: MainActivity) {
        a.lifecycleScope.launch {
            val p = try { a.api.get("pkg_info", "name=$PKG") } catch (e: Exception) { a.toast(e.message ?: "error"); return@launch }
            when {
                p.has("error") -> a.info("Doorman in the browser",
                    "Update Doorman on the router to 4.0.1 or newer (Router → Check for updates), then install it from here. " +
                    "It also needs the router to be online, since it comes from Doorman's GitHub releases.")
                p.optBoolean("installed") -> a.confirm("Doorman in the browser",
                    "Open $URL on any computer or phone on your home network and sign in with the router password, " +
                    "or with a Doorman key for people you invited.\n\nIt works only at home, on the router's own network.",
                    "Open it here") { a.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(URL))) }
                else -> a.openStorePackage(PKG)
            }
        }
    }
}
