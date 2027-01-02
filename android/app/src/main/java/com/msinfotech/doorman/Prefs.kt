package com.msinfotech.doorman

import android.content.Context
import androidx.appcompat.app.AppCompatDelegate
import org.json.JSONArray
import org.json.JSONObject

/** One router the app manages. */
/**
 * One router the app manages. [direct]: reach it over the phone's own network
 * (the Tailscale app, another VPN, or home WiFi) instead of the app's built-in
 * Tailscale. [paused]: only looked at while the app is open.
 */
data class Router(
    val id: String, val name: String, val url: String, val token: String, val direct: Boolean = false, val paused: Boolean = false,
)

/**
 * A typed router address, completed: "192.168.1.1" or "http://192.168.1.1/"
 * becomes "http://192.168.1.1:8099". Without the port the app would reach
 * LuCI, not Doorman. A port that was typed, and https (someone's own proxy),
 * stay as they are.
 */
fun routerAddress(typed: String): String {
    val s = typed.trim().trimEnd('/')
    if (s.isEmpty() || s.startsWith("https://", ignoreCase = true)) return s
    val rest = s.substringAfter("://")
    val host = rest.substringBefore('/')
    // An IPv6 address has colons of its own, inside [ ].
    return if (host.substringAfterLast(']').contains(':')) "http://$rest" else "http://$host:8099"
}

/**
 * App settings, kept in app-private storage. The app can manage several
 * routers; [routerUrl] and [token] always mean the router picked in the app
 * (the "current" one).
 */
class Prefs(context: Context) {
    private val p = context.getSharedPreferences("guard", Context.MODE_PRIVATE)

    init { migrate() }

    // --- Routers ---

    var routers: List<Router>
        get() {
            val arr = try { JSONArray(p.getString("routers", "[]")) } catch (e: Exception) { JSONArray() }
            return (0 until arr.length()).mapNotNull { i ->
                arr.optJSONObject(i)?.let {
                    Router(it.optString("id"), it.optString("name"), it.optString("url"), it.optString("token"), it.optBoolean("direct"), it.optBoolean("paused"))
                }
            }.filter { it.id.isNotEmpty() }
        }
        set(list) {
            val arr = JSONArray()
            list.forEach { arr.put(JSONObject().put("id", it.id).put("name", it.name).put("url", it.url).put("token", it.token).put("direct", it.direct).put("paused", it.paused)) }
            p.edit().putString("routers", arr.toString()).apply()
        }

    var currentId: String
        get() = p.getString("current", "") ?: ""
        set(v) = p.edit().putString("current", v).apply()

    val current: Router? get() = routers.let { all -> all.firstOrNull { it.id == currentId } ?: all.firstOrNull() }

    fun router(id: String?): Router? = if (id == null) current else routers.firstOrNull { it.id == id }

    /** Add or replace a router; returns it. */
    fun saveRouter(r: Router): Router {
        val list = routers.toMutableList()
        val i = list.indexOfFirst { it.id == r.id }
        if (i >= 0) list[i] = r else list.add(r)
        routers = list
        return r
    }

    fun newRouterId(): String = "r" + System.currentTimeMillis().toString(36)

    fun removeRouter(id: String) {
        routers = routers.filter { it.id != id }
        p.edit().remove("notified_$id").remove("ignored_$id").remove("last_event_$id").remove("auto_backup_$id").remove("backup_tried_$id").remove("netself_$id").apply()
        if (currentId == id) currentId = routers.firstOrNull()?.id ?: ""
    }

    /** The current router's address (kept for screens that edit one router). */
    var routerUrl: String
        get() = current?.url ?: DEFAULT_URL
        set(v) { updateCurrent { it.copy(url = v.trim().trimEnd('/')) } }

    var token: String
        get() = current?.token ?: ""
        set(v) { updateCurrent { it.copy(token = v.trim()) } }

    private fun updateCurrent(f: (Router) -> Router) {
        val cur = current ?: Router(newRouterId(), "Home", DEFAULT_URL, "").also { currentId = it.id }
        saveRouter(f(cur))
    }

