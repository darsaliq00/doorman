package com.msinfotech.doorman

import android.content.Context
import android.widget.LinearLayout
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject

/**
 * The same WiFi on every router at home (router: wificopy.uc). The app reads
 * the names and passwords from the main router and hands them to the access
 * points picked here, again after every change. An access point that is
 * switched off gets them the next time the app opens the WiFi page.
 */
object WifiCopy {
    const val TITLE = "Copy WiFi to access points"

    private fun store(c: Context) = c.getSharedPreferences("wifi_copy", Context.MODE_PRIVATE)

    /** The routers that follow the WiFi of [main]. Ones that were removed from the app don't count. */
    fun followers(c: Context, main: String): List<Router> {
        val ids = store(c).getStringSet(main, emptySet()).orEmpty()
        return Prefs(c).routers.filter { it.id in ids && it.id != main }
    }

    fun setFollowers(c: Context, main: String, ids: Set<String>) {
        val all = store(c)
        val e = all.edit()
        // One WiFi each: a router follows one main router, and a main router follows nobody.
        all.all.keys.filter { it != main }.forEach { k -> e.putStringSet(k, all.getStringSet(k, emptySet()).orEmpty() - ids) }
        ids.forEach { e.remove(it) }
        e.putStringSet(main, ids).apply()
    }

    /** What happened on one access point, in a line of its own. */
    class Result(val router: Router, val error: String?, val skipped: List<String>)

    /**
     * Hand the main router's WiFi to one access point and wait until it is up there.
     * [quiet]: catching up on a change that was allowed before, so the app lock isn't asked again.
     */
    suspend fun copy(c: Context, profile: JSONObject, from: String, to: Router, quiet: Boolean = false): Result {
        val api = Api(c, to.id)
        try {
            val r = api.post("wifi_adopt", JSONObject().put("networks", profile.optJSONArray("networks") ?: JSONArray())
                .put("people", profile.opt("people") ?: JSONObject.NULL).put("stamp", profile.optString("stamp")).put("from", from), quiet)
            val skipped = r.optJSONArray("skipped")?.objects().orEmpty().map { "${band(it.optString("band"))}: ${it.optString("why")}" }
            if (r.optBoolean("checking")) {
                // The access point looks by itself whether its WiFi came back, for up to 45 seconds.
                for (i in 0 until 25) {
                    delay(2500)
                    val s = try { api.get("wifi").optJSONObject("copied")?.optString("state") } catch (e: Exception) { null }
                    if (s == "ok") return Result(to, null, skipped)
                    if (s == "failed") return Result(to, "its WiFi didn't come back, so it kept the old names and passwords", skipped)
                }
                return Result(to, "it didn't say whether it worked: open this page again in a minute", skipped)
            }
            return Result(to, null, skipped)
        } catch (e: kotlinx.coroutines.CancellationException) { throw e
        } catch (e: Exception) {
            val why = e.message.orEmpty()
            return Result(to, if (why.contains("unknown action")) "its Doorman is older than 4.8.0: update it first" else why.ifEmpty { "no answer" }, emptyList())
        }
    }

    /** After a change of the WiFi on the router shown now: copy it to its access points. Says how it went. */
    suspend fun after(a: MainActivity) {
        val main = Prefs(a).current ?: return
        val to = followers(a, main.id)
        if (to.isEmpty()) return
        val profile = Api(a, main.id).get("wifi_profile")
        if (profile.has("error")) return
        a.runOnUiThread { a.toast("Copying the WiFi to " + to.joinToString(", ") { it.name } + "…") }
        val bad = to.map { copy(a, profile, main.name, it) }.filter { it.error != null }
        a.runOnUiThread {
            if (bad.isEmpty()) a.toast("Copied to " + to.joinToString(", ") { it.name })
            else a.info("Not copied everywhere", bad.joinToString("\n\n") { "${it.router.name}: ${it.error}" } + "\n\nTry again in WiFi → $TITLE.")
        }
    }

    fun band(b: String) = when (b) { "2g" -> "2.4 GHz"; "5g" -> "5 GHz"; "6g" -> "6 GHz"; else -> b }
}

/** WiFi → Copy WiFi to access points: which routers follow this one, and whether they are up to date. */
class WifiCopyPage(a: MainActivity) : SubPage(a) {
    override val title = WifiCopy.TITLE
    private val main = Prefs(a).current
    private var profile: JSONObject? = null
    /** For each access point its "copied", or why it can't be asked. */
    private var states: Map<String, Pair<JSONObject?, String?>> = emptyMap()

