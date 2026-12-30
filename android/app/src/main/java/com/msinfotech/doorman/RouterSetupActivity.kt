package com.msinfotech.doorman

import android.content.Intent
import android.graphics.Typeface
import android.net.Uri
import android.os.Bundle
import android.text.InputType
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.button.MaterialButton
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Set up Doorman on a router from the phone: the router's address and admin
 * password are enough. Over SSH the app checks the router, copies the Doorman
 * package to it and installs it (no internet needed: the package is in the app),
 * optionally installs and signs in Tailscale for use away from home, and pairs
 * the app with the router's token. The password is never saved.
 */
class RouterSetupActivity : AppCompatActivity() {
    private lateinit var host: TextInputEditText
    private lateinit var user: TextInputEditText
    private lateinit var pass: TextInputEditText
    private lateinit var remote: MaterialSwitch
    private lateinit var go: MaterialButton
    private lateinit var steps: LinearLayout
    private lateinit var bar: LinearProgressIndicator
    private lateinit var status: TextView
    private lateinit var details: TextView
    private val log = StringBuilder()
    private var waitingForBrowser = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppLock.guardScreen(this)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), 0, dp(20), dp(24))
        }
        setContentView(ScrollView(this).apply { fitsSystemWindows = true; addView(root) })
        root.addView(MaterialToolbar(this).apply {
            title = "Set up a router"
            setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
            setNavigationOnClickListener { finish() }
        }, LinearLayout.LayoutParams(-1, -2).apply { marginStart = -dp(16); marginEnd = -dp(16) })
        root.addView(TextView(this).apply {
            text = "Doorman installs itself on your OpenWrt router. Connect this phone to the router's WiFi, " +
                "then type the router's address and its admin (LuCI) password. " +
                "The router doesn't need internet for this.\n\n" +
                "The password is only used for this setup and is never saved."
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
        })
        fun field(hint: String, value: String, type: Int): TextInputEditText {
            val l = TextInputLayout(this, null, com.google.android.material.R.attr.textInputOutlinedStyle).apply { this.hint = hint }
            val e = TextInputEditText(l.context).apply { setText(value); inputType = type }
            l.addView(e)
            if (type and InputType.TYPE_TEXT_VARIATION_PASSWORD != 0) l.endIconMode = TextInputLayout.END_ICON_PASSWORD_TOGGLE
            root.addView(l, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
            return e
        }
        host = field("Router address", Lan.gateway(this) ?: "192.168.1.1", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI)
        user = field("Username", "root", InputType.TYPE_CLASS_TEXT)
        pass = field("Password (blank if none is set yet)", "", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD)
        remote = MaterialSwitch(this).apply {
            text = "Also use it away from home (installs Tailscale on the router, about 12 MB; needs internet)"
            isChecked = true
        }
        root.addView(remote, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        go = MaterialButton(this).apply { text = "Set up"; setOnClickListener { start() } }
        root.addView(go, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })

        bar = LinearProgressIndicator(this).apply { isIndeterminate = true; visibility = View.GONE; trackCornerRadius = dp(3) }
        root.addView(bar, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })
        status = TextView(this).apply { setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleMedium) }
        root.addView(status, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        steps = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(steps)
        val toggle = MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle).apply {
            text = "Show details"; visibility = View.GONE
        }
        details = TextView(this).apply {
            typeface = Typeface.MONOSPACE; textSize = 11f; visibility = View.GONE; setTextIsSelectable(true)
        }
        toggle.setOnClickListener {
            val show = details.visibility != View.VISIBLE
            details.visibility = if (show) View.VISIBLE else View.GONE
            toggle.text = if (show) "Hide details" else "Show details"
        }
        root.addView(toggle); root.addView(details)
        detailsToggle = toggle
    }

    private lateinit var detailsToggle: MaterialButton

    private fun note(s: String) {
        log.append(s).append('\n')
        details.text = log.takeLast(6000)
    }

    private var current: TextView? = null
    private fun step(text: String) {
        current?.let { it.text = "✓  " + it.text.removePrefix("•  ") }
        current = TextView(this).apply {
            this.text = "•  $text"
            setPadding(0, dp(6), 0, 0)
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyLarge)
        }
        steps.addView(current)
        note("== $text")
    }

    private fun start() {
        val h = host.text.toString().trim()
        val u = user.text.toString().trim().ifEmpty { "root" }
        val p = pass.text.toString()
        if (h.isEmpty()) { status.text = "Type the router's address."; return }
        go.isEnabled = false; remote.isEnabled = false
        steps.removeAllViews(); current = null; log.setLength(0)
        bar.visibility = View.VISIBLE; bar.isIndeterminate = true
        detailsToggle.visibility = View.VISIBLE
        status.text = "Setting up…"
        lifecycleScope.launch {
            val ssh = RouterSsh(this@RouterSetupActivity, h)
            try {
                run(ssh, u, p)
            } catch (e: Exception) {
                current?.let { it.text = "✗  " + it.text.removePrefix("•  ") }
                status.text = "Didn't work: ${e.message}"
                note("!! ${e.message}")
                if (e.message?.contains("different SSH key") == true) {
                    go.text = "Forget this router's key"
                    go.setOnClickListener { ssh.forgetKey(); go.text = "Set up"; go.setOnClickListener { start() }; status.text = "Key forgotten. Tap Set up again." }
                }
                go.isEnabled = true; remote.isEnabled = true
                bar.visibility = View.GONE
            } finally {
                ssh.close()
            }
        }
    }

    /** Run router-setup.sh with an action; returns its @@info values, throws on @@fail. */
    private suspend fun script(ssh: RouterSsh, args: String): Map<String, String> {
        val info = mutableMapOf<String, String>()
        var failed: String? = null
        ssh.exec("sh /tmp/doorman-setup.sh $args") { line ->
            when {
                line.startsWith("@@info ") -> line.removePrefix("@@info ").split("=", limit = 2).let { if (it.size == 2) info[it[0]] = it[1] }
                line.startsWith("@@fail ") -> failed = line.removePrefix("@@fail ")
                line.startsWith("@@step ") -> runOnUiThread {
                    when (line.removePrefix("@@step ")) {
                        "update" -> step("Getting the package lists")
                        "install" -> step("Installing")
                        "start" -> step("Starting Doorman")
                    }
                }
                line.startsWith("@@") -> {}
                else -> runOnUiThread { note(line) }
            }
        }
        failed?.let { throw Exception(it) }
        return info
    }

    private suspend fun run(ssh: RouterSsh, u: String, p: String) {
        val h = ssh.host
        step("Connecting to $h")
        ssh.connect(u, p)
        note("SSH key ${ssh.fingerprint}")
        ssh.upload("/tmp/doorman-setup.sh", RouterPackage.script(this))

        step("Checking the router")
        val info = script(ssh, "check")
        note(info.entries.joinToString("\n") { "${it.key}: ${it.value}" })
        val model = info["model"].orEmpty().ifEmpty { "OpenWrt router" }
        status.text = "$model · OpenWrt ${info["release"]}"
        val have = info["doorman"].orEmpty()
        val mine = Updater.appVersion(this)
        if (have.isEmpty() || have == "old" || Updater.newer(mine, have)) {
            step(if (have.isEmpty()) "Getting Doorman $mine for the router" else "Updating Doorman on the router ($have → $mine)")
            val pkg = RouterPackage.get(this, info["ext"] ?: "apk") { note(it) }
            val f = "/tmp/doorman-setup." + (info["ext"] ?: "apk")
            ssh.upload(f, pkg)
            script(ssh, "install $f")
        } else step("Doorman $have is already on the router")

        var url: String
        val direct: Boolean
        val offline = info["online"] != "1"
        if (remote.isChecked && offline) step("No internet on the router: skipping Tailscale for now")
        // Small devices (some switches) have no room for it: set up for home then.
        val noRoom = info["tailscale"] != "1" && info["tailscale_fits"] == "0"
        if (remote.isChecked && !offline && noRoom) step("Not enough space for Tailscale: setting up for use at home")
        if (remote.isChecked && !offline && !noRoom) {
            if (info["tailscale"] != "1") {
                step("Installing Tailscale")
                script(ssh, "tailscale")
            }
            step("Signing the router in to Tailscale")
            var ts = tsLogin(ssh)
            if (ts.optString("tailscale") != "running") {
                val link = ts.optString("auth_url")
                if (link.isEmpty()) throw Exception("Tailscale on the router didn't give a login link (state: ${ts.optString("tailscale")}).")
                status.text = "Log in on the page that opens, with the same account you'll use in this app. Then come back."
                waitingForBrowser = true
                startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)))
                for (i in 0 until 200) {
                    delay(3000)
                    ts = tsLogin(ssh)
                    if (ts.optString("tailscale") == "running" && ts.optString("tailscale_ip").isNotEmpty()) break
                }
                if (ts.optString("tailscale") != "running") throw Exception("The router's Tailscale login didn't finish. Tap Set up to try again.")
            }
            note("router tailscale ip ${ts.optString("tailscale_ip")}")
            // The phone joins the same tailnet through the app's built-in Tailscale.
            val prefs = Prefs(this)
            if (!prefs.joined) {
                step("Signing this phone in to Tailscale")
                val link = Tailnet.beginLogin(this)
                if (link.isNotEmpty()) {
                    status.text = "Now log in once more for this phone (same account)."
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)))
                    var ok = false
                    for (i in 0 until 200) { delay(3000); if (Tailnet.loginDone(this)) { ok = true; break } }
                    if (!ok) throw Exception("This phone's Tailscale login didn't finish. Tap Set up to try again.")
                }
            }
            url = "http://${ts.optString("tailscale_ip")}:8099"
            direct = false
        } else {
            url = ""
            direct = true
        }

        step("Pairing this app with the router")
        val out = StringBuilder()
        if (ssh.exec("doorman pair --json") { out.append(it).append('\n') } != 0) throw Exception("doorman pair failed: ${out.take(200)}")
        val pair = JSONObject(out.toString().substring(out.indexOf("{")))
        if (direct) url = "http://${pair.optString("lan_ip").ifEmpty { ssh.host }}:8099"
        val prefs = Prefs(this)
        // Set up again (e.g. for Tailscale later): the same router, not a second one.
        val before = prefs.routers.firstOrNull { it.token == pair.getString("token") }
        val id = before?.id ?: prefs.newRouterId()
        val name = before?.name ?: pair.optString("name").takeIf { it.isNotBlank() && it != "OpenWrt" } ?: if (prefs.routers.isEmpty()) "Home" else "Router ${prefs.routers.size + 1}"
        prefs.saveRouter(Router(id, name, url, pair.getString("token"), direct, before?.paused == true))

        step("Checking the app can reach Doorman")
        var reached = false
        for (i in 0 until 10) {
            try { Api(this, id).list(); reached = true; break } catch (e: Exception) { note("not yet: ${e.message}"); delay(3000) }
            // Refused over Tailscale: the router may be signed in without its
            // address on tailscale0. Running the login check again repairs it.
            if (i == 3 && !direct) { note("checking Tailscale on the router"); tsLogin(ssh) }
        }
        if (!reached) {
            if (before != null) prefs.saveRouter(before) else prefs.removeRouter(id)
            throw Exception(if (direct) "Doorman is installed, but the app can't reach it at $url yet."
                else "Doorman is installed, but the app can't reach it at $url. Check that Tailscale is on in this phone with the same account as the router, then tap Set up again.")
        }
        prefs.currentId = id
        if (before == null) prefs.quickSetupPending = true
        current?.let { it.text = "✓  " + it.text.removePrefix("•  ") }
        bar.visibility = View.GONE
        status.text = "Done. Doorman is set up on $name." +
            (if (remote.isChecked && noRoom) "\n\nThis device has no room for Tailscale (about 12 MB), so Doorman works on it only at home." else "") + if (offline)
            "\n\nThe router has no internet yet, so Doorman works at home for now. Data graphs are added by themselves once it is online." +
                (if (remote.isChecked && !noRoom) " For use away from home, run this setup again then." else "") else ""
        if (remote.isChecked && noRoom) offerRelay(id)
        GuardService.start(this)
        go.text = "Open Doorman"; go.isEnabled = true
        go.setOnClickListener {
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP))
            finish()
        }
    }

    /** No room for Tailscale: the main router can pass the app's questions on to it. */
    private fun offerRelay(id: String) {
        val prefs = Prefs(this)
        val r = prefs.router(id) ?: return
        val main = Relay.choices(prefs, r).ifEmpty { return }
        MaterialAlertDialogBuilder(this).setTitle("Use ${r.name} away from home too?")
            .setMessage(main.singleOrNull()?.let { Relay.TEXT.format(r.name, it.name) } ?: "Another router can pass the app's questions on to it. Tap the title bar in the app, then \"Reach this one away from home too\".")
            .setNegativeButton(if (main.size == 1) "Only at home" else "OK", null)
            .apply {
                if (main.size == 1) setPositiveButton("Turn on") { _, _ ->
                    status.text = "Asking ${main[0].name}…"
                    go.isEnabled = false
                    lifecycleScope.launch {
                        try { Relay.on(this@RouterSetupActivity, r, main[0]); status.text = "Done. ${r.name} works at home and away, through ${main[0].name}." }
                        catch (e: kotlinx.coroutines.CancellationException) { throw e }
                        catch (e: Exception) { status.text = "Doorman is set up on ${r.name}, but only for use at home.\n\n${e.message}" }
                        go.isEnabled = true
                    }
                }
            }.show()
    }

    private suspend fun tsLogin(ssh: RouterSsh): JSONObject {
        val out = StringBuilder()
        ssh.exec("doorman tailscale-login") { out.append(it).append('\n') }
        val i = out.indexOf("{")
        return if (i >= 0) try { JSONObject(out.substring(i)) } catch (e: Exception) { JSONObject() } else JSONObject()
    }
}