    // --- Tailscale ---

    /** Tailscale auth key; only needed until the app has joined the tailnet once. */
    var authKey: String
        get() = p.getString("auth_key", "") ?: ""
        set(v) = p.edit().putString("auth_key", v.trim()).apply()

    /** App lock: off, app (whole app) or actions (only changes). See AppLock. */
    var lockMode: String
        get() = p.getString("lock_mode", AppLock.OFF) ?: AppLock.OFF
        set(v) = p.edit().putString("lock_mode", v).apply()

    /** The settings on Home's own row (Favourites), by their name in the search, in order. */
    var favourites: List<String>
        // "Light or dark" is what Theme was called before 4.3.0.
        get() = (p.getString("favourites", "") ?: "").split('\n').filter { it.isNotEmpty() }.map { if (it == "Light or dark") "Theme" else it }
        set(v) = p.edit().putString("favourites", v.joinToString("\n")).apply()

    /** Text size in the terminal, set by pinching. */
    var terminalTextSize: Float
        get() = p.getFloat("terminal_text_size", 13f)
        set(v) = p.edit().putFloat("terminal_text_size", v).apply()

    /** Offer Quick setup once, after the app set up a router. */
    var quickSetupPending: Boolean
        get() = p.getBoolean("quick_setup_pending", false)
        set(v) = p.edit().putBoolean("quick_setup_pending", v).apply()

    /** The "Help bring Doorman to Google Play" message was shown in this app version (its versionCode). */
    var playAskedVersion: Int
        get() = p.getInt("play_asked_version", 0)
        set(v) = p.edit().putInt("play_asked_version", v).apply()

    /** The "Enjoying Doorman?" card on Home was answered or closed: never again. */
    var supportCardDone: Boolean
        get() = p.getBoolean("support_card_done", false)
        set(v) = p.edit().putBoolean("support_card_done", v).apply()

    /** Send the router the package inside this app whenever the router's is older. */
    var routerFollowsApp: Boolean
        get() = p.getBoolean("router_follows_app", false)
        set(v) = p.edit().putBoolean("router_follows_app", v).apply()

    /** The last automatic router update tried ("router:version"), so a failing one isn't repeated. */
    var routerUpdateTried: String
        get() = p.getString("router_update_tried", "") ?: ""
        set(v) = p.edit().putString("router_update_tried", v).apply()

    var joined: Boolean
        get() = p.getBoolean("joined", false)
        set(v) = p.edit().putBoolean("joined", v).apply()

    // --- Alerts ---

    var alertsOn: Boolean
        get() = p.getBoolean("alerts_on", true)
        set(v) = p.edit().putBoolean("alerts_on", v).apply()

    /** Kinds of router alerts the user turned off. */
    var mutedKinds: Set<String>
        get() = p.getStringSet("muted_kinds", emptySet()) ?: emptySet()
        set(v) = p.edit().putStringSet("muted_kinds", v).apply()

    /** The rooms of the walk test, per router, as JSON. */
    fun walk(routerId: String): String = p.getString("walk_$routerId", "[]") ?: "[]"
    /** What a router's own map said last about itself, kept for NetOthers: its mode, then its addresses. */
    fun netSelf(routerId: String): String = p.getString("netself_$routerId", "") ?: ""
    fun setNetSelf(routerId: String, v: String) = p.edit().putString("netself_$routerId", v).apply()

    fun setWalk(routerId: String, v: String) = p.edit().putString("walk_$routerId", v).apply()

    /** The rooms the room radar knows, per router: name and signal, as JSON. */
    fun taught(routerId: String): String = p.getString("taught_$routerId", "{}") ?: "{}"
    fun setTaught(routerId: String, v: String) = p.edit().putString("taught_$routerId", v).apply()

    /** Where those rooms are on the house map, per router, as JSON. */
    fun walkMap(routerId: String): String = p.getString("walkmap_$routerId", "{}") ?: "{}"
    fun setWalkMap(routerId: String, v: String) = p.edit().putString("walkmap_$routerId", v).apply()

