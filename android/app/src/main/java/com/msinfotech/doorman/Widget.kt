package com.msinfotech.doorman

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.widget.RemoteViews
import android.widget.Toast
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject

/**
 * Home-screen widget: online or down, speed now, devices online, game mode.
 * Tap the numbers to refresh, the game button to switch game mode, the rest
 * to open the app. Refreshes itself every 30 minutes (Android's minimum).
 */
class StatusWidget : AppWidgetProvider() {

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = load(context)

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            REFRESH -> load(context)
            GAME -> toggleGame(context)
        }
    }

    private fun load(context: Context) {
        if (!Prefs(context).configured) return
        val app = context.applicationContext
        val result = goAsync()
        draw(app, null, "Updating…")
        CoroutineScope(Dispatchers.IO).launch {
            val s = try { withTimeout(25_000) { fetch(app) } } catch (e: Exception) { null }
            draw(app, s, if (s == null) "Can't reach router" else null)
            result.finish()
        }
    }

    private fun toggleGame(context: Context) {
        val app = context.applicationContext
        val result = goAsync()
        draw(app, last, "Switching game mode…")
        CoroutineScope(Dispatchers.IO).launch {
            val msg = try {
                withTimeout(25_000) {
                    val api = Api(app)
                    val on = !api.get("game").optBoolean("on")
                    api.post("game_set", JSONObject().put("on", on))
                    if (on) "Game mode on" else "Game mode off"
                }
            } catch (e: Exception) { "Failed: ${e.message?.take(80)}" }
            withContext(Dispatchers.Main) { Toast.makeText(app, msg, Toast.LENGTH_SHORT).show() }
            val s = try { withTimeout(20_000) { fetch(app) } } catch (e: Exception) { null }
            draw(app, s ?: last, null)
            result.finish()
        }
    }

    data class Status(val online: Boolean, val down: Long, val up: Long, val devices: Int, val game: Boolean?, val router: String)

    companion object {
        const val REFRESH = "com.msinfotech.doorman.widget.REFRESH"
        const val GAME = "com.msinfotech.doorman.widget.GAME"
        @Volatile private var last: Status? = null

        suspend fun fetch(context: Context): Status {
            val api = Api(context)
            val info = api.get("info")
            val rates = api.speed()
            val online = try { api.list().devices.count { it.online } } catch (e: Exception) { 0 }
            val game = try { api.get("game").let { if (it.has("error")) null else it.optBoolean("on") } } catch (e: Exception) { null }
            return Status(info.optJSONObject("wan")?.optBoolean("up") == true, rates.values.sumOf { it.down },
                rates.values.sumOf { it.up }, online, game, Prefs(context).current?.name ?: "Router").also { last = it }
        }

        fun draw(context: Context, s: Status?, message: String?) {
            val v = RemoteViews(context.packageName, R.layout.widget_status)
            if (s != null) {
                v.setTextViewText(R.id.w_status, if (s.online) "Online" else "Internet down")
                Pen.tint(context, v, R.id.w_status, if (s.online) R.color.approved else R.color.blocked)
                v.setTextViewText(R.id.w_speed, speedLine(context, s))
                v.setTextViewText(R.id.w_devices, "${s.devices} devices online · ${s.router}")
                v.setTextViewText(R.id.w_game, when (s.game) { true -> "Game on"; false -> "Game off"; null -> "Game –" })
            }
            v.setTextViewText(R.id.w_note, message ?: "Tap to refresh")
            v.setOnClickPendingIntent(R.id.w_root, PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            v.setOnClickPendingIntent(R.id.w_numbers, broadcast(context, REFRESH))
            v.setOnClickPendingIntent(R.id.w_game, broadcast(context, GAME))
            val m = AppWidgetManager.getInstance(context)
            m.updateAppWidget(ComponentName(context, StatusWidget::class.java), v)
        }

        /** The numbers with Doorman's coloured marks for download and upload. */
        private fun speedLine(context: Context, s: Status) = android.text.SpannableStringBuilder().apply {
            for ((mark, color, bps) in listOf(Triple("▼ ", R.color.chart_down, s.down), Triple("   ▲ ", R.color.chart_up, s.up))) {
                append(mark, android.text.style.ForegroundColorSpan(context.getColor(color)), android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                append(formatBits(bps))
            }
        }

        private fun broadcast(context: Context, action: String) = PendingIntent.getBroadcast(context, action.hashCode(),
            Intent(context, StatusWidget::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE)
    }
}

/** Shared behaviour for the quick-settings tiles: read a switch, flip it on tap. */
abstract class ToggleTile : TileService() {
    private var scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var job: Job? = null
    /** What the router said last; null while it isn't known. */
    private var known: Boolean? = null
    private var problem: String? = null
    abstract val label: String
    open val iconRes = R.drawable.ic_wifi
    /** What to say when [read] gives null: there is nothing to switch on this router. */
    abstract val missing: String
    abstract suspend fun read(api: Api): Boolean?
    abstract suspend fun write(api: Api, on: Boolean)

    override fun onStartListening() {
        super.onStartListening()
        load()
    }

    private fun load() {
        problem = null
        if (!Prefs(this).configured) { trouble("Set up Doorman"); return }
        if (job?.isActive == true) return
        job = scope.launch {
            try {
                val on = withTimeout(20_000) { read(Api(applicationContext)) }
                known = on
                if (on == null) trouble(missing) else show(on, null)
            } catch (e: TimeoutCancellationException) { trouble(NO_ANSWER) } catch (e: CancellationException) { throw e } catch (e: Exception) { trouble(NO_ANSWER) }
        }
    }

    override fun onClick() {
        super.onClick()
        // Not for whoever finds the locked phone, nor past the app lock.
        if (AppLock.on(this)) { Toast.makeText(applicationContext, "Doorman is locked: switch it in the app", Toast.LENGTH_LONG).show(); openApp(); return }
        when (problem) {
            null -> if (isLocked) unlockAndRun { flip() } else flip()
            NO_ANSWER -> { show(false, "Trying again…"); load() }
            else -> openApp()
        }
    }

    private fun flip() {
        job?.cancel()
        val before = known
        if (before != null) show(!before, "Switching…") else qsTile?.let { show(it.state == Tile.STATE_ACTIVE, "Switching…") }
        val app = applicationContext
        // Goes on when the panel closes, which ends this service: over Tailscale it can take some seconds.
        writes.launch {
            try {
                val on = withTimeout(40_000) {
                    val api = Api(app)
                    val was = before ?: read(api) ?: throw IllegalStateException(missing)
                    write(api, !was); !was
                }
                known = on
                if (scope.isActive) show(on, null) else requestListeningState(app, ComponentName(app, this@ToggleTile.javaClass))
            } catch (e: Exception) {
                Toast.makeText(app, "$label: ${if (e is TimeoutCancellationException) "no answer from the router" else e.message?.take(80)}", Toast.LENGTH_LONG).show()
                if (scope.isActive) { if (before != null) show(before, null) else load() }
            }
        }
    }

    /** Stays tappable: Android ignores taps on a tile that is "unavailable". */
    private fun trouble(why: String) { problem = why; show(false, why) }

    private fun openApp() {
        val i = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (android.os.Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(PendingIntent.getActivity(this, 0, i, PendingIntent.FLAG_IMMUTABLE))
        else @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated") startActivityAndCollapse(i)
    }

    private fun show(on: Boolean, sub: String?) {
        val t = qsTile ?: return
        t.label = label
        t.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (android.os.Build.VERSION.SDK_INT >= 29) t.subtitle = sub ?: if (on) "On" else "Off"
        t.icon = Icon.createWithResource(this, iconRes)
        t.updateTile()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private companion object {
        const val NO_ANSWER = "Can't reach router"
        val writes = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    }
}

class GameTile : ToggleTile() {
    override val label = "Game mode"
    override val missing = "Not on this router"
    override val iconRes = R.drawable.ic_game
    override suspend fun read(api: Api): Boolean? = api.get("game").let { if (it.has("error")) null else it.optBoolean("on") }
    override suspend fun write(api: Api, on: Boolean) { api.post("game_set", JSONObject().put("on", on)) }
}

class GuestTile : ToggleTile() {
    override val label = "Guest WiFi"
    override val missing = "Not set up yet"
    override suspend fun read(api: Api): Boolean? =
        api.get("wifi").optJSONObject("guest")?.let { if (!it.optBoolean("exists")) null else it.optBoolean("enabled") }
    override suspend fun write(api: Api, on: Boolean) { api.post("guest_enable", JSONObject().put("on", on)) }
}

/** Pauses every family profile at once, and lets them go on. */
class KidsTile : ToggleTile() {
    override val label = "Pause the kids"
    override val missing = "No family profiles"
    override val iconRes = R.drawable.ic_m_pause
    private suspend fun profiles(api: Api) = api.get("family").optJSONArray("profiles")?.objects().orEmpty()
    override suspend fun read(api: Api): Boolean? = profiles(api).let { l -> if (l.isEmpty()) null else l.all { it.optBoolean("paused") } }
    override suspend fun write(api: Api, on: Boolean) = pauseAll(api, on)

    companion object {
        suspend fun pauseAll(api: Api, on: Boolean) {
            val l = api.get("family").optJSONArray("profiles")?.objects().orEmpty()
            if (l.isEmpty()) throw IllegalStateException("no family profiles yet")
            l.filter { it.optBoolean("paused") != on }.forEach {
                api.post("family_set", JSONObject().put("id", it.optString("id")).put("set", JSONObject().put("paused", on)))
            }
        }
    }
}

/** Router, This app: the quick settings tiles, each with a button that adds it. */
class QuickButtonsPage(a: MainActivity) : SubPage(a) {
    override val title = "Quick buttons"
    override suspend fun load() {}

    override fun render(root: android.widget.LinearLayout) {
        root.note("Buttons in the panel you pull down from the top of the screen. They work without opening Doorman, also away from home.")
        root.sectionTitle("Add a button")
        root.card {
            TILES.forEach { t -> row(t.title, t.text, icon = t.icon) { add(t) } }
        }
        root.note("They ask for your fingerprint or PIN while the phone is locked. With the app lock on they open Doorman instead of switching. \"Guest WiFi\" needs a guest WiFi, and \"Pause the kids\" a family profile.")
    }

    private class T(val cls: Class<*>, val title: String, val text: String, val icon: Int)

    private fun add(t: T) {
        val by = "Pull down the panel twice, tap the pencil, and drag \"${t.title}\" to the others."
        if (android.os.Build.VERSION.SDK_INT < 33) { a.info("Add it by hand", by); return }
        val m = a.getSystemService(android.app.StatusBarManager::class.java)
        m.requestAddTileService(ComponentName(a, t.cls), t.title, Icon.createWithResource(a, t.icon), a.mainExecutor) { r ->
            when (r) {
                android.app.StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED -> a.toast("Added: pull down from the top")
                android.app.StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED -> a.toast("It's there already")
                android.app.StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_NOT_ADDED -> {}
                else -> a.info("Add it by hand", by)
            }
        }
    }

    private companion object {
        val TILES = listOf(
            T(KidsTile::class.java, "Pause the kids", "No internet for every family profile, until you tap again", R.drawable.ic_m_pause),
            T(GuestTile::class.java, "Guest WiFi", "On and off", R.drawable.ic_wifi),
            T(GameTile::class.java, "Game mode", "Gaming devices first", R.drawable.ic_game))
    }
}
