package com.msinfotech.doorman

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import tsbridge.Tsbridge
import java.net.URLEncoder

/**
 * Internet speed limit in kbit/s; 0 = no limit that way. [on] false: kept, but not used.
 * [until]: when it ends by itself, or 0. [schedule]: it only counts between these times.
 * [active]: it counts right now.
 */
data class SpeedCap(val down: Long, val up: Long, val on: Boolean, val until: Long = 0,
    val schedule: Schedule? = null, val active: Boolean = on) {
    companion object {
        fun of(o: JSONObject?): SpeedCap? = o?.let {
            val on = it.optBoolean("on", true)
            SpeedCap(it.optLong("down"), it.optLong("up"), on, it.optLong("until"), Family.schedule(it.optJSONObject("schedule")), it.optBoolean("active", on))
        }
    }
}

data class Schedule(val from: String, val to: String, val days: String)

data class Device(
    val mac: String,
    val name: String,
    val hostname: String,
    val state: String,
    val ip: String,
    val online: Boolean,
    val lastSeen: Long,
    val firstSeen: Long,
    val paused: Boolean = false,
    val pausedNow: Boolean = false,
    val schedule: Schedule? = null,
    val limitMb: Long = 0,
    val limitAction: String = "alert",
    val dayMb: Long = 0,
    val dayAction: String = "alert",
    /** The VPN profile its internet goes through, or null for the normal internet. */
    val vpn: String? = null,
    val vpnName: String? = null,
    val profile: String? = null,
    val profileName: String? = null,
    /** Until when it has internet although paused, or 0. */
    val bonusUntil: Long = 0,
    /** Approved until then only, or 0 for good. */
    val allowUntil: Long = 0,
    /** Internet only, kept away from the other devices; null when the router's Doorman is older than 4.11.0. */
    val only: Boolean? = null,
    /** Its own blocked sites; null when the router's Doorman is older than 4.1.0. */
    val blocks: JSONObject? = null,
    /** Its speed limit, or null for none. */
    val speed: SpeedCap? = null,
    /** The router's Doorman can limit speed (4.3.0 or newer). */
    val canLimitSpeed: Boolean = false,
    /** Tell when it comes home or leaves; null when the router's Doorman is older than 4.3.0. */
    val presence: Boolean? = null,
    /** The device a new one probably was before it changed its MAC. */
    val sameAs: String? = null,
    /** The router can move a device to its new MAC (4.4.0 or newer). */
    val canMove: Boolean = false,
    /** The timeline is on; null when the router's Doorman is older than 4.5.0. */
    val timeline: Boolean? = null,
    /** What a person said it is (DeviceTypes), or null to work it out. */
    val kind: String? = null,
    /** What it told the router about itself, or null. */
    val hints: JSONObject? = null,
    /** The router can keep what kind of device it is (4.6.0 or newer). */
    val canKind: Boolean = false,
    /** What it calls itself on the network (router: said.uc): name, model, maker, kind; or null. */
    val said: JSONObject? = null,
) {
    val label: String get() = name.ifEmpty { hostname.ifEmpty { "Unnamed device" } }
}

data class Snapshot(val enforce: Boolean, val seq: Long, val devices: List<Device>,
    /** The router offloads connections, which then skip the speed limits. */
    val offloading: Boolean = false,
    /** Minutes until a device counts as gone; null when the router's Doorman is older than 4.8.5. */
    val presenceAfter: Int? = null,
    /** False: devices on the same WiFi still reach those with internet only (OnlyNet). */
    val onlyReady: Boolean = true) {
    /** Devices held back until someone approves them. With protection off nothing is held back. */
    val waiting: List<Device> get() = if (enforce) devices.filter { it.state == "pending" } else emptyList()
}

data class Rate(val down: Long, val up: Long)

/** The question may have reached the router, but no answer came back: its WiFi restarted, for example. */
class NoAnswer(message: String, cause: Throwable? = null) : IllegalStateException(message, cause)

/**
 * Talks to the router's Doorman agent over the built-in tailnet.
 * Reads are GET, changes are POST with a JSON body. Changes that could cut
 * the router off come back with "confirm_within"; [change] confirms them
 * once the router still answers, otherwise the router undoes them itself.
 */
