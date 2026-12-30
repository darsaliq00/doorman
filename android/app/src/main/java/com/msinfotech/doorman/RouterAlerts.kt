package com.msinfotech.doorman

import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONArray
import org.json.JSONObject
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.appcompat.app.AlertDialog
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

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
            // Newer than 4.8.4. They decide about devices, so only for who may do that.
            if (now.optString("id") == "telegram" && d.has("buttons") && a.can("devices")) {
                if (d.optBoolean("buttons_ok")) switchRow("Buttons under new devices", "Approve, allow for 24 hours or block a device right in Telegram", d.optBoolean("buttons")) { on ->
                    if (!on) set("Buttons are off", "buttons" to false)
                    else MaterialAlertDialogBuilder(a).setTitle("Decide in Telegram?").setMessage(BUTTONS)
                        .setPositiveButton("Turn on") { _, _ -> set("The next new device comes with buttons", "buttons" to true) }
                        .setNegativeButton("Cancel") { _, _ -> a.redraw() }.setOnCancelListener { a.redraw() }.show()
                } else row("Buttons under new devices", "Only in a private chat with the bot: the chat ID must be your own number, not a group or channel")
            }
            // Newer than 4.8.4 too. It can do a bit of everything, so only the owner hands it out.
            if (now.optString("id") == "telegram" && d.has("menu") && a.can("owner")) {
                val menu = d.optBoolean("menu")
                if (d.optBoolean("buttons_ok")) switchRow("Menu in Telegram", "Send /menu to your bot: devices, family, ping, guest WiFi and more", menu) { on ->
                    if (!on) set("The menu is off", "menu" to false)
                    else ask("Turn on the menu?", MENU) { set("On. Send /menu to your bot in a few seconds", "menu" to true) }
                }
                if (menu) switchRow("Restarting from the menu", "Reconnect the internet, restart the WiFi or the router. It asks a second time", d.optBoolean("big")) { on ->
                    if (!on) set("Off", "big" to false)
                    else ask("Allow restarting?", "Whoever can open your Telegram can then cut everyone off for a few minutes. After a restart or a reconnect the bot is back by itself.") { set("On. Send /menu again", "big" to true) }
                }
                row("Give the bot Doorman's picture", "And a short description. Its name stays as you chose it") { a.act { look(a) } }
            }
        }
        if (now != null) {
            val problem = if (d.isNull("error")) "" else d.optString("error")
            if (problem.isNotEmpty()) root.card(a.color(R.color.blocked_bg)) {
                row("The last alert didn't arrive", problem.replaceFirstChar { it.uppercase() } + "." +
                    d.optInt("waiting").let { if (it > 0) " $it waiting: the router tries again." else "" }, icon = R.drawable.ic_m_info)
            }
            val stuck = if (d.isNull("buttons_error")) "" else d.optString("buttons_error")
            if (stuck.isNotEmpty()) root.card(a.color(R.color.blocked_bg)) { row("Buttons and menu don't work right now", stuck.replaceFirstChar { it.uppercase() } + ".", icon = R.drawable.ic_m_info) }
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

    private fun ask(title: String, text: String, yes: () -> Unit) {
        MaterialAlertDialogBuilder(a).setTitle(title).setMessage(text).setPositiveButton("Turn on") { _, _ -> yes() }
            .setNegativeButton("Cancel") { _, _ -> a.redraw() }.setOnCancelListener { a.redraw() }.show()
    }

    private companion object {
        const val MENU = "Send /menu to your bot and it answers with buttons: who is online and who is home, ping, speed test, pausing a child's devices, extra time, guest WiFi, ad blocking, blocking a website, lights, reports and more.\n\nAlerts get buttons too: when a child asks for more time (turn that alert on above), you answer right there.\n\n" +
            "Whoever can open your Telegram can then do these things, so protect it with a passcode and two-step verification. Only your own account counts.\n\n" +
            "The router stays in touch with Telegram all the time for this: a few MB of memory, and about 10 MB of data a day. Names of your devices go through Telegram."

        const val BUTTONS = "Alerts about new devices get the buttons Approve, 24 hours and Block, and Undo for 5 minutes afterwards. This works with protection on.\n\n" +
            "Whoever can open your Telegram can then let devices into your network, so protect it with a passcode and two-step verification. Only taps from your own account count.\n\n" +
            "The router asks Telegram whether you tapped, only while an alert waits for an answer. Nothing is opened to the internet.\n\nUse a bot that is for this router alone."
    }

    private fun pick(services: List<JSONObject>, d: JSONObject) {
        val about = mapOf("ntfy" to "Free app, no account. Also your own server", "telegram" to "Through a bot you make in a minute",
            "discord" to "Into a channel of your server", "webhook" to "Any address that takes a POST with JSON")
        MaterialAlertDialogBuilder(a).setTitle("Send alerts to")
            .setTiles(services.map { s -> s.optString("title") + (about[s.optString("id")]?.let { "\n$it" } ?: "") }.toTypedArray()) { _, i ->
                if (services[i].optString("id") == "telegram" && d.has("menu") && a.can("owner")) TelegramLink(a).how { form(services[i], d) } else form(services[i], d)
            }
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

/** The bot's picture and texts. Says what came of it. */
private suspend fun look(a: MainActivity) {
    val r = a.api.post("telegram_look")
    a.toast(if (r.optBoolean("photo")) "Done. Telegram may show the old picture for a while" else "The texts are set, but Telegram didn't take the picture")
}

/**
 * Connecting a Telegram bot: paste what @BotFather wrote, open the bot, tap
 * Start. The router finds out by itself whose chat it is (telegram.uc).
 */
class TelegramLink(private val a: MainActivity) {
    private val token = Regex("[0-9]{5,15}:[A-Za-z0-9_-]{30,64}")

    private fun open(url: String) = try { a.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } catch (e: Exception) { a.toast("Install Telegram first") }

    /** Buttons that leave the dialog open: people go to Telegram and come back. */
    private fun AlertDialog.stay(which: Int, run: () -> Unit) = getButton(which).setOnClickListener { run() }

    fun how(byHand: () -> Unit) {
        val d = MaterialAlertDialogBuilder(a).setTitle("Connect Telegram").setMessage(
            "1. Tap Open BotFather and send /newbot there. Choose any name; the second one has to end in \"bot\".\n\n" +
            "2. BotFather answers with a long message that has a token in it. Copy that message.\n\n3. Come back here and tap Paste.\n\n" +
            "The router does the rest: your chat, the picture, the buttons and the menu. You have a bot already? Skip step 1 and copy its token: in BotFather, /mybots, your bot, API Token. No other program or router may use the same bot.\n\n" +
            "Whoever can open your Telegram can then let devices in and use the menu, so protect it with a passcode. Restarting from Telegram stays off.")
            .setPositiveButton("Paste", null).setNeutralButton("Open BotFather", null).setNegativeButton("By hand") { _, _ -> byHand() }.show()
        d.stay(AlertDialog.BUTTON_NEUTRAL) { open("https://t.me/BotFather?text=%2Fnewbot") }
        d.stay(AlertDialog.BUTTON_POSITIVE) {
            val clip = (a.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
            val text = if (clip != null && clip.itemCount > 0) clip.getItemAt(0).coerceToText(a).toString() else ""
            val found = token.find(text)?.value
            if (found == null) a.toast("No token copied yet: copy BotFather's message first")
            else { d.dismiss(); start(found) }
        }
    }

    private fun start(token: String) {
        a.lifecycleScope.launch {
            try {
                val r = a.api.post("telegram_link", JSONObject().put("token", token).put("buttons", true).put("menu", true))
                wait(r.optString("bot"), r.optString("link"))
            } catch (e: CancellationException) { throw e } catch (e: Exception) { a.toast("Failed: ${e.message?.take(160)}") }
        }
    }

    private fun wait(bot: String, link: String) {
        // Only ever a page of Telegram.
        if (!link.startsWith("https://t.me/")) { a.toast("The router gave an odd link"); return }
        var over = false
        val d = MaterialAlertDialogBuilder(a).setTitle("One more tap").setMessage("Open @$bot and tap Start at the bottom. This closes by itself when it worked.")
            .setPositiveButton("Open my bot", null).setNegativeButton("Cancel", null).setCancelable(false).show()
        d.stay(AlertDialog.BUTTON_POSITIVE) { open(link) }
        d.stay(AlertDialog.BUTTON_NEGATIVE) { over = true; d.dismiss(); a.act { a.api.post("telegram_link", JSONObject().put("cancel", true), quiet = true) } }
        a.lifecycleScope.launch {
            var missed = 0
            while (!over) {
                try {
                    val r = a.api.post("telegram_link", JSONObject().put("check", true), quiet = true)
                    missed = 0
                    if (r.optBoolean("done")) {
                        over = true
                        d.dismiss()
                        a.act("Connected to ${r.optString("name").ifEmpty { "your chat" }}. Send /menu to your bot") { try { a.api.post("telegram_look", quiet = true) } catch (e: CancellationException) { throw e } catch (e: Exception) { /* only the picture */ } }
                    }
                } catch (e: CancellationException) { throw e } catch (e: Exception) {
                    // The phone may lose the router for a moment while Telegram is open.
                    if (!over && ++missed >= 5) { over = true; d.dismiss(); a.toast("Failed: ${e.message?.take(160)}") }
                }
                if (!over) delay(1500)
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
