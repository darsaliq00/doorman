package com.msinfotech.doorman

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.ContextThemeWrapper
import android.view.View
import android.widget.RemoteViews
import android.widget.Toast
import androidx.appcompat.content.res.AppCompatResources
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The home screen widgets, all but the first one (StatusWidget). Each kind asks
 * the router for what it shows ([fetch]), which is kept, so a widget that can't
 * reach the router still shows the last answer and how old it is. [draw] makes
 * the picture from that, [run] does what a button says (WidgetKinds.kt).
 *
 * Android asks for a new picture every 30 minutes. In between they are fresh
 * after a tap on the time, when the app is left, and, for the ones marked
 * [live], when the router tells the background alerts that something changed.
 */
abstract class DoormanWidget : AppWidgetProvider() {
    abstract val kind: String
    /** Changes with who is online or paused, so background alerts keep it fresh. */
    open val live = false
    /** Shows every router, not one. */
    open val everyRouter = false

    abstract suspend fun fetch(c: Context, api: Api): JSONObject
    abstract fun draw(w: Pen, d: JSONObject): RemoteViews
    /** What a button does; the answer is shown to the person. */
    open suspend fun run(c: Context, api: Api, router: String, act: String, arg: JSONObject): String = ""

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = later(context) { Widgets.refresh(it, this, ids) }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) = Widgets.drawAll(context.applicationContext, this, intArrayOf(id))

    override fun onDeleted(context: Context, ids: IntArray) = ids.forEach { Widgets.setup(context, it, null) }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            Widgets.REFRESH -> {
                Widgets.drawAll(context.applicationContext, this, busy = true)
                later(context) { Widgets.refresh(it, this) }
            }
            Widgets.ACT -> act(context, intent)
        }
    }

    private fun act(context: Context, intent: Intent) {
        val app = context.applicationContext
        val router = intent.getStringExtra("router") ?: return
        val act = intent.getStringExtra("wa") ?: return
        // Drawn before the app lock was turned on: from now on its buttons open the app.
        if (AppLock.on(app)) {
            Toast.makeText(app, "Doorman is locked: tap again to open it", Toast.LENGTH_LONG).show()
            Widgets.drawAll(app, this)
            return
        }
        Widgets.drawAll(app, this, busy = true)
        later(context) {
            val said = try { withTimeout(25_000) { run(app, Api(app, router), router, act, JSONObject(intent.getStringExtra("wx") ?: "{}")) } }
                catch (e: Exception) { "Didn't work: ${e.message?.take(80)}" }
            if (said.isNotEmpty()) withContext(Dispatchers.Main) { Toast.makeText(app, said, Toast.LENGTH_SHORT).show() }
            Widgets.refresh(app, this)
        }
    }

    private fun later(context: Context, work: suspend (Context) -> Unit) {
        val app = context.applicationContext
        val result = goAsync()
        CoroutineScope(Dispatchers.IO).launch { try { work(app) } finally { result.finish() } }
    }
}

object Widgets {
    const val REFRESH = "com.msinfotech.doorman.widgets.REFRESH"
    const val ACT = "com.msinfotech.doorman.widgets.ACT"
    const val AWAY = "Can't reach your router"

    val all: List<DoormanWidget> by lazy { listOf(PeopleWidget(), DataWidget(), HealthWidget(), RouterWidget(), SmallWidget(), RoutersWidget(),
        KidsWidget(), NewDeviceWidget(), ButtonsWidget(), DeviceWidget(), GuestWidget(), SmartWidget()) }