class Api(private val context: Context, private val routerId: String? = null) {
    /** The router this talks to: the one given, or the one picked in the app. */
    // Read on every request, so edited settings (address, token, direct) apply at once.
    private val router: Router? get() = Prefs(context).router(routerId)

    private fun token() = router?.token ?: ""

    /** Reached over the phone's own network, not the built-in Tailscale. */
    val direct: Boolean get() = router?.direct == true

    suspend fun get(action: String, query: String = ""): JSONObject {
        val body = send("GET", url(action, query), null)
        return parse(body)
    }

    /** [quiet]: from the background, for what shows and changes nothing (AutoBackup), so the app lock isn't asked. */
    suspend fun post(action: String, body: JSONObject = JSONObject(), quiet: Boolean = false): JSONObject {
        if (!quiet) AppLock.check(context, action)
        val out = send("POST", url(action, ""), body.toString())
        val o = parse(out)
        if (o.has("error")) throw IllegalStateException(o.getString("error"))
        return o
    }

    /**
     * A settings change with automatic undo: confirm it once the router still
     * answers. Tries for as long as the router waits: when WiFi restarts, a
     * phone can take a minute to get back on it.
     */
    suspend fun change(action: String, body: JSONObject): JSONObject {
        val asked = android.os.SystemClock.elapsedRealtime()
        val r = try { post(action, body) } catch (e: NoAnswer) { return recover(action, body, asked, e) }
        if (r.has("confirm_within")) {
            val window = r.optLong("confirm_within", 90) * 1000
            val start = android.os.SystemClock.elapsedRealtime()
            fun gone() = android.os.SystemClock.elapsedRealtime() - start
            delay(4000)
            var lastError: Exception? = null
            do {
                try {
                    get("info")
                    val done = post("confirm")
                    // Too late: the router has put the old settings back.
                    if (done.optBoolean("nothing") && gone() > window) break
                    return r
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    lastError = e
                    delay(4000)
                }
            } while (gone() < window)
            if (lastError == null) throw IllegalStateException("The phone was away too long, so the router put the old settings back. Try again.")
            throw IllegalStateException("Router stopped answering; it will undo the change by itself. (${lastError?.message})")
        }
        return r
    }

