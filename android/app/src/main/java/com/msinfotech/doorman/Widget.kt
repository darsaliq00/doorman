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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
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
                v.setTextColor(R.id.w_status, context.color(if (s.online) R.color.approved else R.color.blocked))
                v.setTextViewText(R.id.w_speed, speedLine(context, s))
                v.setTextViewText(R.id.w_devices, "${s.devices} devices online · ${s.router}")
                v.setTextViewText(R.id.w_game, when (s.game) { true -> "🎮 Game ON"; false -> "🎮 Game off"; null -> "🎮 —" })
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
                append(mark, android.text.style.ForegroundColorSpan(context.color(color)), android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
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
    abstract val label: String
    open val iconRes = R.drawable.ic_wifi
    abstract suspend fun read(api: Api): Boolean?
    abstract suspend fun write(api: Api, on: Boolean)

    override fun onStartListening() {
        super.onStartListening()
        if (!Prefs(this).configured) { show(null, "Set up Doorman"); return }
        job?.cancel()
        job = scope.launch {
            val on = try { withTimeout(20_000) { read(Api(applicationContext)) } } catch (e: Exception) { null }
            show(on, if (on == null) "Can't reach router" else null)
        }
    }

    override fun onClick() {
        super.onClick()
        val tile = qsTile ?: return
        if (tile.state == Tile.STATE_UNAVAILABLE) { onStartListening(); return }
        val on = tile.state != Tile.STATE_ACTIVE
        show(on, "Switching…")
        scope.launch {
            try {
                withTimeout(25_000) { write(Api(applicationContext), on) }
                show(on, null)
            } catch (e: Exception) {
                Toast.makeText(applicationContext, "$label: ${e.message?.take(80)}", Toast.LENGTH_SHORT).show()
                show(!on, null)
            }
        }
    }

    private fun show(on: Boolean?, sub: String?) {
        val t = qsTile ?: return
        t.label = label
        t.state = when (on) { true -> Tile.STATE_ACTIVE; false -> Tile.STATE_INACTIVE; null -> Tile.STATE_UNAVAILABLE }
        if (android.os.Build.VERSION.SDK_INT >= 29) t.subtitle = sub ?: when (on) { true -> "On"; false -> "Off"; null -> "" }
        t.icon = Icon.createWithResource(this, iconRes)
        t.updateTile()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }
}

class GameTile : ToggleTile() {
    override val label = "Game mode"
    override val iconRes = R.drawable.ic_game
    override suspend fun read(api: Api): Boolean? = api.get("game").let { if (it.has("error")) null else it.optBoolean("on") }
    override suspend fun write(api: Api, on: Boolean) { api.post("game_set", JSONObject().put("on", on)) }
}

class GuestTile : ToggleTile() {
    override val label = "Guest WiFi"
    override suspend fun read(api: Api): Boolean? =
        api.get("wifi").optJSONObject("guest")?.let { if (!it.optBoolean("exists")) null else it.optBoolean("enabled") }
    override suspend fun write(api: Api, on: Boolean) { api.post("guest_enable", JSONObject().put("on", on)) }
}
