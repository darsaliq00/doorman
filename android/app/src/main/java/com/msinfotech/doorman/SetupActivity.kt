package com.msinfotech.doorman

import android.os.Bundle
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.launch

/**
 * Router setup: name, address and API token (from the router's QR code), plus
 * the Tailscale auth key the first time. Edits the router picked in the app,
 * or adds a new one when started with [ADD].
 */
class SetupActivity : AppCompatActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppLock.guardScreen(this)
        setContentView(R.layout.activity_setup)

        val prefs = Prefs(this)
        val adding = intent.getBooleanExtra(ADD, false) || prefs.routers.isEmpty()
        val name = findViewById<EditText>(R.id.routerName)
        val url = findViewById<EditText>(R.id.routerUrl)
        val token = findViewById<EditText>(R.id.token)
        val key = findViewById<EditText>(R.id.authKey)
        val status = findViewById<TextView>(R.id.status)
        val save = findViewById<Button>(R.id.save)
        val direct = findViewById<com.google.android.material.materialswitch.MaterialSwitch>(R.id.direct)
        val builtInOnly = listOf(R.id.signIn, R.id.signInStatus).map { findViewById<android.view.View>(it) } +
            (key.parent.parent as android.view.View)
        fun showMode(d: Boolean) {
            builtInOnly.forEach { it.visibility = if (d) android.view.View.GONE else android.view.View.VISIBLE }
            findViewById<TextView>(R.id.directHint).visibility = if (d) android.view.View.VISIBLE else android.view.View.GONE
            findViewById<Button>(R.id.scan).text = if (d) "Scan QR code from the router" else "2. Scan QR code from the router"
            findViewById<TextView>(R.id.intro).text = if (d)
                "Doorman talks to the Doorman package on your router.\n\nOn the router run: doorman pair, then scan its QR code " +
                    "(or type the router's address and token)."
            else getString(R.string.setup_intro)
        }
        findViewById<Button>(R.id.installNew).setOnClickListener {
            startActivity(android.content.Intent(this, RouterSetupActivity::class.java))
            finish()
        }
        direct.isChecked = !adding && prefs.current?.direct == true
        showMode(direct.isChecked)
        direct.setOnCheckedChangeListener { _, d -> showMode(d) }

        if (adding) {
            findViewById<MaterialToolbar>(R.id.toolbar).title = if (prefs.routers.isEmpty()) "Set up Doorman" else "Add a router"
            name.setText(if (prefs.routers.isEmpty()) "Home" else "Router ${prefs.routers.size + 1}")
            url.setText("")
        } else {
            findViewById<MaterialToolbar>(R.id.toolbar).title = "Router and app settings"
            name.setText(prefs.current?.name ?: "Home")
            url.setText(prefs.routerUrl)
            token.setText(prefs.token)
            findViewById<android.view.View>(R.id.webApp).visibility = android.view.View.VISIBLE
            WebApp.Settings(this, findViewById(R.id.webAppButton), findViewById(R.id.webAppStatus))
        }

        // Sign in with Tailscale: the login page opens in the browser; when the
        // user comes back the app checks the login finished.
        val signIn = findViewById<Button>(R.id.signIn)
        signInStatus = findViewById(R.id.signInStatus)
        showSignedIn(prefs.joined)
        signIn.setOnClickListener {
            if (Prefs(this).joined) {
                // Signed in already: offer to sign out (e.g. to use another account).
                confirm("Sign out of Tailscale?", "This phone leaves your tailnet. Doorman can't reach any router " +
                    "until you sign in again. Your routers and their keys stay in the app.", "Sign out") {
                    GuardService.stop(this)
                    Tailnet.reset(this)
                    showSignedIn(false)
                    signInStatus.text = "Signed out. Tap Sign in to sign in again."
                }
                return@setOnClickListener
            }
            signIn.isEnabled = false
            signInStatus.text = "Opening Tailscale login…"
            lifecycleScope.launch {
                try {
                    val link = Tailnet.beginLogin(this@SetupActivity)
                    if (link.isEmpty()) { showSignedIn(true); return@launch }
                    waitingForLogin = true
                    startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(link)))
                    signInStatus.text = "Log in on the page that opened, then come back here."
                    pollLogin()
                } catch (e: Exception) {
                    signInStatus.text = "Couldn't start Tailscale: ${e.message}"
                } finally {
                    signIn.isEnabled = true
                }
            }
        }

        // "doorman pair" (or an invite from the owner) shows a QR code with the
        // address, token and router name.
        val scan = registerForActivityResult(ScanContract()) { r ->
            val uri = r.contents?.let { android.net.Uri.parse(it) } ?: return@registerForActivityResult
            if (uri.scheme == "doorman" && uri.host == "pair") {
                uri.getQueryParameter("u")?.let { url.setText(it) }
                uri.getQueryParameter("t")?.let { token.setText(it) }
                uri.getQueryParameter("n")?.takeIf { it.isNotBlank() && adding }?.let { name.setText(it) }
                status.text = "Router details filled in from the QR code."
            } else {
                status.text = "That QR code isn't from \"doorman pair\"."
            }
        }
        findViewById<Button>(R.id.scan).setOnClickListener {
            scan.launch(ScanOptions().setPrompt("Scan the QR code from \"doorman pair\"").setBeepEnabled(false).setOrientationLocked(false))
        }

        save.setOnClickListener {
            val n = name.text.toString().trim().ifEmpty { "Router" }.take(30)
            val u = routerAddress(url.text.toString())
            val t = token.text.toString().trim()
            if (key.text.isNotBlank()) {
                Tailnet.reset(this)
                prefs.authKey = key.text.toString()
            }
            val d = direct.isChecked
            if (!d && !(prefs.joined || prefs.authKey.isNotEmpty())) {
                status.text = "First: Sign in with Tailscale (step 1)."
                return@setOnClickListener
            }
            if (u.isEmpty() || t.isEmpty()) {
                status.text = "Scan the router's QR code (step 2), or type its address and token."
                return@setOnClickListener
            }
            url.setText(u)   // show what the app really uses
            val previous = prefs.current
            // Added again (another address, say): the same router, not a second one.
            val before = if (adding) prefs.routers.firstOrNull { it.token == t } else previous
            val id = before?.id ?: prefs.newRouterId()
            prefs.saveRouter(Router(id, n, u, t, d, paused = before?.paused == true))

            save.isEnabled = false
            status.text = if (d) "Contacting the router…" else "Joining your tailnet and contacting the router…"
            lifecycleScope.launch {
                try {
                    val snap = Api(this@SetupActivity, id).list()
                    status.text = "Connected. ${snap.devices.size} devices on your network."
                    prefs.currentId = id
                    GuardService.start(this@SetupActivity)
                    finish()
                } catch (e: Exception) {
                    // Don't keep a router that doesn't answer; put back what was there.
                    if (before == null) prefs.removeRouter(id) else prefs.saveRouter(before)
                    previous?.let { prefs.currentId = it.id }
                    status.text = "Failed: ${e.message}"
                    save.isEnabled = true
                }
            }
        }
    }

    private lateinit var signInStatus: TextView
    private var waitingForLogin = false
    private var pollJob: kotlinx.coroutines.Job? = null

    private fun showSignedIn(yes: Boolean) {
        findViewById<Button>(R.id.signIn).apply {
            isEnabled = true
            text = if (yes) "1. Signed in with Tailscale ✓  (tap to sign out)" else "1. Sign in with Tailscale"
        }
        if (yes) signInStatus.text = "This phone is on your tailnet. Now scan the router's QR code."
    }

    /** Check every 2 s (for up to 10 minutes) whether the browser login finished. */
    private fun pollLogin() {
        pollJob?.cancel()
        pollJob = lifecycleScope.launch {
            repeat(300) {
                if (Tailnet.loginDone(this@SetupActivity)) {
                    waitingForLogin = false
                    showSignedIn(true)
                    return@launch
                }
                kotlinx.coroutines.delay(2000)
            }
            signInStatus.text = "Login not finished. Tap Sign in to try again."
            findViewById<Button>(R.id.signIn).isEnabled = true
        }
    }

    override fun onResume() {
        super.onResume()
        // Back from the browser: check straight away.
        if (waitingForLogin) pollLogin()
    }

    companion object {
        const val ADD = "add"
    }
}