    /** Shows MainActivity that a button press came from our own widget: other apps can open that screen too. */
    fun pass(c: Context): String {
        val p = c.getSharedPreferences("widgets", Context.MODE_PRIVATE)
        return p.getString("pass", null) ?: java.util.UUID.randomUUID().toString().also { p.edit().putString("pass", it).apply() }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val locks = java.util.concurrent.ConcurrentHashMap<String, Mutex>()
    private fun store(c: Context) = c.getSharedPreferences("widgets", Context.MODE_PRIVATE)

    fun ids(c: Context, w: DoormanWidget): IntArray = AppWidgetManager.getInstance(c)?.getAppWidgetIds(ComponentName(c, w.javaClass)) ?: IntArray(0)

    // --- What a person set up for one widget (WidgetSetup) ---

    fun setup(c: Context, id: Int): JSONObject? = store(c).getString("setup_$id", null)?.let { try { JSONObject(it) } catch (e: Exception) { null } }
    fun setup(c: Context, id: Int, v: JSONObject?) = store(c).edit().apply { if (v == null) remove("setup_$id") else putString("setup_$id", v.toString()) }.apply()

    /** The router a widget is about: the one it was set up with, else the one picked in the app. */
    private fun routerOf(c: Context, w: DoormanWidget, id: Int): String? =
        if (w.everyRouter) "all" else setup(c, id)?.optString("router")?.takeIf { it.isNotEmpty() } ?: Prefs(c).current?.id

    // --- New data ---

    suspend fun refresh(c: Context, w: DoormanWidget, only: IntArray? = null) {
        val ids = only ?: ids(c, w)
        if (ids.isEmpty()) return
        for ((router, some) in ids.groupBy { routerOf(c, w, it) }) {
            if (router != null && Prefs(c).configured && (router == "all" || Prefs(c).router(router) != null)) locks.getOrPut("${w.kind}_$router") { Mutex() }.withLock {
                val key = "${w.kind}_$router"
                try {
                    val d = withTimeout(25_000) { w.fetch(c, Api(c, router.takeIf { it != "all" })) }
                    store(c).edit().putString("data_$key", d.toString()).putLong("at_$key", now()).remove("bad_$key").apply()
                } catch (e: Exception) {
                    store(c).edit().putString("bad_$key", if (e is WidgetNote) e.message else AWAY).apply()
                }
            }
            drawAll(c, w, some.toIntArray())
        }
    }

    /** What a kind showed last, for what only counts from then on. */
    fun last(c: Context, w: DoormanWidget, router: String): JSONObject? = store(c).getString("data_${w.kind}_$router", null)?.let { JSONObject(it) }

    /** The app was left: what was changed in it shows on the home screen too. */
    fun refreshAll(context: Context) {
        val c = context.applicationContext
        all.filter { ids(c, it).isNotEmpty() }.forEach { w -> scope.launch { refresh(c, w) } }
    }

    private val waiting = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    /** The router says something changed: a device came, went or waits. Several changes at once count as one. */
    fun changed(context: Context, routerId: String) {
        val c = context.applicationContext
        val some = all.filter { it.live && ids(c, it).any { id -> routerOf(c, it, id) == routerId } }
        if (some.isEmpty() || !waiting.add(routerId)) return
        scope.launch {
            delay(1500)
            waiting.remove(routerId)
            some.forEach { w -> refresh(c, w, ids(c, w).filter { routerOf(c, w, it) == routerId }.toIntArray()) }
        }
    }

    // --- Pictures ---

    fun drawAll(c: Context, w: DoormanWidget, ids: IntArray = ids(c, w), busy: Boolean = false) {
        val m = AppWidgetManager.getInstance(c) ?: return
        for (id in ids) {
            val v = try { one(c, w, id, m, busy) } catch (e: Exception) { Pen(c, w, id, "", 0, null, false, 0, 0).message("Doorman can't draw this: ${e.javaClass.simpleName}") }
            m.updateAppWidget(id, v)
        }
    }

    private fun one(c: Context, w: DoormanWidget, id: Int, m: AppWidgetManager, busy: Boolean): RemoteViews {
        val router = routerOf(c, w, id); val key = "${w.kind}_$router"; val s = store(c); val o = m.getAppWidgetOptions(id)
        val upright = c.resources.configuration.orientation != Configuration.ORIENTATION_LANDSCAPE
        val pen = Pen(c, w, id, router.orEmpty(), s.getLong("at_$key", 0), s.getString("bad_$key", null), busy,
            o.getInt(if (upright) AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH else AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH),
            o.getInt(if (upright) AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT else AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT))
        if (!Prefs(c).configured) return pen.message("Open Doorman to add your router")
        if (router != "all" && Prefs(c).router(router) == null) return pen.message("Its router was removed from Doorman")
        val d = s.getString("data_$key", null)?.let { JSONObject(it) }
            ?: return pen.message(if (busy || pen.bad == null) "Asking your router…" else "${pen.bad}. Tap to try again", again = true)
        return w.draw(pen, d)
    }

    fun now() = System.currentTimeMillis() / 1000
}

/** Said as it is on the widget, where "can't reach your router" would be wrong. */
class WidgetNote(message: String) : IllegalStateException(message)

/** Like Api.get, but an answer that is an error ends it: an old Doorman, or not allowed. */
suspend fun Api.need(action: String, query: String = ""): JSONObject = get(action, query).also {
    if (it.length() == 0) throw IllegalStateException("no answer")
    if (it.has("error")) throw WidgetNote(it.optString("error").let { e -> if (e.contains("unknown")) "Update Doorman on the router for this" else e.replaceFirstChar { x -> x.uppercase() } })
}

/** Draws one widget: what all kinds have in common. [width] and [height] are its room in dp, 0 when the launcher doesn't say. */
class Pen(val c: Context, private val w: DoormanWidget, val id: Int, val router: String, val at: Long, val bad: String?, private val busy: Boolean, val width: Int, val height: Int) {
    private val themed = ContextThemeWrapper(c, R.style.Theme_DeviceGuard)
    val setup get() = Widgets.setup(c, id)