    /** The texts of the house sheet, per router, as JSON. */
    fun sheet(routerId: String): String = p.getString("sheet_$routerId", "{}") ?: "{}"
    fun setSheet(routerId: String, v: String) = p.edit().putString("sheet_$routerId", v).apply()

    /** Pending devices already alerted about, per router, so each alerts once. */
    fun notified(routerId: String): Set<String> = p.getStringSet("notified_$routerId", emptySet()) ?: emptySet()
    fun setNotified(routerId: String, v: Set<String>) = p.edit().putStringSet("notified_$routerId", v).apply()

    /** New devices the user doesn't want to be asked about again, per router. */
    fun ignored(routerId: String): Set<String> = p.getStringSet("ignored_$routerId", emptySet()) ?: emptySet()
    fun setIgnored(routerId: String, v: Set<String>) = p.edit().putStringSet("ignored_$routerId", v).apply()

    /** Live speed under the devices on the network map. */
    var mapSpeeds: Boolean
        get() = p.getBoolean("map_speeds", true)
        set(v) = p.edit().putBoolean("map_speeds", v).apply()

    /** Devices on the same port together on the network map. */
    var mapPorts: Boolean
        get() = p.getBoolean("map_ports", true)
        set(v) = p.edit().putBoolean("map_ports", v).apply()

    /** How the app looks: an AppCompatDelegate night mode (follow the phone, light or dark). */
    var nightMode: Int
        get() = p.getInt("night_mode", AppCompatDelegate.MODE_NIGHT_FOLLOW_SYSTEM)
        set(v) = p.edit().putInt("night_mode", v).apply()

    /** True black instead of dark blue-grey whenever the app is dark. */
    var pitchBlack: Boolean
        get() = p.getBoolean("pitch_black", false)
        set(v) = p.edit().putBoolean("pitch_black", v).apply()

    /** The app's colour: the name of one of Look.styles. */
    var lookStyle: String
        get() = p.getString("look_style", null) ?: "blue"
        set(v) = p.edit().putString("look_style", v).apply()


    /** Save this router's settings on the phone every week (AutoBackup). */
    fun autoBackup(routerId: String): Boolean = p.getBoolean("auto_backup_$routerId", false)
    fun setAutoBackup(routerId: String, on: Boolean) = p.edit().putBoolean("auto_backup_$routerId", on).apply()
    fun backupTried(routerId: String): Long = p.getLong("backup_tried_$routerId", 0)
    fun setBackupTried(routerId: String, t: Long) = p.edit().putLong("backup_tried_$routerId", t).apply()

    /** Last router event already shown as an alert, per router. */
    fun lastEvent(routerId: String): Long = p.getLong("last_event_$routerId", 0)
    fun setLastEvent(routerId: String, v: Long) = p.edit().putLong("last_event_$routerId", v).apply()

    val configured: Boolean get() = current.let { r ->
        r != null && r.token.isNotEmpty() && (r.direct || joined || authKey.isNotEmpty())
    }

    /** The routers watched in the background. */
    val watched: List<Router> get() = if (alertsOn) routers.filter { !it.paused } else emptyList()

    /** Whether any router uses the built-in Tailscale (so it must be running). */
    val anyBuiltIn: Boolean get() = routers.any { !it.direct }

    /** Version 2.1 and older kept one router in single fields. */
    private fun migrate() {
        if (p.contains("routers")) return
        val token = p.getString("token", "") ?: ""
        val e = p.edit()
        if (token.isNotEmpty()) {
            val id = "r1"
            val r = JSONObject().put("id", id).put("name", "Home")
                .put("url", p.getString("router_url", DEFAULT_URL)).put("token", token)
            e.putString("routers", JSONArray().put(r).toString()).putString("current", id)
            e.putStringSet("notified_$id", p.getStringSet("notified", emptySet()))
            e.putLong("last_event_$id", p.getLong("last_event", 0))
        } else {
            e.putString("routers", "[]")
        }
        e.remove("token").remove("router_url").remove("notified").remove("last_event").apply()
    }

    companion object {
        const val DEFAULT_URL = "http://192.168.1.1:8099"
    }
}
