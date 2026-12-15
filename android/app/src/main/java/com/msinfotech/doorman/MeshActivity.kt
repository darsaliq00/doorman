package com.msinfotech.doorman

import android.content.Context
import android.graphics.Typeface
import android.os.Bundle
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.button.MaterialButton
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * WiFi → Mesh WiFi: the routers linked to this one over WiFi, and adding one.
 *
 * Adding goes in stages:
 *   1. the main router gets a mesh network (through Doorman's API)
 *   2. AUTO: cable between the two. The main router keeps that port apart from
 *      the home network and opens a tunnel to the new router; through it the
 *      app sets the password and an address of its own (SSH end to end)
 *   3. over the cable: mesh link and WiFi names
 *   4. cable out: the second router joins the home network over the mesh
 * When the main router can't do 2, or the second one has a password already,
 * it goes by hand: CONNECT (phone on the second router's WiFi), then CABLE.
 * The stage is remembered, so the app may be closed in between. The second
 * router's password is only kept in the field on screen, never saved.
 * The work on both routers is done by router/doorman/mesh.sh.
 */
class MeshActivity : AppCompatActivity() {
    private enum class Stage { STATUS, AUTO, CONNECT, CABLE, UNPLUG, DONE }

    private val api by lazy { Api(this) }
    private val saved by lazy { getSharedPreferences("mesh", Context.MODE_PRIVATE) }
    private lateinit var page: ScrollView
    private lateinit var body: LinearLayout
    private lateinit var work: LinearLayout
    private lateinit var bar: LinearProgressIndicator
    private lateinit var status: TextView
    private lateinit var steps: LinearLayout
    private lateinit var details: TextView
    private lateinit var detailsToggle: MaterialButton
    private var go: MaterialButton? = null
    private val log = StringBuilder()
    private var busy = false
    private var viewer = false
    private var mesh: JSONObject? = null

    // What was typed, kept while the screen is open.
    private var host = ""
    private var user = "root"
    private var pass = ""
    private var name = ""

    /** What the main router planned for the new one (no passwords), and how far we are. */
    private var plan: JSONObject?
        get() = saved.getString("plan", null)?.let { try { JSONObject(it) } catch (e: Exception) { null } }
            ?.takeIf { it.optString("router") == Prefs(this).current?.id }
        set(v) { saved.edit().putString("plan", v?.toString()).apply() }

    private fun stage(): Stage = try { Stage.valueOf(plan?.optString("stage") ?: "STATUS") } catch (e: Exception) { Stage.STATUS }
    private fun goTo(s: Stage) { plan = (plan ?: JSONObject()).put("stage", s.name); clearWork(); render(); page.scrollTo(0, 0) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppLock.guardScreen(this)
        night = resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), 0, dp(16), dp(24)) }
        page = ScrollView(this).apply { fitsSystemWindows = true; addView(root) }
        setContentView(page)
        root.addView(MaterialToolbar(this).apply {
            title = "Mesh WiFi"
            setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
            setNavigationOnClickListener { finish() }
        }, LinearLayout.LayoutParams(-1, -2).apply { marginStart = -dp(12); marginEnd = -dp(12) })
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(body)

        work = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(4), 0, dp(4), 0) }
        bar = LinearProgressIndicator(this).apply { isIndeterminate = true; trackCornerRadius = dp(3) }
        status = TextView(this).apply { setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleMedium) }
        steps = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        details = TextView(this).apply { typeface = Typeface.MONOSPACE; textSize = 11f; setTextIsSelectable(true) }
        detailsToggle = MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle).apply {
            setOnClickListener { showDetails(details.visibility != View.VISIBLE) }
        }
        work.addView(bar, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })
        work.addView(status, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        work.addView(steps); work.addView(detailsToggle, LinearLayout.LayoutParams(-2, -2)); work.addView(details)
        root.addView(work)
        clearWork()
        render()
        refresh()
    }

    // The screen isn't rebuilt on its own, so a running step isn't cut off.
    // Dark or light mode needs a rebuild for its colours: do it when idle.
    private var recolour = false
    private var night = 0

    override fun onConfigurationChanged(c: android.content.res.Configuration) {
        super.onConfigurationChanged(c)
        val n = c.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK
        if (n == night) return
        night = n
        if (busy) recolour = true else recreate()
    }

    private fun showDetails(on: Boolean) {
        details.visibility = if (on) View.VISIBLE else View.GONE
        detailsToggle.text = if (on) "Hide details" else "Show details"
    }

    // --- The page ---

    private var loadError: String? = null

    private fun refresh() {
        lifecycleScope.launch {
            try {
                mesh = api.get("mesh")
                viewer = try { api.get("whoami").optString("role") == "viewer" } catch (e: Exception) { false }
                loadError = mesh?.optString("error")?.takeIf { it.isNotEmpty() }?.let {
                    if (it == "unknown action") "Doorman on your router is older than this app. Update it first (Router page), then come back." else it
                }
            } catch (e: CancellationException) { throw e
            } catch (e: Exception) { loadError = e.message }
            if (stage() == Stage.STATUS && !busy) render()
        }
    }

    private fun render() {
        body.removeAllViews()
        go = null
        when (stage()) {
            Stage.STATUS -> renderStatus()
            Stage.AUTO -> renderAuto()
            Stage.CONNECT -> renderConnect()
            Stage.CABLE -> renderCable()
            Stage.UNPLUG -> renderUnplug()
            Stage.DONE -> renderDone()
        }
    }

    private fun text(s: String, top: Int = 8) = body.addView(TextView(this).apply {
        text = s
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
        setPadding(dp(4), dp(top), dp(4), dp(8))
    })

    private fun heading(s: String) = body.addView(TextView(this).apply {
        text = s
        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleLarge)
        setPadding(dp(4), dp(8), dp(4), 0)
    })

    private fun mainButton(label: String, onClick: () -> Unit) {
        go = MaterialButton(this).apply { text = label; isAllCaps = false; setOnClickListener { if (!busy) onClick() } }
        body.addView(go, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
    }

    private fun linkButton(label: String, onClick: () -> Unit) {
        body.addView(MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle).apply {
            text = label; isAllCaps = false; setOnClickListener { if (!busy) onClick() }
        }, LinearLayout.LayoutParams(-1, -2))
    }

    private fun field(hint: String, value: String, type: Int, onChange: (String) -> Unit) {
        val l = TextInputLayout(this, null, com.google.android.material.R.attr.textInputOutlinedStyle).apply { this.hint = hint }
        val e = TextInputEditText(l.context).apply {
            setText(value); inputType = type
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: android.text.Editable?) = onChange(s.toString())
            })
        }
        l.addView(e)
        if (type == PASSWORD) l.endIconMode = TextInputLayout.END_ICON_PASSWORD_TOGGLE
        body.addView(l, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })
    }

    private fun renderStatus() {
        text("A second OpenWrt router spreads your WiFi to more rooms. It connects to this router over encrypted WiFi, " +
            "so no cable is needed between them, and your devices stay on one network.")
        val m = mesh
        if (loadError != null) { body.card { row("Can't show the mesh", loadError) }; return }
        if (m == null) { body.card { row("Loading…") }; return }
        val on = m.optBoolean("on")
        val list = m.optJSONArray("routers")?.objects().orEmpty()
        body.card {
            row(if (!on) "Mesh is off" else if (m.optBoolean("up")) "Mesh is on" else "Mesh is on, but not running",
                if (on) "5 GHz, channel ${m.optString("channel")}" else "It's turned on when you add a router", icon = R.drawable.ic_wifi)
        }
        if (list.isNotEmpty()) body.sectionTitle("Mesh routers")
        list.forEach { r ->
            val label = r.optString("name").ifEmpty { "Router ${r.optString("mac")}" }
            val info = if (!r.optBoolean("linked")) "Not connected"
                else "${signalWord(r.optInt("signal"))} signal (${r.optInt("signal")} dBm) · up to ${r.optInt("tx_mbit")} Mbit/s"
            val ip = r.optString("ip")
            body.card {
                if (viewer || ip.isEmpty()) row(label, info, icon = R.drawable.ic_m_router)
                else row(label, "$info\n$ip", icon = R.drawable.ic_m_router) { nodeMenu(r, label) }
            }
        }
        if (viewer) return
        mainButton("Add a mesh router") { startAdding(on) }
        if (on) linkButton("Turn the mesh off") { turnOff(list.any { it.optBoolean("linked") }) }
    }

    private fun signalWord(dbm: Int) = when { dbm >= -60 -> "Strong"; dbm >= -70 -> "Good"; dbm >= -78 -> "Weak"; else -> "Very weak" }

    private fun renderAuto() {
        heading("Prepare the second router")
        text("${plan?.optString("name")} needs OpenWrt, freshly installed or reset, and power. Its WiFi may be off.\n\n" +
            "Have a network cable ready, but don't plug it in yet. If it's already between the two routers, unplug it.\n\n" +
            "Tap Start. The app tells you when to plug it in. Stay on your home WiFi.")
        if (pass.isEmpty()) {
            field("New password for the second router", "", PASSWORD) { pass = it }
            text("At least 8 characters. You need it to open the router's own settings later.", 4)
        }
        mainButton("Start") { linkNode() }
        linkButton("It already has a password: set it up by hand") {
            pass = ""; plan = plan?.put("by_hand", true); goTo(Stage.CONNECT)
        }
        body.addView(MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle).apply {
            text = "Stop"; isAllCaps = false
            setOnClickListener { if (busy) closeLink(false) else cancelAdding() }
        }, LinearLayout.LayoutParams(-1, -2))
    }

    private fun renderConnect() {
        heading("Connect to the second router")
        plan?.optString("auto_why")?.takeIf { it.isNotEmpty() }?.let { text("This goes by hand, because your main router can't do it over the cable: $it.") }
        text("Your main router is ready. Now:\n\n" +
            "1.  Switch the second router on, near the main one. It needs OpenWrt, its WiFi on, and a password set " +
            "(in a browser: System → Administration).\n" +
            "2.  Connect this phone to the second router's WiFi. Android may say it has no internet: stay connected.\n" +
            "3.  Type its address and password.\n\n" +
            "If it's already plugged into your home network with an address of its own, stay on your home WiFi and type that address.")
        field("Second router's address", host.ifEmpty { "192.168.1.1" }, IP) { host = it }
        field("Username", user, TEXT) { user = it }
        field("Password", pass, PASSWORD) { pass = it }
        field("Name in Doorman", name.ifEmpty { plan?.optString("name").orEmpty().ifEmpty { "Upstairs" } }, TEXT) { name = it }
        text("The password is only used for this setup and is never saved.", 4)
        mainButton("Continue") { connect() }
        linkButton("Cancel") { cancelAdding() }
    }

    private fun renderCable() {
        heading("Cable and home WiFi")
        if (plan?.optBoolean("auto") == true && plan?.optString("auto_why").isNullOrEmpty() && plan?.optBoolean("by_hand") != true)
            text("The second router is prepared, its address is ${plan?.optString("node_ip")}. Leave the cable in and this phone on your home WiFi. " +
                "It gets its mesh WiFi and your WiFi names now.")
        else text("The second router's address is now ${plan?.optString("node_ip")}.\n\n" +
            "1.  Plug a network cable from a LAN port of the main router into a LAN port of the second one. Not the WAN port.\n" +
            "2.  Connect this phone to your home WiFi again.\n" +
            "3.  Tap Continue.\n\n" +
            "The second router gets its mesh WiFi and your WiFi names over the cable. The cable is only needed for this.")
        if (pass.isEmpty()) field("Second router's password", "", PASSWORD) { pass = it }
        mainButton("Continue") { setUpNode() }
        linkButton("Start over") { cancelAdding() }
    }

    private fun renderUnplug() {
        heading("Unplug the cable")
        text("The two routers are linked over WiFi. Now unplug the cable between them.\n\n" +
            "The second router notices and joins your home network by itself, in about a minute. " +
            "Keep this phone on your main router's WiFi until then.")
        if (pass.isEmpty()) field("Second router's password", "", PASSWORD) { pass = it }
        mainButton("It's unplugged") { waitJoined() }
        linkButton("Start over") { cancelAdding() }
    }

    private fun renderDone() {
        heading("Done")
        val p = plan ?: JSONObject()
        text("${p.optString("name")} is connected over the mesh. You can now move it where the WiFi was weak, " +
            "at most one or two rooms from the main router. After moving it, give it two minutes to start.")
        body.card {
            row("Never plug a cable between the two routers again",
                "Cable and mesh together make a loop that can stop your whole network. The second router has protection against it, but don't rely on that.",
                icon = R.drawable.ic_m_info)
        }
        body.card {
            row("Updating its firmware", "Mesh needs the wpad-mesh package. Firmware without it cuts the second router off.", icon = R.drawable.ic_m_info)
        }
        if (p.optString("skipped").isNotEmpty())
            body.card { row("Not copied", "These WiFi networks stay on the main router only: ${p.optString("skipped")}", icon = R.drawable.ic_wifi) }
        mainButton("Close") { plan = null; clearWork(); render(); refresh() }
    }

    // --- Progress ---

    private var current: TextView? = null

    private fun note(s: String) { log.append(s).append('\n'); details.text = log.takeLast(6000) }

    private fun step(s: String) {
        stepDone()
        current = TextView(this).apply {
            text = "•  $s"
            setPadding(0, dp(6), 0, 0)
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyLarge)
        }
        steps.addView(current)
        note("== $s")
        showProgress()
    }

    /** On a long page the progress is below the edge of the screen. */
    private fun showProgress() = page.post { page.smoothScrollTo(0, work.bottom) }

    private fun stepDone() { current?.let { it.text = "✓  " + it.text.removePrefix("•  ") }; current = null }

    private fun clearWork() {
        steps.removeAllViews(); current = null; log.setLength(0)
        status.text = ""; showDetails(false); work.visibility = View.GONE
    }

    /** Runs one stage with its progress; a failure leaves the stage to try again. */
    private fun run(title: String, block: suspend () -> Unit) {
        if (busy) return
        busy = true
        clearWork()
        work.visibility = View.VISIBLE; bar.visibility = View.VISIBLE
        status.text = title
        go?.isEnabled = false
        currentFocus?.let {
            it.clearFocus()
            (getSystemService(INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).hideSoftInputFromWindow(it.windowToken, 0)
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        lifecycleScope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                current?.let { it.text = "✗  " + it.text.removePrefix("•  ") }
                status.text = "Didn't work: ${e.message}"
                note("!! ${e.message}")
                showProgress()
            } finally {
                busy = false
                bar.visibility = View.GONE
                go?.isEnabled = true
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                if (recolour) { recolour = false; recreate() }
            }
        }
    }

    private fun stepName(s: String) = when (s) {
        "ports" -> "Keeping the free LAN ports apart"
        "plug" -> "Waiting for the cable"
        "found" -> "Connecting to the second router"
        "check" -> "Checking the router"
        "package" -> "Getting the mesh WiFi package"
        "install" -> "Installing it"
        "mesh" -> "Starting the mesh WiFi"
        "link" -> "Waiting for the routers to find each other"
        else -> s
    }

    // --- Adding a router ---

    private fun startAdding(on: Boolean) {
        formDialog("Add a mesh router", listOf(Triple("Name, for example its room", name.ifEmpty { "Upstairs" }, TEXT),
            Triple("New password for it", "", PASSWORD), Triple("The same password again", "", PASSWORD)), ok = "Next",
            message = "The second router gets this password. You need it to open that router's own settings later. " +
                "Doorman sends it encrypted and doesn't save it.") { (n, p1, p2) ->
            when {
                p1.length < 8 -> toast("The password needs at least 8 characters")
                p1 != p2 -> toast("The two passwords are different")
                else -> { name = n.trim().take(40).ifEmpty { "Upstairs" }; pass = p1; startMain(on) }
            }
        }
    }

    private fun startMain(on: Boolean) {
        val go = { prepareMain(on) }
        if (on) go() else confirm("Turn the mesh on?",
            "Your main router gets a WiFi package that can do mesh, and its 5 GHz WiFi gets a fixed channel.\n\n" +
                "All WiFi stops for about a minute: phones, TVs and cameras reconnect by themselves. " +
                "If the WiFi doesn't come back, the router undoes the change itself.", "Turn on", go)
    }

    private fun prepareMain(on: Boolean) = run("Preparing your main router…") {
        if (!on) {
            step("Asking your main router")
            api.post("mesh_setup")
            watchJob()
        }
        step("Finding a free address for the second router")
        val p = api.get("mesh_plan")
        if (p.has("error")) throw Exception(p.optString("error"))
        stepDone()
        plan = p.put("router", Prefs(this).current?.id).put("name", name)
        if (p.optBoolean("auto")) goTo(Stage.AUTO) else { pass = ""; goTo(Stage.CONNECT) }
    }

    private fun closeLink(ok: Boolean) {
        lifecycleScope.launch {
            try { api.post("mesh_link_close", JSONObject().put("ok", ok)) } catch (e: CancellationException) { throw e } catch (e: Exception) { note(e.message.orEmpty()) }
        }
    }

    private suspend fun link(): JSONObject? = api.get("mesh").optJSONObject("link")

    /** Waits until the main router's part is over; it answers with an error when that failed. */
    private suspend fun linkEnded(seconds: Int): String? {
        val end = System.currentTimeMillis() + seconds * 1000L
        while (System.currentTimeMillis() < end) {
            val l = try { link() } catch (e: CancellationException) { throw e } catch (e: Exception) { null }
            when (l?.optString("state")) {
                "done" -> return null
                "failed" -> return l.optString("error")
            }
            delay(1500)
        }
        return "The main router didn't answer. Unplug the cable and try again."
    }

    /** The main router finds the new one on the cable; its password and address are set through a tunnel. */
    private fun linkNode() {
        val p = plan ?: return
        if (pass.length < 8) { toast("Type a password with at least 8 characters"); return }
        run("Preparing your main router…") {
            if (link()?.optString("state") == "running") {      // left over from a closed app
                api.post("mesh_link_close", JSONObject().put("ok", false)); linkEnded(30)
            }
            api.post("mesh_link")
            var shown = ""
            var info: JSONObject? = null
            var keys = emptySet<String>()
            val end = System.currentTimeMillis() + 7 * 60_000
            while (info == null) {
                delay(1500)
                if (System.currentTimeMillis() > end) throw Exception("The main router didn't answer. Unplug the cable and try again.")
                val l = try { link() } catch (e: CancellationException) { throw e } catch (e: Exception) { note("no answer yet: ${e.message}"); null } ?: continue
                if (l.optString("state") == "failed") throw Exception(l.optString("error"))
                val s = l.optString("step")
                if (s != shown && s.isNotEmpty()) {
                    shown = s
                    if (s != "open") step(stepName(s))
                    if (s == "plug") status.text = "Now plug the cable in: from a free LAN port of the main router to a LAN port of the second one."
                    if (s == "found") status.text = "Found it. Leave the cable in."
                }
                if (s == "plug" && l.optJSONObject("info")?.optString("hint") == "silent")
                    status.text = "The cable is in, but no router answers yet. Is it in a LAN port of the second router, not the WAN port? It may also still be starting."
                if (s == "open") { info = l.optJSONObject("info"); keys = l.optJSONArray("hostkeys")?.strings().orEmpty().toSet() }
            }
            try {
                prepareNode(p, info, keys)
            } catch (e: CancellationException) { throw e
            } catch (e: Exception) {
                try { api.post("mesh_link_close", JSONObject().put("ok", false)) } catch (c: CancellationException) { throw c } catch (x: Exception) { note(x.message.orEmpty()) }
                throw Exception("${e.message} Unplug the cable before you try again.")
            }
            step("Connecting it to your home network")
            api.post("mesh_link_close", JSONObject().put("ok", true))
            linkEnded(60)?.let { throw Exception(it) }
            stepDone()
            plan = p.put("user", "root").put("stage", Stage.CABLE.name)
            render()              // a failure from here on continues with the cable step
            go?.isEnabled = false
            finishNode(p)
        }
    }

    private suspend fun prepareNode(p: JSONObject, info: JSONObject, keys: Set<String>) {
        if (keys.isEmpty()) throw Exception("The second router's SSH key couldn't be read.")
        val address = info.optString("address")
        val port = info.optInt("port")
        val ip = p.optString("node_ip")
        // The keys came over the cable, so nothing else can pose as the new router.
        RouterSsh(this, address, KEY, port, keys).use { s ->
            s.connect("root", "")
            uploadScript(s)
            step("Checking the second router")
            val i = script(s, "node-check ${p.optString("main_mac")} new")
            note(i.entries.joinToString("\n") { "${it.key}: ${it.value}" })
            step("Setting its password")
            script(s, "node-password", (pass + "\n").toByteArray())
            step("Giving it the address $ip")
            script(s, "node-address $ip ${p.optString("netmask")} ${p.optString("main_ip")} ${now()}")
            val end = System.currentTimeMillis() + 60_000
            while (true) {
                delay(2000)
                if (script(s, "node-ready $ip")["ready"] == "1") break
                if (System.currentTimeMillis() > end) throw Exception("The second router didn't take its new address.")
            }
        }
    }

    /** Follows mesh.sh on the main router; this phone loses its WiFi on the way. */
    private suspend fun watchJob() {
        var shown = ""
        val end = System.currentTimeMillis() + 6 * 60_000
        while (System.currentTimeMillis() < end) {
            delay(2000)
            val j = try { api.get("mesh").optJSONObject("job") } catch (e: CancellationException) { throw e
            } catch (e: Exception) { note("no answer yet: ${e.message}"); continue } ?: continue
            val s = j.optString("step")
            if (s.isNotEmpty() && s != shown) { shown = s; step(stepName(s)) }
            when (j.optString("state")) {
                "done" -> { stepDone(); return }
                "failed" -> throw Exception(j.optString("error"))
            }
        }
        throw Exception("The main router didn't answer for 6 minutes. Check that this phone is on your home WiFi, then try again.")
    }

    private fun ssh(address: String) = RouterSsh(this, address, KEY)

    /** Run mesh.sh on the second router; returns its @@info values, throws on @@fail. */
    private suspend fun script(ssh: RouterSsh, args: String, stdin: ByteArray? = null): Map<String, String> {
        val info = mutableMapOf<String, String>()
        var failed: String? = null
        var done = false
        val code = ssh.exec("sh /tmp/doorman-mesh.sh $args", stdin) { line ->
            when {
                line.startsWith("@@info ") -> line.removePrefix("@@info ").split("=", limit = 2).let { if (it.size == 2) info[it[0]] = it[1] }
                line.startsWith("@@fail ") -> failed = line.removePrefix("@@fail ")
                line.startsWith("@@step ") -> runOnUiThread { step(stepName(line.removePrefix("@@step "))) }
                line == "@@done" -> done = true
                else -> runOnUiThread { note(line) }
            }
        }
        failed?.let { throw Exception(it) }
        if (!done) throw Exception("The second router stopped answering in the middle (code $code). Check that it's on, then try again.")
        return info
    }

    private suspend fun uploadScript(ssh: RouterSsh) = ssh.upload("/tmp/doorman-mesh.sh", RouterPackage.asset(this, "mesh.sh"))

    private fun now() = System.currentTimeMillis() / 1000

    private fun connect() {
        val h = host.trim().ifEmpty { "192.168.1.1" }
        val label = name.trim().ifEmpty { plan?.optString("name").orEmpty().ifEmpty { "Upstairs" } }
        if (!h.matches(Regex("([0-9]{1,3}\\.){3}[0-9]{1,3}"))) { toast("Type the address as numbers, like 192.168.1.1"); return }
        if (pass.isEmpty()) {
            info("A password is needed", "The second router must have its own password, otherwise anyone on your WiFi could control it. " +
                "Open http://$h in a browser, set one under System → Administration, then type it here.")
            return
        }
        val p = plan ?: return
        run("Connecting to the second router…") {
            step("Connecting to $h")
            ssh(h).use { s ->
                s.forgetKey()      // another router than last time
                s.connect(user.trim().ifEmpty { "root" }, pass)
                note("SSH key ${s.fingerprint}")
                uploadScript(s)
                step("Checking the router")
                val i = script(s, "node-check ${p.optString("main_mac")}")
                note(i.entries.joinToString("\n") { "${it.key}: ${it.value}" })
                if (i["joined"] == "1") throw Exception("This router is already part of a mesh.")
                // Already on the home network with its own address: keep that one.
                val mainIp = p.optString("main_ip")
                val ip = if (h != mainIp && h.substringBeforeLast('.') == mainIp.substringBeforeLast('.')) h else p.optString("node_ip")
                step("Giving it the address $ip")
                script(s, "node-address $ip ${p.optString("netmask")} $mainIp ${now()}")
                plan = p.put("node_ip", ip).put("name", label).put("user", user.trim().ifEmpty { "root" })
            }
            stepDone()
            goTo(Stage.CABLE)
        }
    }

    private fun needPassword(): Boolean = if (pass.isEmpty()) { toast("Type the second router's password"); true } else false

    private fun setUpNode() {
        val p = plan ?: return
        if (needPassword()) return
        run("Setting up the second router…") { finishNode(p) }
    }

    /** The second router has its own address and is on the cable: mesh link, WiFi names, ready to join. */
    private suspend fun finishNode(p: JSONObject) {
        status.text = "Setting up the second router… Leave the cable in."
        step("Getting your WiFi settings")
        val profile = api.post("mesh_profile")
        step("Connecting to ${p.optString("node_ip")}")
        connectNode(p).use { s ->
            uploadScript(s)
            val i = script(s, "node-setup ${now()}", profile.toString().toByteArray())
            stepDone()
            note("link signal ${i["signal"]} dBm, ${i["wifi"]} WiFi networks")
            api.post("mesh_node_add", JSONObject().put("mac", i["mesh_mac"]).put("lan_mac", i["lan_mac"])
                .put("ip", p.optString("node_ip")).put("name", p.optString("name")))
            s.rememberAs(KEY + ":" + i["mesh_mac"])
            script(s, "node-join")
        }
        plan = p.put("skipped", profile.optJSONArray("skipped")?.strings().orEmpty().distinct().joinToString(", "))
        goTo(Stage.UNPLUG)
    }

    /** The second router at its new address: the phone may still be changing networks. */
    private suspend fun connectNode(p: JSONObject, tries: Int = 6): RouterSsh {
        var last: Exception? = null
        repeat(tries) {
            val s = ssh(p.optString("node_ip"))
            try { s.connect(p.optString("user", "root"), pass); return s }
            catch (e: CancellationException) { s.close(); throw e }
            catch (e: Exception) {
                s.close(); last = e; note("not yet: ${e.message}")
                if (e.message?.startsWith("Wrong username") == true || e.message?.contains("SSH key") == true) throw e
            }
            delay(3000)
        }
        throw Exception("Can't reach the second router at ${p.optString("node_ip")}. Is the cable in LAN ports on both sides, " +
            "and this phone on your home WiFi? (${last?.message})")
    }

    private fun waitJoined() {
        val p = plan ?: return
        if (needPassword()) return
        run("Waiting for the second router…") {
            step("Joining your home network over the mesh")
            val end = System.currentTimeMillis() + 4 * 60_000
            while (true) {
                val state = try {
                    connectNode(p, 1).use { script(it, "node-status")["state"] }
                } catch (e: CancellationException) { throw e
                } catch (e: Exception) {
                    if (e.message?.startsWith("Wrong username") == true || e.message?.contains("different SSH key") == true) throw e
                    note(e.message.orEmpty()); null
                }
                when (state) {
                    "joined" -> break
                    "failed" -> throw Exception("The second router couldn't reach your main router over the mesh, so it went back to waiting. " +
                        "Plug the cable in again and tap Start over.")
                    "timeout", "none" -> connectNode(p, 1).use { script(it, "node-join") }
                    "waiting" -> status.text = "The second router still sees the cable. Unplug it from one of the two routers."
                    "joining" -> status.text = "Cable is out. Joining…"
                }
                if (System.currentTimeMillis() > end) throw Exception(if (state == "waiting") "The cable seems to be still plugged in."
                    else "The second router isn't reachable over the mesh yet. Put it close to the main one and tap the button again.")
                delay(4000)
            }
            stepDone()
            goTo(Stage.DONE)
        }
    }

    private fun cancelAdding() {
        val changed = stage() != Stage.CONNECT && stage() != Stage.AUTO
        confirm("Stop adding this router?", if (changed)
            "The second router keeps what was set so far. To give it its old settings back, connect it with the cable again and choose " +
                "\"Put its own settings back\" under Mesh WiFi, or reset it." else "Your main router keeps the mesh on. You can turn it off under Mesh WiFi.", "Stop") {
            plan = null; clearWork(); render(); refresh()
        }
    }

    // --- Existing mesh routers ---

    private fun nodeMenu(r: JSONObject, label: String) {
        MaterialAlertDialogBuilder(this).setTitle(label)
            .setTiles(arrayOf("Put its own settings back\nIt leaves the mesh and works as before", "Remove from this list\nFor a router you no longer use")) { _, i ->
                if (i == 0) leave(r, label) else confirm("Remove $label?", "Only this list changes, not the router.", "Remove") {
                    run("Removing…") { api.post("mesh_node_del", JSONObject().put("mac", r.optString("mac"))); clearWork(); refreshNow() }
                }
            }.setNegativeButton("Close", null).show()
    }

    private suspend fun refreshNow() { mesh = api.get("mesh"); render() }

    private fun leave(r: JSONObject, label: String) {
        formDialog("Put $label's settings back", listOf(Triple("Its password", "", PASSWORD)), ok = "Put back",
            message = "It gets the address, WiFi and DHCP settings it had before the mesh. Make sure no cable connects the two routers: " +
                "both may then give out addresses.") { (pw) ->
            run("Putting its settings back…") {
                step("Connecting to ${r.optString("ip")}")
                RouterSsh(this, r.optString("ip"), KEY + ":" + r.optString("mac")).use { s ->
                    s.connect("root", pw)
                    uploadScript(s)
                    step("Restoring")
                    script(s, "node-leave")
                }
                api.post("mesh_node_del", JSONObject().put("mac", r.optString("mac")))
                clearWork(); refreshNow()
                toast("$label has its own settings again")
            }
        }
    }

    private fun turnOff(linked: Boolean) {
        confirm("Turn the mesh off?", (if (linked) "The mesh routers lose their connection, and so do the devices on them. " else "") +
            "WiFi restarts for a few seconds.", "Turn off") {
            run("Turning the mesh off…") {
                step("Asking your main router")
                api.post("mesh_remove")
                watchJob()
                clearWork(); refreshNow()
            }
        }
    }

    private companion object {
        /** The second router's SSH key is remembered by role: its address changes during setup. */
        const val KEY = "mesh"
    }
}