    fun layout(res: Int) = RemoteViews(c.packageName, res)

    /** "19:42", or since when it knows nothing new. */
    val note: String get() = if (busy) "…" else if (bad != null) "${if (bad == Widgets.AWAY) "not reachable" else "old"} · ${clock(at)}" else clock(at)

    /** The first line: icon, title, and when it was asked. A tap on it asks again. */
    fun head(v: RemoteViews, icon: Int, title: String, more: String = "") {
        icon(v, R.id.wg_icon, icon)
        v.setTextViewText(R.id.wg_title, title)
        note(v, more)
        page(v)
    }

    fun note(v: RemoteViews, more: String = "") {
        v.setTextViewText(R.id.wg_note, if (more.isEmpty() || bad != null) note else "$more · $note")
        tint(v, R.id.wg_note, if (bad != null) R.color.i_orange else R.color.ink_soft)
        v.setOnClickPendingIntent(R.id.wg_head, again())
    }

    fun message(text: String, again: Boolean = false, tap: PendingIntent? = null) = layout(R.layout.wg_message).also { v ->
        icon(v, R.id.wg_icon, R.drawable.ic_shield)
        v.setTextViewText(R.id.wg_text, text)
        v.setOnClickPendingIntent(android.R.id.background, tap ?: if (again) again() else app())
    }

    // --- Colours that follow the phone's light and dark ---

    fun tint(v: RemoteViews, view: Int, color: Int) = tint(c, v, view, color)

    fun tintIcon(v: RemoteViews, view: Int, color: Int) = if (Build.VERSION.SDK_INT >= 31) v.setColor(view, "setColorFilter", color) else v.setInt(view, "setColorFilter", c.getColor(color))

    /** An icon as a white picture: launchers can't load ours, which take their colour from the app's theme. The layout gives it its colour. */
    fun icon(v: RemoteViews, view: Int, res: Int, dp: Int = 24, color: Int? = null) {
        val px = c.dp(dp)
        val b = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
        AppCompatResources.getDrawable(themed, res)?.mutate()?.apply { setTint(-1); setBounds(0, 0, px, px); draw(Canvas(b)) }
        v.setImageViewBitmap(view, b)
        color?.let { tintIcon(v, view, it) }
    }

