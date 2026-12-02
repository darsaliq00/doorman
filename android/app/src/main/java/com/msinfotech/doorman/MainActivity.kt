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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!Prefs(this).configured) startActivity(Intent(this, SetupActivity::class.java))
        setContentView(R.layout.activity_main)
        api = Api(this)
        content = findViewById(R.id.content)
        swipe = findViewById(R.id.swipe)
        swipe.setOnRefreshListener { current?.force = true; refresh() }

        startBilling()
        pages = makePages()
        val nav = findViewById<BottomNavigationView>(R.id.nav)
        nav.setOnItemSelectedListener { show(it.itemId); true }
        show(savedInstanceState?.getInt("tab") ?: R.id.tab_home)
        nav.selectedItemId = savedInstanceState?.getInt("tab") ?: R.id.tab_home

        toolbar = findViewById(R.id.toolbar)
        toolbar.setOnClickListener { Routers.pick(this) }
        toolbar.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                R.id.menu_luci -> when {
                    role == "viewer" -> toast("View only: LuCI needs the owner or an admin")
                    !pro -> requirePro(Pro.Feature.LUCI) {}
                    else -> startActivity(Intent(this, RouterActivity::class.java))
                }
                R.id.menu_refresh -> refresh()
                R.id.menu_routers -> Routers.pick(this)
                R.id.menu_settings -> startActivity(Intent(this, SetupActivity::class.java))
                R.id.menu_about -> startActivity(Intent(this, AboutActivity::class.java))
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

    // --- Pro ---

    private var billing: Billing? = null

    /** Whether Doorman Pro is unlocked on this phone. */
    val pro: Boolean get() = Pro.isPro(this)

    /** Run [block] if Pro, otherwise show the upgrade screen. */
    fun requirePro(feature: Pro.Feature, block: () -> Unit) {
        if (pro) block()
        else {
            toast("${feature.title} is a Doorman Pro feature")
            openUpgrade()
        }
    }

    fun openUpgrade() = startActivity(Intent(this, UpgradeActivity::class.java))

    private fun startBilling() {
        // Restore an existing purchase (new phone, reinstall) and keep the
        // entitlement current.
        billing = Billing(this).also { b ->
            b.listener = object : Billing.Listener {
                override fun onChanged() = runOnUiThread { redraw() }
            }
            b.start { }
        }
    }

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

    private fun show(tab: Int) {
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
            } catch (e: Exception) {
                page.error = e.message ?: "unknown error"
            } finally {
                swipe.isRefreshing = false
                if (page === current) draw(page)
            }
        }
    }

    private fun draw(page: Page) {
        content.removeAllViews()
        if (role == "viewer") content.card(color(R.color.waiting_bg)) {
            row("View only", "You can look, but changes need the router's owner or an admin.")
        }
        page.render(content)
    }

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

    override fun onResume() {
        super.onResume()
        val p = Prefs(this)
        if (p.configured) {
            GuardService.start(this)
            // Back from adding or editing a router: show the one now picked.
            if (p.current?.id != shownRouter) { shownRouter = p.current?.id; switchRouter() }
            else refresh()
            restartTicker()
            askAboutWaiting()
        }
        showRouterName()
    }

    override fun onPause() {
        ticker?.cancel()
        super.onPause()
    }

    override fun onDestroy() {
        billing?.stop()
        super.onDestroy()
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
