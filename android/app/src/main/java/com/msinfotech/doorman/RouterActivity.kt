package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.os.Bundle
import android.view.View
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.progressindicator.LinearProgressIndicator
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import tsbridge.Tsbridge
import java.net.URI

/**
 * The router's full web interface (LuCI), reached through the app's built-in
 * Tailscale node via a private local proxy (see tsbridge/proxy.go).
 */
class RouterActivity : AppCompatActivity() {
    private lateinit var web: WebView
    private lateinit var progress: LinearProgressIndicator

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_router)
        progress = findViewById(R.id.progress)
        web = findViewById(R.id.web)
        val toolbar = findViewById<MaterialToolbar>(R.id.toolbar)
        toolbar.setNavigationOnClickListener { finish() }
        toolbar.setOnMenuItemClickListener { web.reload(); true }

        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            useWideViewPort = true          // LuCI sets its own mobile viewport
            loadWithOverviewMode = false
            builtInZoomControls = true
            displayZoomControls = false
        }
        web.webViewClient = object : WebViewClient() {
            // Keep every page of the proxy inside this screen.
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                request.url.host != "127.0.0.1" && request.url.host != directHost

            // Devices at home make their own certificates: ask once per page, like a browser does.
            override fun onReceivedSslError(view: WebView, handler: android.webkit.SslErrorHandler, e: android.net.http.SslError) {
                if (mode != DEVICE || java.net.URI(e.url).host != directHost) { handler.cancel(); return }
                if (trusted) { handler.proceed(); return }
                MaterialAlertDialogBuilder(this@RouterActivity).setTitle("Open it anyway?")
                    .setMessage("$deviceName made its own certificate, so nobody can confirm that this page is really from it. That's normal for devices at home.")
                    .setPositiveButton("Open") { _, _ -> trusted = true; handler.proceed() }
                    .setNegativeButton("Cancel") { _, _ -> handler.cancel(); finish() }.setCancelable(false).show()
            }

            // Direct connection: the terminal asks for its one-time password.
            override fun onReceivedHttpAuthRequest(view: WebView, handler: android.webkit.HttpAuthHandler, host: String?, realm: String?) {
                if (mode == DEVICE) { askLogin(handler); return }
                val c = basicAuth
                if (c != null && host == directHost) handler.proceed(c.first, c.second) else handler.cancel()
            }

            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                progress.visibility = View.VISIBLE
            }

            override fun onPageFinished(view: WebView, url: String?) {
                progress.visibility = View.GONE
                if (mode == LUCI) toolbar.title = view.title?.substringBefore(" - LuCI")?.ifBlank { null } ?: "Router settings"
            }
        }
        CookieManager.getInstance().setAcceptCookie(true)

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (web.canGoBack()) web.goBack() else finish()
            }
        })

        mode = intent.getStringExtra(MODE) ?: LUCI
        if (Prefs(this).current?.direct == true) toolbar.subtitle = "Direct connection"
        if (mode == TERMINAL) {
            // The terminal draws its own screen; no zooming, keep it sharp.
            web.settings.useWideViewPort = false
            web.settings.builtInZoomControls = false
            toolbar.title = "Terminal"
            val text = TerminalText(this, web)
            toolbar.menu.clear()
            toolbar.inflateMenu(R.menu.terminal)
            toolbar.setOnMenuItemClickListener {
                when (it.itemId) {
                    R.id.menu_copy -> text.copy()
                    R.id.menu_paste -> text.paste()
                    else -> web.reload()
                }
                true
            }
        } else if (mode == ADGUARD) toolbar.title = "AdGuard Home"
        else if (mode == DEVICE) {
            toolbar.title = deviceName
            // Logins on the pages of one device never reach another one.
            CookieManager.getInstance().removeAllCookies(null)
            android.webkit.WebStorage.getInstance().deleteAllData()
        }

        lifecycleScope.launch {
            try {
                val host = URI(Prefs(this@RouterActivity).routerUrl).host
                val api = Api(this@RouterActivity)
                if (mode == DEVICE) { openDevice(api, host, toolbar); return@launch }
                if (api.direct) { openDirect(api, host); return@launch }
                // Reached through another router: these pages aren't, so straight to it, at home.
                Relay.near(this@RouterActivity, Prefs(this@RouterActivity).current)?.let { openDirect(api, it); return@launch }
                Tailnet.ensureUp(this@RouterActivity)
                val proxy = when (mode) {
                    TERMINAL -> {
                        // A one-time terminal session; its password goes with every request.
                        val t = api.post("terminal")
                        withContext(Dispatchers.IO) { Tsbridge.startWeb("$host:${t.optInt("port")}", "/", t.optString("auth")) }
                    }
                    ADGUARD -> {
                        val g = api.post("adguard_web")
                        withContext(Dispatchers.IO) { Tsbridge.startWeb("$host:${g.optInt("port")}", "/", g.optString("auth")) }
                    }
                    else -> {
                        // Ask the router for a LuCI login session so LuCI opens logged
                        // in; older router versions without it just show the login page.
                        val sid = try { api.post("luci_session").optString("sid") } catch (e: Exception) { "" }
                        withContext(Dispatchers.IO) { Tsbridge.startProxy("$host:80", sid) }
                    }
                }
                val (port, secret) = proxy.split("|")
                web.loadUrl("http://127.0.0.1:$port/__dg_auth?k=$secret")
            } catch (e: CancellationException) { throw e
            } catch (e: Exception) {
                if (isFinishing) return@launch
                // Not a toast: Android cuts those after two lines, and the reason can be longer.
                MaterialAlertDialogBuilder(this@RouterActivity)
                    .setTitle(toolbar.title).setMessage("Can't open it: ${e.message}")
                    .setPositiveButton("OK", null)
                    .setOnDismissListener { finish() }
                    .show()
            }
        }
    }

    private var onLan = false
    private fun cm() = getSystemService(CONNECTIVITY_SERVICE) as android.net.ConnectivityManager

    private val deviceName get() = intent.getStringExtra("name") ?: "Device"
    private var trusted = false
    private var opened = 0          // the port the router opened for this page

    /** The page of a device at home: straight when this phone is there too, else passed on by the router. */
    private suspend fun openDevice(api: Api, host: String, toolbar: MaterialToolbar) {
        val ip = intent.getStringExtra("ip").orEmpty(); val port = intent.getIntExtra("port", 80); val https = intent.getBooleanExtra("https", false)
        val straight = api.direct || Relay.near(this, Prefs(this).current) != null || run {
            val at = api.get("walk")
            withContext(Dispatchers.IO) { !at.has("error") && DeviceWeb.atHome(this@RouterActivity, at) }
        }
        if (straight) {
            toolbar.subtitle = "Straight to $ip"
            directHost = ip
            Lan.networkFor(this, ip)?.let { onLan = cm().bindProcessToNetwork(it) }
            web.loadUrl("${if (https) "https" else "http"}://$ip:$port/")
            return
        }
        if (https) throw IllegalStateException("this page is encrypted with the device's own certificate. The app opens such pages only at home, on your WiFi. " +
            "If the device has another page without encryption, that one works from away too.")
        Tailnet.ensureUp(this)
        val r = api.post("page_open", org.json.JSONObject().put("mac", intent.getStringExtra("mac")).put("port", port))
        opened = r.optInt("port")
        toolbar.subtitle = "Through your router, for ${r.optInt("minutes")} minutes"
        val (p, secret) = withContext(Dispatchers.IO) { Tsbridge.startWeb("$host:$opened", "/", "") }.split("|")
        web.loadUrl("http://127.0.0.1:$p/__dg_auth?k=$secret")
    }

    /** Printers and cameras often ask for a name and password this way. */
    private fun askLogin(handler: android.webkit.HttpAuthHandler) = formDialogOr("Sign in to $deviceName", listOf(Triple("Name", "", TEXT), Triple("Password", "", PASSWORD)),
        { handler.cancel() }) { (u, p) -> handler.proceed(u, p) }

    private var mode = LUCI
    private var directHost: String? = null
    private var basicAuth: Pair<String, String>? = null

    /** Direct connection: open the router's pages straight, no local proxy. */
    private suspend fun openDirect(api: Api, host: String) {
        directHost = host
        // Home WiFi without internet while mobile data is on: these pages must use the WiFi.
        Lan.networkFor(this, host)?.let { onLan = cm().bindProcessToNetwork(it) }
        val cookies = CookieManager.getInstance()
        when (mode) {
            TERMINAL -> {
                val t = api.post("terminal")
                basicAuth = decodeBasic(t.optString("auth"))
                // A clear reason instead of the browser's error page.
                val port = t.optInt("port")
                withContext(Dispatchers.IO) {
                    try { java.net.Socket().use { it.connect(java.net.InetSocketAddress(host, port), 6000) } }
                    catch (e: java.io.IOException) {
                        throw IllegalStateException("the terminal started, but this phone can't reach port $port on the router. " +
                            "If you connect through your own VPN, allow that port there.")
                    }
                }
                web.loadUrl("http://$host:${t.optInt("port")}/")
            }
            ADGUARD -> {
                // AdGuard Home keeps its login in a cookie: log in once, hand it over.
                val g = api.post("adguard_web")
                val base = "http://$host:${g.optInt("port")}"
                val (user, pass) = decodeBasic(g.optString("auth")) ?: ("" to "")
                val cookie = withContext(Dispatchers.IO) {
                    val c = java.net.URL("$base/control/login").openConnection() as java.net.HttpURLConnection
                    try {
                        c.requestMethod = "POST"; c.doOutput = true; c.connectTimeout = 10_000
                        c.setRequestProperty("Content-Type", "application/json")
                        c.outputStream.use { it.write(org.json.JSONObject().put("name", user).put("password", pass).toString().toByteArray()) }
                        c.responseCode
                        c.headerFields["Set-Cookie"].orEmpty().firstOrNull { it.startsWith("agh_session=") }
                    } finally { c.disconnect() }
                }
                if (cookie != null) cookies.setCookie(base, cookie.substringBefore(';') + "; path=/")
                web.loadUrl("$base/")
            }
            else -> {
                val sid = try { api.post("luci_session").optString("sid") } catch (e: Exception) { "" }
                if (sid.isNotEmpty()) cookies.setCookie("http://$host", "sysauth_http=$sid; path=/cgi-bin/luci/")
                cookies.flush()
                web.loadUrl("http://$host/cgi-bin/luci/")
            }
        }
    }

    private fun decodeBasic(h: String): Pair<String, String>? {
        if (!h.startsWith("Basic ")) return null
        val s = String(android.util.Base64.decode(h.removePrefix("Basic "), android.util.Base64.DEFAULT))
        return s.substringBefore(':') to s.substringAfter(':')
    }

    override fun onDestroy() {
        if (onLan) cm().bindProcessToNetwork(null)
        Tsbridge.stopProxy()
        web.destroy()
        if (mode == DEVICE) {
            CookieManager.getInstance().removeAllCookies(null)
            android.webkit.WebStorage.getInstance().deleteAllData()
        }
        if (opened > 0) {
            val app = applicationContext; val port = opened
            kotlinx.coroutines.CoroutineScope(Dispatchers.IO).launch {
                try { Api(app).post("page_close", org.json.JSONObject().put("port", port)) } catch (e: Exception) {}
            }
        }
        // End the terminal session on the router right away.
        if (mode == TERMINAL) {
            val app = applicationContext
            kotlinx.coroutines.CoroutineScope(Dispatchers.IO).launch {
                try { Api(app).post("terminal_stop") } catch (e: Exception) {}
            }
        }
        super.onDestroy()
    }

    companion object {
        const val MODE = "mode"
        const val LUCI = "luci"
        const val TERMINAL = "terminal"
        const val ADGUARD = "adguard"
        const val DEVICE = "device"
    }
}