    /** A drawing with colours of its own, made twice: for light and for dark. */
    fun picture(v: RemoteViews, view: Int, w: Int, h: Int, draw: (Context, Canvas) -> Unit) {
        fun make(night: Int): Bitmap {
            val o = Configuration(c.resources.configuration).apply { uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night }
            return Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also { draw(c.createConfigurationContext(o), Canvas(it)) }
        }
        if (Build.VERSION.SDK_INT >= 31) v.setIcon(view, "setImageIcon", Icon.createWithBitmap(make(Configuration.UI_MODE_NIGHT_NO)), Icon.createWithBitmap(make(Configuration.UI_MODE_NIGHT_YES)))
        else v.setImageViewBitmap(view, make(c.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK))
    }

    fun px(dp: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, dp, c.resources.displayMetrics)

    fun show(v: RemoteViews, view: Int, on: Boolean) = v.setViewVisibility(view, if (on) View.VISIBLE else View.GONE)

    // --- Taps ---

    private val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT

    // Two taps only differ for Android when their addresses do.
    private fun uri(vararg s: String) = Uri.fromParts("doorman-widget", "${w.kind}/$id/$router", s.joinToString("/"))

    private fun again() = PendingIntent.getBroadcast(c, 0, Intent(c, w.javaClass).setAction(Widgets.REFRESH).setData(uri("again")), flags)

    /** Opens the app on this widget's router, on a page of the search ([MainActivity.fromWidget]) or a [shortcut]. */
    fun app(page: String = "", device: String = "", shortcut: String = "", router: String = this.router): PendingIntent = PendingIntent.getActivity(c, 0,
        Intent(c, MainActivity::class.java).setAction(Intent.ACTION_VIEW).setData(uri("app", page, device, shortcut, router)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra("w_router", router).putExtra("w_page", page).putExtra("w_device", device).apply { if (shortcut.isNotEmpty()) putExtra("shortcut", shortcut) }, flags)

    fun page(v: RemoteViews, page: String = "", device: String = "") = v.setOnClickPendingIntent(android.R.id.background, app(page, device))

    fun pick(): PendingIntent = PendingIntent.getActivity(c, 0, Intent(c, WidgetSetup::class.java).setData(uri("setup"))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id).putExtra("kind", w.kind), flags)

    /** A button. With the app lock on it opens the app, which asks [question] and for the fingerprint. */
    fun tap(v: RemoteViews, view: Int, act: String, question: String, arg: JSONObject = JSONObject()) {
        val i = if (AppLock.on(c)) Intent(c, MainActivity::class.java).setAction(Intent.ACTION_VIEW).putExtra("wk", w.kind).putExtra("wq", question).putExtra("wp", Widgets.pass(c))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            else Intent(c, w.javaClass).setAction(Widgets.ACT)
        i.setData(uri("act", act, arg.toString())).putExtra("wa", act).putExtra("wx", arg.toString()).putExtra("router", router)
        v.setOnClickPendingIntent(view, if (AppLock.on(c)) PendingIntent.getActivity(c, 0, i, flags) else PendingIntent.getBroadcast(c, 0, i, flags))
    }

    companion object {
        fun tint(c: Context, v: RemoteViews, view: Int, color: Int) = if (Build.VERSION.SDK_INT >= 31) v.setColor(view, "setTextColor", color) else v.setTextColor(view, c.getColor(color))

        /** "19:42" today or last night, "Tue 19:42" this week, else "12 Dec". */
        fun clock(t: Long): String {
            if (t <= 0) return ""
            fun day(x: Long) = SimpleDateFormat("yyyyMMdd", Locale.US).format(Date(x * 1000))
            return if (day(t) == day(Widgets.now()) || Widgets.now() - t in 0..(20 * 3600)) OutagesPage.hm(t)
                else SimpleDateFormat(if (Widgets.now() - t < 6 * 86400) "EEE HH:mm" else "d MMM", Locale.getDefault()).format(Date(t * 1000))
        }
    }
}