    /**
     * The WiFi went down before the answer to a change arrived. The router
     * has made the change all the same and waits for a yes, so give it as
     * soon as the router can be reached again.
     */
    private suspend fun recover(action: String, body: JSONObject, asked: Long, why: NoAnswer): JSONObject {
        while (android.os.SystemClock.elapsedRealtime() - asked < 100_000) {
            delay(3000)
            try {
                val made = JSONObject().put("ok", true).put("backup", body.optJSONObject("set")?.optBoolean("backup") == true)
                if (!get("info").isNull("pending_change")) {
                    if (!post("confirm").optBoolean("nothing")) return made
                } else if (action == "failover_set" && body.optJSONObject("set")?.optBoolean("on") == false) {
                    if (!get("failover").optBoolean("on")) return made
                    throw why
                } else if (action != "uplink_set") throw why
                // The router confirms these by itself when they work.
                val u = get("uplink")
                val on = body.optBoolean("on")
                if (u.optBoolean("on") == on && (!on || u.optString("ssid") == body.optJSONObject("set")?.optString("ssid"))) return made
                throw why
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e === why) throw e
            }
        }
        throw why
    }

    /** The router's JSON answer; an HTML error page (e.g. a timeout) becomes a readable message. */
    private fun parse(text: String): JSONObject {
        try { return JSONObject(text) } catch (e: org.json.JSONException) {}
        val t = text.trim()
        if (t.contains("Bad Gateway") || t.contains("Gateway Timeout") || t.contains("timed out"))
            throw IllegalStateException("The router gave no answer: it either took longer than 60 s or Doorman hit an error there. " +
                "Check again in a minute; if it keeps happening, use Router → Diagnostics → Send diagnostics.")
        notDoorman(t)?.let { throw IllegalStateException(it) }
        val plain = t.replace(Regex("<[^>]*>"), " ").replace(Regex("\\s+"), " ").trim()
        throw IllegalStateException("The router sent an unexpected answer: " + plain.take(100))
    }

    /** "Not Found" comes from another web server at that address, usually LuCI: the port is wrong or missing. */
    private fun notDoorman(answer: String): String? =
        if (!answer.contains("Not Found", ignoreCase = true)) null
        else "Something answered at ${router?.url}, but it isn't Doorman. Check the router address: " +
            "Doorman uses port 8099, for example http://192.168.1.1:8099."

    private suspend fun send(method: String, url: String, body: String?): String {
        if (!direct) {
            Tailnet.ensureUp(context)
            return withContext(Dispatchers.IO) {
                try {
                    if (body == null) Tsbridge.request(method, url, token())
                    else Tsbridge.requestBody(method, url, token(), body)
                } catch (e: Exception) {
                    // What the router refuses comes as 400 {"error": "why"}: keep only the why.
                    val why = try { JSONObject(e.message.orEmpty().substringAfter(' ')).optString("error") } catch (x: org.json.JSONException) { "" }
                    // A router older than the app: the pages look for this answer and say "update the router".
                    if (body == null && why == "unknown action") return@withContext JSONObject().put("error", why).toString()
                    throw if (why.isNotEmpty()) IllegalStateException(why) else e.message.orEmpty().takeIf { it.startsWith("404") }?.let(::notDoorman)?.let { IllegalStateException(it) }
                        // "502 …" is an answer; without one, it may have been lost on the way back.
                        ?: if (Regex("^[0-9]{3} |not started|dial ").containsMatchIn(e.message.orEmpty())) e else NoAnswer(e.message.orEmpty(), e)
                }
            }
        }
        // Direct: plain HTTP over whatever network the phone has (its own
        // Tailscale or VPN app, or home WiFi). Long-poll "wait" needs ~30 s.
        return withContext(Dispatchers.IO) {
            val u = java.net.URL(url)
            val c = (Lan.networkFor(context, u.host)?.openConnection(u) ?: u.openConnection()) as java.net.HttpURLConnection
            try {
                c.requestMethod = method
                c.connectTimeout = 10_000
                c.readTimeout = 60_000
                c.setRequestProperty("Authorization", "Bearer " + token())
                if (body != null) {
                    c.doOutput = true
                    c.setRequestProperty("Content-Type", "application/json")
                    c.outputStream.use { it.write(body.toByteArray()) }
                }
                val code = c.responseCode
                val stream = if (code >= 400) c.errorStream else c.inputStream
                val text = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
                if (text.isBlank()) throw IllegalStateException("router answered HTTP $code")
                text
            } catch (e: java.io.IOException) {
                val text = "can't reach the router at ${router?.url}. Is your Tailscale/VPN on? (${e.message})"
                // Never got there: nothing was changed.
                val never = e is java.net.ConnectException || e is java.net.NoRouteToHostException || e is java.net.UnknownHostException ||
                    e is java.net.SocketTimeoutException && e.message.orEmpty().contains("connect")
                throw if (never) IllegalStateException(text) else NoAnswer(text, e)
            } finally {
                c.disconnect()
            }
        }
    }

    private fun url(action: String, query: String) =
        "${router?.url ?: Prefs.DEFAULT_URL}/cgi-bin/api?a=$action" + if (query.isNotEmpty()) "&$query" else ""

    // --- Devices ---

    suspend fun list(): Snapshot {
        val o = get("list")
        val arr = o.getJSONArray("devices")
        val devices = (0 until arr.length()).map { i ->
            val d = arr.getJSONObject(i)
            val s = d.optJSONObject("schedule")
            Device(
                mac = d.getString("mac"),
                name = d.optString("name"),
                hostname = d.optString("hostname"),
                state = d.optString("state", "pending"),
                ip = d.optString("ip"),
                online = d.optBoolean("online"),
                lastSeen = d.optLong("last_seen"),
                firstSeen = d.optLong("first_seen"),
                paused = d.optBoolean("paused"),
                pausedNow = d.optBoolean("paused_now"),
                schedule = s?.let { Schedule(it.optString("from"), it.optString("to"), it.optString("days", "1234567")) },
                limitMb = d.optJSONObject("limit")?.optLong("mb") ?: 0,
                limitAction = d.optJSONObject("limit")?.optString("action", "alert") ?: "alert",
                dayMb = d.optJSONObject("day_limit")?.optLong("mb") ?: 0,
                dayAction = d.optJSONObject("day_limit")?.optString("action", "alert") ?: "alert",
                vpn = if (d.isNull("vpn")) null else d.optString("vpn"),
                vpnName = if (d.isNull("vpn_name")) null else d.optString("vpn_name"),
                profile = if (d.isNull("profile")) null else d.optString("profile"),
                profileName = if (d.isNull("profile_name")) null else d.optString("profile_name"),
                bonusUntil = d.optLong("bonus_until"),
                allowUntil = d.optLong("allow_until"),
                only = if (d.has("only")) d.optBoolean("only") else null,
                blocks = d.optJSONObject("blocks"),
                speed = SpeedCap.of(d.optJSONObject("speed")),
                canLimitSpeed = d.has("speed"),
                presence = if (d.has("presence")) d.optBoolean("presence") else null,
                sameAs = if (d.isNull("same_as")) null else d.optString("same_as"),
                canMove = d.has("same_as"),
                kind = if (d.isNull("kind")) null else d.optString("kind"),
                hints = d.optJSONObject("hints"),
                canKind = d.has("kind"),
                said = d.optJSONObject("said"),
                timeline = if (d.has("timeline")) d.optBoolean("timeline") else null,
            )
        }
        return Snapshot(o.optBoolean("enforce"), o.optLong("seq"), devices, o.optBoolean("offloading"),
            if (o.has("presence_after")) o.optInt("presence_after") else null, o.optBoolean("only_ready", true))
    }

    suspend fun speed(): Map<String, Rate> {
        val bps = get("speed").optJSONObject("bps") ?: return emptyMap()
        return bps.keys().asSequence().associateWith { k ->
            val r = bps.getJSONObject(k)
            Rate(r.optLong("down"), r.optLong("up"))
        }.also { SpeedLog.add(router?.id, it) }
    }

    suspend fun usage(): Map<String, Rate> {
        val b = get("usage").optJSONObject("bytes") ?: return emptyMap()
        return b.keys().asSequence().associateWith { k ->
            val r = b.getJSONObject(k)
            Rate(r.optLong("down"), r.optLong("up"))
        }
    }

    suspend fun waitFor(since: Long): Long = get("wait", "since=$since").optLong("seq")
    suspend fun events(since: Long): JSONObject = get("events", "since=$since")

    suspend fun approve(mac: String) = post("approve", JSONObject().put("mac", mac))
    suspend fun block(mac: String) = post("block", JSONObject().put("mac", mac))
    suspend fun forget(mac: String) = post("forget", JSONObject().put("mac", mac))
    suspend fun rename(mac: String, name: String) = post("rename", JSONObject().put("mac", mac).put("name", name))
    suspend fun setPaused(mac: String, on: Boolean) = post("device_set", JSONObject().put("mac", mac).put("paused", on))
    suspend fun setSchedule(mac: String, s: Schedule?) = post("device_set", JSONObject().put("mac", mac).put("schedule",
        s?.let { JSONObject().put("from", it.from).put("to", it.to).put("days", it.days) } ?: JSONObject.NULL))
    suspend fun wake(mac: String) = post("wake", JSONObject().put("mac", mac))
    suspend fun setEnforce(on: Boolean) { post("enforce", JSONObject().put("on", on)) }

    fun enc(s: String): String = URLEncoder.encode(s, "UTF-8")
}

fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }

fun formatBits(bps: Long): String = when {
    bps >= 1_000_000 -> "%.1f Mbps".format(bps / 1_000_000.0)
    bps >= 1_000 -> "%.0f kbps".format(bps / 1_000.0)
    else -> "$bps bps"
}

fun formatBytes(b: Long): String = when {
    b >= 1L shl 30 -> "%.1f GB".format(b / (1L shl 30).toDouble())
    b >= 1L shl 20 -> "%.0f MB".format(b / (1L shl 20).toDouble())
    b >= 1L shl 10 -> "%.0f KB".format(b / 1024.0)
    else -> "$b B"
}

/** "just now", "5 minutes ago", for a time in seconds. The router's clock may be a little ahead of the phone's. */
fun ago(time: Long): String =
    if (System.currentTimeMillis() / 1000 - time in -60..59) "just now" else android.text.format.DateUtils.getRelativeTimeSpanString(time * 1000).toString()

fun formatDuration(seconds: Long): String {
    val d = seconds / 86400; val h = seconds % 86400 / 3600; val m = seconds % 3600 / 60
    return when {
        d > 0 -> "${d}d ${h}h"
        h > 0 -> "${h}h ${m}m"
        else -> "${m}m"
    }
}
