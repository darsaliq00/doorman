package com.msinfotech.doorman

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import android.widget.LinearLayout
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/** Picks what a widget shows: the buttons, the device, or the plugs. The launcher opens it for a new widget, or after a long press on one. */
class WidgetSetup : AppCompatActivity() {
    private lateinit var body: LinearLayout
    private var id = AppWidgetManager.INVALID_APPWIDGET_ID
    private lateinit var widget: DoormanWidget
    private lateinit var router: String

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        // Left without picking: the launcher takes a new widget away again.
        setResult(RESULT_CANCELED, answer())
        val cls = AppWidgetManager.getInstance(this)?.getAppWidgetInfo(id)?.provider?.className
        widget = Widgets.all.firstOrNull { it.javaClass.name == cls } ?: run { finish(); return }
        router = Prefs(this).current?.id ?: run { toast("Open Doorman and add your router first"); finish(); return }

        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fitsSystemWindows = true }
        root.addView(MaterialToolbar(this).apply {
            title = when (widget) { is ButtonsWidget -> "Pick up to $MAX buttons"; is DeviceWidget -> "Pick a device"; else -> "Pick up to $MAX plugs and lights" }
            setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
            navigationContentDescription = "Back"
            setNavigationOnClickListener { finish() }
        })
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(12), dp(8), dp(12), dp(24)) }
        root.addView(NestedScrollView(this).apply { addView(body) }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)

        when (widget) {
            is ButtonsWidget -> buttons()
            is DeviceWidget -> ask({ api -> api.list().devices.filter { it.state != "pending" } }) { list ->
                devices(list, "No devices yet") { d -> save(JSONObject().put("mac", d.mac)) }
            }
            is SmartWidget -> ask({ SmartWidget.parts(it).filter { p -> p.optBoolean("here") } }) { plugs(it) }
            else -> save(JSONObject())
        }
    }

    private fun answer() = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    /** Ask the router something, with a card that says so meanwhile, and a way to try again. */
    private fun <T> ask(what: suspend (Api) -> T, then: (T) -> Unit) {
        body.removeAllViews()
        body.card { row("Asking your router…") }
        lifecycleScope.launch {
            val r = try { what(Api(this@WidgetSetup, router)) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                body.removeAllViews()
                body.card { row("Can't reach your router", e.message?.take(120)); buttons("Try again" to { ask(what, then) }) }
                return@launch
            }
            body.removeAllViews()
            then(r)
        }
    }

    private fun devices(list: List<Device>, none: String, first: Set<DeviceTypes.Kind> = emptySet(), picked: (Device) -> Unit) {
        if (list.isEmpty()) { body.card { row(none) }; return }
        body.card {
            list.sortedWith(compareBy({ DeviceTypes.of(this@WidgetSetup, it).kind !in first }, { !it.online }, { it.label.lowercase() })).forEach { d ->
                row(DeviceTypes.label(this@WidgetSetup, d), if (d.online) "Online" else "Seen ${Pen.clock(d.lastSeen)}", icon = DeviceTypes.of(this@WidgetSetup, d).kind.icon) { picked(d) }
            }
        }
    }

    /** Switches for up to [MAX] things, and Save. */
    private fun <T> several(all: List<T>, on: MutableList<T>, title: (T) -> String, text: (T) -> String?, save: () -> Unit) {
        body.removeAllViews()
        body.card {
            all.forEach { x ->
                lateinit var sw: com.google.android.material.materialswitch.MaterialSwitch
                sw = switchRow(title(x), text(x), x in on) { v ->
                    if (!v) on -= x
                    else if (x in on) {}
                    else if (on.size < MAX) on += x
                    else { sw.isChecked = false; toast("Up to $MAX. Turn one off first.") }
                }
            }
        }
        body.note("They stand in the order you turn them on.")
        body.buttons("Save" to { if (on.isEmpty()) toast("Pick at least one") else save() })
    }

    private fun buttons() {
        val old = Widgets.setup(this, id); val on = (widget as ButtonsWidget).picked(old).toMutableList()
        several(ButtonsWidget.Tap.entries.toList(), on, { it.title }, { it.text }) {
            val out = JSONObject().put("taps", JSONArray(on.map { it.id })).put("pc", old?.optJSONObject("pc"))
            if (ButtonsWidget.Tap.WAKE !in on) save(out)
            else ask({ api -> api.list().devices.filter { it.state == "approved" } }) { list ->
                body.note("Which computer should the button wake? It needs a cable, and Wake-on-LAN turned on in its own settings.")
                devices(list, "No devices yet", setOf(DeviceTypes.Kind.DESKTOP, DeviceTypes.Kind.LAPTOP)) { d -> save(out.put("pc", JSONObject().put("mac", d.mac).put("name", DeviceTypes.label(this, d)))) }
            }
        }
    }

    private fun plugs(all: List<JSONObject>) {
        if (all.isEmpty()) { body.card { row("No plugs or lights yet", "Look for them in Doorman first: Router, Smart plugs and lights") }; return }
        val had = Widgets.setup(this, id)?.optJSONArray("parts")?.strings().orEmpty()
        val on = all.filter { SmartWidget.key(it) in had }.toMutableList()
        several(all, on, { it.optString("name") }, { if (it.optBoolean("light")) "Light" else "Plug" }) {
            save(JSONObject().put("parts", JSONArray(on.map { SmartWidget.key(it) })))
        }
    }

    private fun save(o: JSONObject) {
        Widgets.setup(this, id, o.put("router", router))
        setResult(RESULT_OK, answer())
        // This router may not have been asked for this kind yet.
        sendBroadcast(Intent(this, widget.javaClass).setAction(Widgets.REFRESH))
        finish()
    }

    private companion object { const val MAX = 4 }
}

