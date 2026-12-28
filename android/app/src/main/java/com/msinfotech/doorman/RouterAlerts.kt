package com.msinfotech.doorman

import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject

/**
 * Router → Alerts → Alerts sent by the router: straight from the router to
 * ntfy, Telegram, Discord or any other address, also while the phone sleeps.
 */
class RouterAlertsPage(a: MainActivity) : SubPage(a) {
    override val title = "Alerts sent by the router"
    private var data: JSONObject? = null

    override suspend fun load() { data = a.api.get("push") }

    private fun set(done: String, vararg v: Pair<String, Any>) =
        a.act(done) { a.api.post("push_set", JSONObject().put("set", JSONObject().apply { v.forEach { (k, x) -> put(k, x) } })) }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (d.has("error") && !d.has("events")) { root.card { row("Update the router for this", NEEDS_460) }; return }
        val services = d.optJSONArray("services")?.objects().orEmpty()
        val now = services.firstOrNull { it.optString("id") == d.optString("service") }

        root.card {
            if (now == null) {
                row("Where should they go?", "The router can send its alerts itself, to an app or chat you already use. " +
                    "They arrive while this phone sleeps, and on phones without Doorman.")
                buttons("Choose a service" to { pick(services, d) })
                return@card
            }
            switchRow("Send alerts", "The address and your choices stay when this is off", d.optBoolean("on")) { on ->
                set(if (on) "The router sends alerts" else "Off. Your settings stay", "on" to on)
            }
            row(now.optString("title"), listOfNotNull(d.optString("where").ifEmpty { null }, "Change where alerts go").joinToString("\n"), icon = R.drawable.ic_m_edit) { pick(services, d) }
            row("Send a test alert", "Goes out right now, also while alerts are off") { a.act("Sent. Look for it in ${now.optString("title")}") { a.api.post("push_test") } }
        }
        if (now != null) {
            val problem = if (d.isNull("error")) "" else d.optString("error")
            if (problem.isNotEmpty()) root.card(a.color(R.color.blocked_bg)) {
                row("The last alert didn't arrive", problem.replaceFirstChar { it.uppercase() } + "." +
                    d.optInt("waiting").let { if (it > 0) " $it waiting: the router tries again." else "" }, icon = R.drawable.ic_m_info)
            }
            root.sectionTitle("Which alerts")
            root.card {
                val events = d.optJSONArray("events")?.objects().orEmpty()
                val on = events.filter { it.optBoolean("on") }.map { it.optString("id") }.toMutableSet()
                events.forEach { e ->
                    switchRow(e.optString("title"), if (e.isNull("note")) null else e.optString("note"), e.optString("id") in on) { yes ->
                        if (yes) on += e.optString("id") else on -= e.optString("id")
                        set("Saved", "events" to JSONArray(on.toList()))
                    }
                }
            }
            root.note("Every alert starts with the router's name. The same alert comes at most every 5 minutes. " +
                "While the internet is down nothing can be sent: you hear about it, and how long it took, when it is back.")
        }
        root.note("They go straight from your router to the service you choose, not through Doorman. That service can read them, with device names in them. " +
            "What children do online is never sent.")
    }

    private fun pick(services: List<JSONObject>, d: JSONObject) {
        val about = mapOf("ntfy" to "Free app, no account. Also your own server", "telegram" to "Through a bot you make in a minute",
            "discord" to "Into a channel of your server", "webhook" to "Any address that takes a POST with JSON")
        MaterialAlertDialogBuilder(a).setTitle("Send alerts to")
            .setTiles(services.map { s -> s.optString("title") + (about[s.optString("id")]?.let { "\n$it" } ?: "") }.toTypedArray()) { _, i -> form(services[i], d) }
            .setNegativeButton("Cancel", null).show()
    }

    private fun form(s: JSONObject, d: JSONObject) {
        val id = s.optString("id"); val same = d.optString("service") == id
        val needs = s.optJSONArray("needs")?.strings().orEmpty(); val fields = needs + s.optJSONArray("optional")?.strings().orEmpty()
        fun keep(has: String) = if (same && d.optBoolean(has)) " (empty = keep)" else ""
        val help = when (id) {
            "ntfy" -> "1. Install the ntfy app and tap + to subscribe to a topic.\n2. Give the topic a long name nobody can guess: whoever knows it can read your alerts.\n" +
                "3. Type its address here, for example https://ntfy.sh/home-x7k2m9q4. The token is only for servers with a login."
            "telegram" -> "1. In Telegram, write to @BotFather: /newbot. It answers with the bot's token.\n2. Open your new bot and tap Start.\n" +
                "3. Write to @userinfobot: it tells you your chat ID, a number."
            "discord" -> "In Discord on a computer: Edit channel, Integrations, Webhooks, New webhook, Copy webhook URL."
            else -> "The router sends a POST with JSON: router, event, title, text, urgent and time. The token goes along as \"Authorization: Bearer\"."
        }
        a.formDialog(s.optString("title"), fields.map { k -> when (k) {
            "url" -> Triple(when (id) { "ntfy" -> "Topic address"; "discord" -> "Webhook URL"; else -> "Address" } + keep("has_url"), "", IP)
            "token" -> Triple((if (id == "telegram") "Bot token" else "Token (optional)") + keep("has_token"), "", PASSWORD)
            else -> Triple("Chat ID" + keep("has_chat"), "", IP)
        } }, ok = "Save", message = help) { v ->
            a.act("Saved. Send a test to see if it arrives") {
                a.api.post("push_set", JSONObject().put("set", JSONObject().put("on", true).put("service", id).apply { fields.forEachIndexed { i, k -> put(k, v[i]) } }))
            }
        }
    }
}

/** Hang up the internet connection and dial again, without restarting the router. */
object Reconnect {
    fun ask(a: MainActivity) = a.confirm("Reconnect the internet?", "The router hangs up and dials again. Everyone is without internet for about half a minute; " +
        "WiFi and the home network stay on. You may get a new internet address. It isn't counted as an outage.", "Reconnect") {
        a.act("Reconnecting. Back in about half a minute") { a.api.post("wan_reconnect") }
    }
}