    override suspend fun load() {
        val m = main ?: return
        profile = Api(a, m.id).get("wifi_profile")
        if (profile?.has("error") == true) return
        states = WifiCopy.followers(a, m.id).associate { r ->
            r.id to try {
                val w = Api(a, r.id).get("wifi")
                if (w.has("stamp")) w.optJSONObject("copied") to null
                else null to (if (w.has("copied")) "You may not change the WiFi there" else "Needs Doorman 4.8.0 there: update that router")
            } catch (e: kotlinx.coroutines.CancellationException) { throw e
            } catch (e: Exception) { null to "Can't be reached now" }
        }
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val m = main ?: return
        val p = profile ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (p.has("error")) { root.card { row("Update the router first", NEEDS_480) }; return }
        val nets = p.optJSONArray("networks")?.objects().orEmpty()
        val people = p.optJSONArray("people")?.length() ?: 0
        root.card {
            note("Your access points get the same WiFi names and passwords as ${m.name}, now and after every change you make here. Phones then move between them by themselves. Guest WiFi isn't copied.")
                .setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(12))
            nets.forEach { row(it.optString("ssid"), WifiCopy.band(it.optString("band")), icon = R.drawable.ic_wifi) }
            if (people > 0) row("Passwords per person", "$people, copied too", icon = R.drawable.ic_m_group)
        }
        val others = Prefs(a).routers.filter { it.id != m.id }
        if (others.isEmpty()) {
            root.card { row("No other router in this app", "Install Doorman on your access point and add it with its QR code. Then pick it here.") }
            root.buttons("Add a router" to { a.startActivity(android.content.Intent(a, SetupActivity::class.java).putExtra(SetupActivity.ADD, true)) })
            return
        }
        val on = WifiCopy.followers(a, m.id)
        root.sectionTitle("Access points")
        root.card {
            others.forEach { r ->
                val follows = on.any { it.id == r.id }
                switchRow(r.name, if (follows) state(r, p) else "Has its own WiFi names and passwords", follows) { want ->
                    if (want) ask(m, r, on) else {
                        WifiCopy.setFollowers(a, m.id, on.map { it.id }.toSet() - r.id)
                        a.toast("${r.name} keeps its WiFi, but no longer follows changes")
                        a.refresh()
                    }
                }
            }
        }
        if (on.isNotEmpty()) root.buttons("Copy now" to { run(m, on) })
        root.card { note("This phone does the copying. If an access point is off at the time, it gets the change the next time you open the WiFi page here.").setPadding(a.dp(18), a.dp(12), a.dp(18), a.dp(12)) }
    }

    private fun state(r: Router, p: JSONObject): String {
        val (c, why) = states[r.id] ?: return "Checking…"
        return when {
            why != null -> why
            c == null -> "Not copied yet"
            c.optString("state") == "checking" -> "Its WiFi is restarting…"
            c.optString("state") == "failed" -> "The last copy didn't work and was undone"
            c.optBoolean("changed") -> "Someone changed the WiFi there since"
            c.optString("stamp") != p.optString("stamp") -> "Has older settings"
            else -> "Up to date, copied ${ago(c.optLong("at"))}" + c.optJSONArray("skipped")?.objects().orEmpty()
                .joinToString("") { "\nNot copied for ${WifiCopy.band(it.optString("band"))}: ${it.optString("why")}" }
        }
    }

    private fun ask(m: Router, r: Router, on: List<Router>) {
        a.confirm("Copy the WiFi to ${r.name}?", "${r.name} gets the names and passwords of ${m.name}, and its own are gone. Its WiFi restarts for a few seconds, " +
            "and devices that only know its old WiFi have to join again. It undoes this by itself if its WiFi doesn't come back.\n\n" +
            "Don't do this if ${r.name} gets its internet over WiFi from another router with a different name.", "Copy") {
            WifiCopy.setFollowers(a, m.id, on.map { it.id }.toSet() + r.id)
            run(m, listOf(r))
        }
        a.redraw()      // the switch follows once it's done
    }

    private fun run(m: Router, to: List<Router>) = a.act {
        a.toast("Copying… (up to a minute)")
        val p = Api(a, m.id).get("wifi_profile")
        val all = to.map { WifiCopy.copy(a, p, m.name, it) }
        val bad = all.filter { it.error != null }; val part = all.filter { it.error == null && it.skipped.isNotEmpty() }
        if (bad.isEmpty() && part.isEmpty()) a.toast("Copied")
        else a.info(if (bad.isEmpty()) "Copied, with a note" else "Not copied everywhere",
            (bad.map { "${it.router.name}: ${it.error}" } + part.map { "${it.router.name}: ${it.skipped.joinToString("; ")}" }).joinToString("\n\n"))
    }
}
