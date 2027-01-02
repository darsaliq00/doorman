package com.msinfotech.doorman

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.LinearLayout
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.lifecycleScope
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.bottomnavigation.BottomNavigationView
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.journeyapps.barcodescanner.ScanContract
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * One screen with four tabs (Home, Devices, WiFi, Router). Each tab is a
 * [Page] that draws itself into the shared scrolling area.
 */
class MainActivity : AppCompatActivity() {
    lateinit var api: Api
    private lateinit var content: LinearLayout
    private lateinit var swipe: SwipeRefreshLayout
    private lateinit var pages: Map<Int, Page>
    var current: Page? = null
        private set
    private var ticker: Job? = null

    // File pickers used by the Router tab (backup / restore).
    var onBackupTarget: ((Uri) -> Unit)? = null
    var onRestoreSource: ((Uri) -> Unit)? = null
    val saveBackup = registerForActivityResult(ActivityResultContracts.CreateDocument("application/gzip")) { uri ->
        uri?.let { onBackupTarget?.invoke(it) }
    }
    val openBackup = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let { onRestoreSource?.invoke(it) }
    }

    // QR scanner (a WireGuard config, see Vpn).
    var onScan: ((String) -> Unit)? = null
    val scanQr = registerForActivityResult(ScanContract()) { r -> r.contents?.let { onScan?.invoke(it) } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!Prefs(this).configured) startActivity(Intent(this, SetupActivity::class.java))
        setContentView(R.layout.activity_main)
        api = Api(this)
        content = findViewById(R.id.content)
        swipe = findViewById(R.id.swipe)
        swipe.setOnRefreshListener { current?.force = true; refresh() }

        toolbar = findViewById(R.id.toolbar)
        onBackPressedDispatcher.addCallback(this, subBack)
        pages = makePages()
        shownRouter = Prefs(this).current?.id
        val nav = findViewById<BottomNavigationView>(R.id.nav)
        makeShortcuts()
        nav.setOnItemSelectedListener {
            if (it.itemId != currentTab) { before.remove(it.itemId); if (!goingBack) before += currentTab }
            show(it.itemId); true
        }
        show(savedInstanceState?.getInt("tab") ?: R.id.tab_home)
        nav.selectedItemId = savedInstanceState?.getInt("tab") ?: R.id.tab_home
        before.clear(); savedInstanceState?.getIntArray("before")?.let { before += it.toList() }

        toolbar.setOnClickListener { Routers.pick(this) }
        toolbar.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                R.id.menu_search -> Search.open(this)
                R.id.menu_luci -> when {
                    !can("terminal") -> toast("Not allowed: ask the owner for \"Terminal and LuCI\"")
                    else -> startActivity(Intent(this, RouterActivity::class.java))
                }
                R.id.menu_refresh -> refresh()
                R.id.menu_routers -> Routers.pick(this)
                R.id.menu_settings -> startActivity(Intent(this, SetupActivity::class.java))
                R.id.menu_about -> startActivity(Intent(this, AboutActivity::class.java))
                R.id.menu_coffee -> Support.pick(this)
                R.id.menu_alerts -> backgroundAlerts()
            }
            true
        }

        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(
                this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
    }

    private var currentTab = R.id.tab_home
    private lateinit var toolbar: MaterialToolbar

    /** Choose between instant alerts (runs in the background) and saving battery. */
    fun backgroundAlerts() {
        val p = Prefs(this)
        val opts = arrayOf(
            "On: instant alerts (keeps a connection open, uses some battery)",
            "Off: only when I open the app (saves battery)",
        )
        var pick = if (p.alertsOn) 0 else 1
        MaterialAlertDialogBuilder(this)
            .setTitle("Background alerts")
            .setSingleChoiceItems(opts, pick) { _, i -> pick = i }
            .setPositiveButton("Save") { _, _ ->
                p.alertsOn = pick == 0
                if (p.alertsOn) GuardService.start(this) else GuardService.stop(this)
                toast(if (p.alertsOn) "Background alerts on" else
                    "Background alerts off. New devices stay blocked until you open the app and approve them.")
                showRouterName()
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    // --- Devices waiting for approval, asked about when the app opens ---

    private val askedThisOpen = mutableSetOf<String>()

    private fun askAboutWaiting() {
        val routerId = Prefs(this).current?.id ?: return
        lifecycleScope.launch {
            // With "Protect network" off nothing waits: every device has internet.
            val pending = try { api.list().waiting } catch (e: Exception) { return@launch }
            val prefs = Prefs(this@MainActivity)
            val ignored = prefs.ignored(routerId)
            val waiting = pending.filter { it.mac !in ignored }
            val next = waiting.firstOrNull { "$routerId/${it.mac}" !in askedThisOpen } ?: return@launch
            askedThisOpen += "$routerId/${next.mac}"
            if (!can("devices")) return@launch
            val more = waiting.count { "$routerId/${it.mac}" !in askedThisOpen }
            val detail = listOf(next.ip, next.mac).filter { it.isNotEmpty() }.joinToString(" · ")
            var asked: androidx.appcompat.app.AlertDialog? = null
            // A third way to say yes, where the router can do it.
            val only = if (next.only == null) null else com.google.android.material.button.MaterialButton(this@MainActivity, null, com.google.android.material.R.attr.materialButtonOutlinedStyle).apply {
                text = "Internet only: try it first"
                setOnClickListener { asked?.dismiss(); OnlyNet.approve(this@MainActivity, next) { askAboutWaiting() } }
            }
            asked = MaterialAlertDialogBuilder(this@MainActivity)
                .setTitle("New device: ${next.label}")
                .apply { if (only != null) setView(android.widget.FrameLayout(this@MainActivity).apply { setPadding(dp(24), dp(8), dp(24), 0); addView(only) }) }
                .setMessage("$detail\n\nIt wants to join your network. It has no internet until you approve it.\n\n" +
                    "Ignore: don't ask about it again. It stays without internet, in Devices under Waiting. Tap outside this message to decide later." +
                    if (more > 0) "\n\n$more more waiting after this one." else "")
                .setPositiveButton("Approve") { _, _ -> act("Approved") { api.approve(next.mac); askAboutWaiting() } }
                .setNegativeButton("Block") { _, _ -> act("Blocked") { api.block(next.mac); askAboutWaiting() } }
                .setNeutralButton("Ignore") { _, _ -> prefs.setIgnored(routerId, ignored + next.mac); askAboutWaiting() }
                .show()
        }
    }

    /** What this person may do on the current router. */
    var rights = Rights.OWNER
        private set

    /** Any one of these permissions is enough (Rights). */
    fun can(vararg any: String) = rights.can(*any)

    /** For a row's tap: nothing to tap without the permission. */
    fun may(vararg any: String, run: () -> Unit): (() -> Unit)? = if (can(*any)) run else null

    private fun makePages() = mapOf(
        R.id.tab_home to HomePage(this),
        R.id.tab_devices to DevicesPage(this),
        R.id.tab_wifi to WifiPage(this),
        R.id.tab_router to RouterPage(this),
        R.id.tab_store to StorePage(this),
    )

    private var shownRouter: String? = null

    /** After picking another router: start over with fresh pages. */
    /** Doorman runs on a switch: no internet, WiFi or devices of its own to manage. */
    var isSwitch = false

    fun switchRouter() {
        isSwitch = false
        shownRouter = Prefs(this).current?.id
        api = Api(this)
        rights = Rights.OWNER
        pages = makePages()
        showRouterName()
        show(currentTab)
    }

    fun showRouterName() {
        val p = Prefs(this)
        toolbar.subtitle = if (p.routers.size > 1 || p.current?.name?.let { it != "Home" } == true)
            "${p.current?.name ?: ""}  ▾" else null
    }

    /** Switch to a tab (e.g. Home's device tiles open Devices). */
    fun openTab(tab: Int, devicesFilter: Int? = null) {
        if (devicesFilter != null) (pages[R.id.tab_devices] as? DevicesPage)?.filter = devicesFilter
        findViewById<BottomNavigationView>(R.id.nav).selectedItemId = tab
    }

    // --- Where the search goes (Search) ---

    val wifiPage get() = pages[R.id.tab_wifi] as? WifiPage

    val routerPage get() = pages[R.id.tab_router] as? RouterPage

    val devicesPage get() = pages[R.id.tab_devices] as? DevicesPage

    fun openDevice(mac: String) {
        val page = devicesPage ?: return
        openTab(R.id.tab_devices)
        openSub(DataPage(this, mac, page))
    }

    fun openStorePackage(name: String) {
        openTab(R.id.tab_store)
        (pages[R.id.tab_store] as? StorePage)?.openPackage(name)
    }

    fun searchStore(q: String) {
        (pages[R.id.tab_store] as? StorePage)?.searchFor(q)
        openTab(R.id.tab_store)
    }

    /** Open a tab (or a [part] of the Router tab) and bring the row, heading or button starting with [text] into view. */
    fun goTo(tab: Int, text: String, part: String = "") {
        val page = if (part.isEmpty()) null else (pages[tab] as? RouterPage)?.part(part)
        if (page != null) { openPart(tab, page, text); return }
        openTab(tab)
        showWhenLoaded = text
        reveal(text)
    }

    /** Open a tab and a [page] on top of it, and bring the row starting with [text] into view. */
    fun openPart(tab: Int, page: SubPage, text: String) {
        openTab(tab)
        openSub(page)
        if (text.isEmpty()) return
        showWhenLoaded = text
        reveal(text)
    }

    private var showWhenLoaded: String? = null

    private fun reveal(text: String): Boolean {
        val all = mutableListOf<android.widget.TextView>()
        fun walk(v: android.view.View) {
            if (v is android.widget.TextView) { if (v.isShown) all += v }
            else if (v is android.view.ViewGroup && v.tag != Favourites.TAG) for (i in 0 until v.childCount) walk(v.getChildAt(i))
        }
        walk(content)
        val hit = all.firstOrNull { it.text.toString() == text } ?: all.firstOrNull { it.text.startsWith(text) } ?: return false
        // The whole row when the text is part of one.
        val target = generateSequence(hit as android.view.View) { it.parent as? android.view.View }
            .take(3).firstOrNull { it.isClickable } ?: hit
        content.post {
            val r = android.graphics.Rect()
            target.getDrawingRect(r)
            content.offsetDescendantRectToMyCoords(target, r)
            scroller?.scrollTo(0, (r.top - dp(90)).coerceAtLeast(0))
            android.animation.ObjectAnimator.ofFloat(target, "alpha", 1f, 0.3f, 1f).apply { duration = 600; repeatCount = 2; start() }
        }
        return true
    }

    // --- Pages opened on top of a tab (a device, data use) ---

    private val subs = mutableListOf<SubPage>()
    private var tabScroll = 0
    private val scroller get() = content.parent as? android.view.View
    private val subBack = object : androidx.activity.OnBackPressedCallback(false) {
        override fun handleOnBackPressed() = if (subs.isNotEmpty()) closeSub() else backTab()
    }

    /** The tabs that were open before this one, each once. Back goes through them, then to Home, and only from there out of the app. */
    private val before = mutableListOf<Int>()
    private var goingBack = false

    private fun backTab() {
        val to = before.removeLastOrNull() ?: R.id.tab_home
        if (to == R.id.tab_home) before.clear()
        goingBack = true
        findViewById<BottomNavigationView>(R.id.nav).selectedItemId = to
        goingBack = false
    }

    fun openSub(page: SubPage) {
        if (subs.isEmpty()) tabScroll = scroller?.scrollY ?: 0
        subs += page
        showSub(page)
    }

    private fun showSub(page: SubPage) {
        subBack.isEnabled = true
        toolbar.setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
        toolbar.navigationContentDescription = "Back"
        toolbar.setNavigationOnClickListener { closeSub() }
        current = page
        draw(page)
        scroller?.scrollTo(0, 0)
        refresh()
        restartTicker()
    }

    fun closeSub() {
        if (subs.isEmpty()) return
        subs.removeAt(subs.lastIndex)
        subs.lastOrNull()?.let { showSub(it); return }
        val y = tabScroll
        show(currentTab)
        scroller?.let { s -> s.post { s.scrollTo(0, y) } }
    }

    private fun show(tab: Int) {
        subs.clear()
        showWhenLoaded = null
        subBack.isEnabled = tab != R.id.tab_home
        toolbar.navigationIcon = null
        toolbar.setTitleTextAppearance(this, com.google.android.material.R.style.TextAppearance_Material3_TitleLarge)
        toolbar.title = "Doorman"
        currentTab = tab
        current = pages[tab]
        content.removeAllViews()
        current?.render(content)
        refresh()
        restartTicker()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putInt("tab", currentTab)
        outState.putIntArray("before", before.toIntArray())
        outState.putBoolean("look", current is LookPage)
    }

    /** Picking a look draws the app again: stay on that page. Only here, as the bar with the tabs picks its tab again first. */
    override fun onRestoreInstanceState(savedInstanceState: Bundle) {
        super.onRestoreInstanceState(savedInstanceState)
        if (savedInstanceState.getBoolean("look")) openSub(LookPage(this))
    }

    fun refresh() {
        val page = current ?: return
        swipe.isRefreshing = true
        lifecycleScope.launch {
            try {
                rights = try { Rights.ask(api) } catch (e: Exception) { rights }
                page.load()
                page.error = null
                // Right after the app set up a router: offer Quick setup once.
                val pr = Prefs(this@MainActivity)
                if (pr.quickSetupPending && can("internet") && can("wifi")) { pr.quickSetupPending = false; QuickSetup.start(this@MainActivity) }
            } catch (e: Exception) {
                page.error = e.message ?: "unknown error"
            } finally {
                swipe.isRefreshing = false
                if (page === current) {
                    draw(page)
                    showWhenLoaded?.let {
                        showWhenLoaded = null
                        if (!reveal(it) && page.error == null) toast("This router doesn't show that right now")
                    }
                }
            }
        }
    }

    private fun draw(page: Page) {
        // Keep the scroll position when the same page is drawn again.
        val y = if (page === drawnPage) scroller?.scrollY ?: 0 else 0
        drawnPage = page
        if (page is SubPage) {
            // Smaller than "Doorman", so a device's or screen's name fits beside the buttons.
            toolbar.setTitleTextAppearance(this, com.google.android.material.R.style.TextAppearance_Material3_TitleMedium)
            toolbar.title = page.title
        }
        content.removeAllViews()
        if (rights.none) content.card(color(R.color.waiting_bg)) {
            row("View only", "You can look, but not change anything. The router's owner can allow you more.")
        }
        page.render(content)
        if (y > 0) scroller?.let { s -> s.post { s.scrollTo(0, y) } }
    }
    private var drawnPage: Page? = null

    fun toTop() { scroller?.let { s -> s.post { s.scrollTo(0, 0) } } }

    /** Re-draw the current page without loading (after a tick or local change). */
    fun redraw() {
        current?.let { draw(it) }
    }

    /** Pages that show live numbers (speeds) get a tick every few seconds. */
    private fun restartTicker() {
        ticker?.cancel()
        ticker = lifecycleScope.launch {
            while (isActive) {
                delay(3000)
                val p = current ?: continue
                if (p.tick()) redraw()
            }
        }
    }

    /** Run a change, report the result, then reload the page. */
    fun act(done: String? = null, block: suspend () -> Unit) {
        lifecycleScope.launch {
            try {
                block()
                if (done != null) toast(done)
            } catch (e: Exception) {
                toast("Failed: ${e.message?.take(120)}")
            }
            refresh()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    // --- Long press on the app's icon ---

    /** Terminal, Restart WiFi and Pause a device. Set here, not in a file, so the two editions of the app share them. */
    private fun makeShortcuts() {
        fun one(id: String, label: String, icon: Int) = ShortcutInfoCompat.Builder(this, id).setShortLabel(label)
            .setIcon(IconCompat.createWithResource(this, icon))
            .setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_VIEW)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP).putExtra("shortcut", id)).build()
        try {
            ShortcutManagerCompat.setDynamicShortcuts(this, listOf(
                one("terminal", "Terminal", R.drawable.ic_sc_terminal),
                one("wifi", "Restart WiFi", R.drawable.ic_sc_wifi),
                one("pause", "Pause a device", R.drawable.ic_sc_pause)))
        } catch (e: Exception) { }          // a launcher without shortcuts
    }

    /** Any app can start this screen, so nothing happens here without a tap by the user. */
    private fun shortcut() {
        val id = intent.getStringExtra("shortcut") ?: return
        intent.removeExtra("shortcut")
        if (!Prefs(this).configured) return
        lifecycleScope.launch {
            rights = try { Rights.ask(api) } catch (e: Exception) { toast("Can't reach router"); return@launch }
            val allowed = when (id) { "terminal" -> can("terminal"); "wifi" -> can("restart", "wifi"); else -> can("limits") }
            if (!allowed) { toast("Not allowed: ask the owner"); return@launch }
            when (id) {
                "terminal" -> confirm("Open the terminal?", "A command line on the router (root).", "Open") {
                    TerminalActivity.open(this@MainActivity)
                }
                "wifi" -> restartWifi()
                "pause" -> pauseOne()
            }
        }
    }

    fun restartWifi() = confirm("Restart WiFi?", "WiFi drops for a few seconds.", "Restart") {
        act("WiFi restarting") { api.post("wifi_restart") }
    }

    fun reboot() = confirm("Reboot router?", "Everything goes offline for about a minute. The app reconnects by itself.", "Reboot") {
        act("Router rebooting") { api.post("reboot") }
    }

    private suspend fun pauseOne() {
        val list = try { api.list().devices.filter { it.state == "approved" } } catch (e: Exception) { toast("Can't reach router"); return }
            .sortedWith(compareBy({ !it.paused }, { !it.online }, { it.label.lowercase() }))
        if (list.isEmpty()) { toast("No devices yet"); return }
        MaterialAlertDialogBuilder(this).setTitle("Pause a device")
            .setTiles(list.map { d -> d.label + "\n" + if (d.paused) "Paused, tap to resume" else if (d.online) "Online, tap to pause" else "Offline, tap to pause" }.toTypedArray()) { _, i ->
                val d = list[i]
                act(if (d.paused) "${d.label} resumed" else "${d.label} paused") { api.setPaused(d.mac, !d.paused) }
            }.setNegativeButton("Cancel", null).show()
    }

    /** The buttons of an alert while the app lock is on (Notify). */
    private fun notificationAction() {
        val act = intent.getStringExtra("act") ?: return
        val mac = intent.getStringExtra("mac") ?: return
        val rid = intent.getStringExtra("router") ?: Prefs(this).current?.id ?: return
        intent.removeExtra("act")
        lifecycleScope.launch {
            try {
                toast(Notify.run(this@MainActivity, rid, act, mac))
            } catch (e: Exception) { toast("Failed: ${e.message?.take(120)}") }
            refresh()
        }
    }

    /** A tap on a home screen widget: its router, then its page. A button of one, with the app lock on, asks before it does anything. */
    private fun fromWidget() {
        val router = intent.getStringExtra("w_router") ?: intent.getStringExtra("wk")?.let { intent.getStringExtra("router") } ?: return
        val p = Prefs(this)
        if (p.routers.any { it.id == router } && p.current?.id != router) { p.currentId = router; switchRouter() }
        val page = intent.getStringExtra("w_page").orEmpty(); val device = intent.getStringExtra("w_device").orEmpty()
        val widget = Widgets.all.firstOrNull { it.kind == intent.getStringExtra("wk") }?.takeIf { intent.getStringExtra("wp") == Widgets.pass(this) }
        val act = intent.getStringExtra("wa").orEmpty(); val arg = intent.getStringExtra("wx") ?: "{}"
        listOf("w_router", "w_page", "w_device", "wk", "wa", "wx", "wp", "router").forEach { intent.removeExtra(it) }
        when {
            !p.configured -> {}
            widget != null -> confirm(widgetTitle(widget), intent.getStringExtra("wq") ?: "Do this?", "Yes") {
                act { val said = widget.run(applicationContext, api, router, act, org.json.JSONObject(arg)); if (said.isNotEmpty()) toast(said) }
            }
            device.isNotEmpty() -> openDevice(device)
            page == "Devices" -> openTab(R.id.tab_devices)
            page.isNotEmpty() -> { openTab(R.id.tab_home); Search.run(this, page) }
        }
    }

    private fun widgetTitle(w: DoormanWidget) = if (w is NewDeviceWidget) "New device" else if (w is GuestWidget) "Guest WiFi" else "Doorman"

    override fun onResume() {
        super.onResume()
        fromWidget()
        notificationAction()
        shortcut()
        val p = Prefs(this)
        if (p.configured) {
            GuardService.start(this)
            // Back from adding or editing a router: show the one now picked.
            if (p.current?.id != shownRouter) { shownRouter = p.current?.id; switchRouter() }
            else refresh()
            restartTicker()
            askAboutWaiting()
            p.current?.id?.let { id -> lifecycleScope.launch { AutoBackup.ifDue(this@MainActivity, id) } }
            Support.askForPlay(this)
        }
        showRouterName()
    }

    override fun onPause() {
        ticker?.cancel()
        super.onPause()
    }

    override fun onStop() {
        // Next time the app is opened, ask again about devices left for later.
        askedThisOpen.clear()
        super.onStop()
    }
}

/** One tab. load() fetches from the router, render() draws, tick() refreshes live data. */
abstract class Page(val a: MainActivity) {
    var error: String? = null
    /** Set by pull-to-refresh: load fresh data even if the page keeps a cache. */
    var force = false
    abstract suspend fun load()
    abstract fun render(root: LinearLayout)
    open suspend fun tick(): Boolean = false

    protected fun errorCard(root: LinearLayout) {
        val e = error ?: return
        root.card(a.color(R.color.blocked_bg)) { row("Can't reach router", e.take(160)) }
    }
}
