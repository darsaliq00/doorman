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
        val nav = findViewById<BottomNavigationView>(R.id.nav)
        nav.setOnItemSelectedListener { show(it.itemId); true }
        show(savedInstanceState?.getInt("tab") ?: R.id.tab_home)
        nav.selectedItemId = savedInstanceState?.getInt("tab") ?: R.id.tab_home

        toolbar.setOnClickListener { Routers.pick(this) }
        toolbar.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                R.id.menu_search -> Search.open(this)
                R.id.menu_luci -> when {
                    role == "viewer" -> toast("View only: LuCI needs the owner or an admin")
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
            val waiting = try { api.list().devices.filter { it.state == "pending" } } catch (e: Exception) { return@launch }
            val next = waiting.firstOrNull { "$routerId/${it.mac}" !in askedThisOpen } ?: return@launch
            askedThisOpen += "$routerId/${next.mac}"
            if (role == "viewer") return@launch
            val more = waiting.count { "$routerId/${it.mac}" !in askedThisOpen }
            val detail = listOf(next.ip, next.mac).filter { it.isNotEmpty() }.joinToString(" · ")
            MaterialAlertDialogBuilder(this@MainActivity)
                .setTitle("New device: ${next.label}")
                .setMessage("$detail\n\nIt wants to join your network. It has no internet until you approve it." +
                    if (more > 0) "\n\n$more more waiting after this one." else "")
                .setPositiveButton("Approve") { _, _ -> act("Approved") { api.approve(next.mac); askAboutWaiting() } }
                .setNegativeButton("Block") { _, _ -> act("Blocked") { api.block(next.mac); askAboutWaiting() } }
                .setNeutralButton("Later", null)
                .show()
        }
    }

    /** This person's role on the current router: owner, admin or viewer. */
    var role = "owner"
        private set

    private fun makePages() = mapOf(
        R.id.tab_home to HomePage(this),
        R.id.tab_devices to DevicesPage(this),
        R.id.tab_wifi to WifiPage(this),
        R.id.tab_router to RouterPage(this),
        R.id.tab_store to StorePage(this),
    )

    private var shownRouter: String? = null

    /** After picking another router: start over with fresh pages. */
    fun switchRouter() {
        shownRouter = Prefs(this).current?.id
        api = Api(this)
        role = "owner"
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

    /** Open a tab and bring the row, heading or button starting with [text] into view. */
    fun goTo(tab: Int, text: String) {
        openTab(tab)
        showWhenLoaded = text
        reveal(text)
    }

    private var showWhenLoaded: String? = null

    private fun reveal(text: String): Boolean {
        val all = mutableListOf<android.widget.TextView>()
        fun walk(v: android.view.View) {
            if (v is android.widget.TextView) { if (v.isShown) all += v }
            else if (v is android.view.ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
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
        override fun handleOnBackPressed() = closeSub()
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
        subBack.isEnabled = false
        toolbar.navigationIcon = null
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
    }

    fun refresh() {
        val page = current ?: return
        swipe.isRefreshing = true
        lifecycleScope.launch {
            try {
                role = try { api.get("whoami").optString("role", "owner").ifEmpty { "owner" } } catch (e: Exception) { role }
                page.load()
                page.error = null
                // Right after the app set up a router: offer Quick setup once.
                val pr = Prefs(this@MainActivity)
                if (pr.quickSetupPending && role != "viewer") { pr.quickSetupPending = false; QuickSetup.start(this@MainActivity) }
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
        if (page is SubPage) toolbar.title = page.title
        content.removeAllViews()
        if (role == "viewer") content.card(color(R.color.waiting_bg)) {
            row("View only", "You can look, but changes need the router's owner or an admin.")
        }
        page.render(content)
        if (y > 0) scroller?.let { s -> s.post { s.scrollTo(0, y) } }
    }
    private var drawnPage: Page? = null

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

    /** Approve / Block from an alert while the app lock is on (Notify). */
    private fun notificationAction() {
        val act = intent.getStringExtra("act") ?: return
        val mac = intent.getStringExtra("mac") ?: return
        val rid = intent.getStringExtra("router") ?: Prefs(this).current?.id ?: return
        intent.removeExtra("act")
        lifecycleScope.launch {
            try {
                val api = Api(this@MainActivity, rid)
                if (act == "approve") api.approve(mac) else api.block(mac)
                Notify.cancel(this@MainActivity, rid, mac)
                toast(if (act == "approve") "Device approved" else "Device blocked")
            } catch (e: Exception) { toast("Failed: ${e.message?.take(120)}") }
            refresh()
        }
    }

    override fun onResume() {
        super.onResume()
        notificationAction()
        val p = Prefs(this)
        if (p.configured) {
            GuardService.start(this)
            // Back from adding or editing a router: show the one now picked.
            if (p.current?.id != shownRouter) { shownRouter = p.current?.id; switchRouter() }
            else refresh()
            restartTicker()
            askAboutWaiting()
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