/** Router, This app: the home screen widgets, each with a tap that puts it there. */
class WidgetsPage(a: MainActivity) : SubPage(a) {
    override val title = TITLE
    override suspend fun load() {}

    override fun render(root: LinearLayout) {
        val m = AppWidgetManager.getInstance(a); val can = m?.isRequestPinAppWidgetSupported == true
        root.note(if (can) "Tap one to put it on your home screen. You can make it larger there: hold it, then drag its edge."
            else "Your home screen adds them its own way: hold an empty place on it, pick Widgets, then Doorman.")
        fun part(title: String, list: List<W>) {
            root.sectionTitle(title)
            root.card { list.forEach { x -> row(x.title, x.text, icon = x.icon, onClick = if (!can) null else ({
                if (m?.requestPinAppWidget(ComponentName(a, x.cls), null, null) != true) a.info("Add it by hand", "Hold an empty place on your home screen, pick Widgets, then Doorman.")
            })) } }
        }
        part("To look at", LOOK)
        part("With buttons", TAP)
        val mine = Widgets.all.filter { it is ButtonsWidget || it is DeviceWidget || it is SmartWidget }.flatMap { w -> Widgets.ids(a, w).map { w to it } }
        if (mine.isNotEmpty()) {
            root.sectionTitle("Change what they show")
            root.card { mine.forEach { (w, id) ->
                val s = Widgets.setup(a, id)
                val (name, text) = when (w) {
                    is ButtonsWidget -> "Your buttons" to w.picked(s).joinToString { it.title }
                    is DeviceWidget -> "One device: which one" to (s?.optString("mac")?.ifEmpty { null } ?: "Not picked yet")
                    else -> "Smart plugs: which ones" to "${s?.optJSONArray("parts")?.length() ?: "The first 4"} picked"
                }
                row(name, text, icon = R.drawable.ic_m_edit) { a.startActivity(Intent(a, WidgetSetup::class.java).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)) }
            } }
        }
        root.note("The time in the corner is when the router was last asked. A tap on it asks again. By themselves they ask every 30 minutes, " +
            "and with background alerts on also when a device comes, goes or waits. With the app lock on, their buttons open Doorman, which asks for your fingerprint first.")
        root.note("Anyone who holds your unlocked phone can see them. The guest WiFi widget shows the code for joining it.")
    }

    private class W(val cls: Class<*>, val title: String, val text: String, val icon: Int)

    companion object {
        const val TITLE = "Home screen widgets"
        private val LOOK = listOf(
            W(PeopleWidget::class.java, "Who's home", "Who is home, and since when", R.drawable.ic_m_group),
            W(DataWidget::class.java, "Data today", "Today, this month, the last 7 days, and who used most", R.drawable.ic_m_data_usage),
            W(HealthWidget::class.java, "Internet health", "Online or not, ping, and breaks in the last 24 hours", R.drawable.ic_m_health_and_safety),
            W(RouterWidget::class.java, "Router health", "Temperature, free memory, how long it runs", R.drawable.ic_m_router),
            W(SmallWidget::class.java, "Small status", "One square: devices online, or down since when", R.drawable.ic_wifi),
            W(RoutersWidget::class.java, "All routers", "Every router and access point in this app", R.drawable.ic_m_lan),
            W(StatusWidget::class.java, "Status and speed", "Speed now, devices online, game mode", R.drawable.ic_m_speed))
        private val TAP = listOf(
            W(KidsWidget::class.java, "Kids", "Time left, pause, 30 more minutes", R.drawable.ic_m_timer),
            W(NewDeviceWidget::class.java, "New device", "Allow or block who wants to join", R.drawable.ic_dev_phone),
            W(ButtonsWidget::class.java, "Buttons", "Four you pick: guest WiFi, lights, wake a computer and more", R.drawable.ic_m_tune),
            W(DeviceWidget::class.java, "One device", "Online or not, data today, pause", R.drawable.ic_dev_tv),
            W(GuestWidget::class.java, "Guest WiFi", "The QR code for guests, on and off", R.drawable.ic_m_qr_code_scanner),
            W(SmartWidget::class.java, "Smart plugs", "Up to four plugs and lights", R.drawable.ic_m_lightbulb))
    }
}
