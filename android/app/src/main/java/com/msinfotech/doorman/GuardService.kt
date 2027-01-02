package com.msinfotech.doorman

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Keeps the built-in Tailscale connection open and long-polls every router
 * for events (like TR-069 "Inform"): new devices waiting for approval,
 * internet down/up, the ISP dropping packets, router alerts. Each event
 * alerts once; kinds the user muted are skipped.
 */
class GuardService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val loops = mutableMapOf<String, Job>()
    private val status = mutableMapOf<String, String>()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Notify.channels(this)
        // One watcher per router; stop those of removed and paused ones.
        val ids = Prefs(this).watched.map { it.id }.toSet()
        loops.keys.filter { it !in ids }.forEach { loops.remove(it)?.cancel(); status.remove(it) }
        ServiceCompat.startForeground(
            this, Notify.SERVICE_ID, Notify.service(this, line().ifEmpty { "Connecting to your router…" }),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        )
        if (ids.isEmpty()) {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        ids.filter { loops[it]?.isActive != true }.forEach { id -> loops[id] = scope.launch { watch(id) } }
        return START_STICKY
    }

    private suspend fun watch(routerId: String) {
        val api = Api(this, routerId)
        val prefs = Prefs(this)
        var seq = -1L
        var backoff = 5_000L
        var failures = 0
        var failingSince = 0L
        var text = "Watching your network"
        while (scope.isActive) {
            try {
                if (seq < 0 || api.waitFor(seq) != seq) {
                    val snap = api.list()
                    seq = snap.seq
                    Widgets.changed(this, routerId)
                    alertNewDevices(routerId, api, snap, prefs)
                    alertEvents(routerId, api, prefs)
                    val waiting = prefs.ignored(routerId).let { no -> snap.waiting.count { it.mac !in no } }
                    text = if (waiting > 0) "$waiting device(s) waiting for approval" else "Watching your network"
                    update(routerId, text)
                } else if (failures > 0) {
                    update(routerId, text)        // back to normal after a short drop
                }
                failures = 0
                backoff = 5_000L
                AutoBackup.ifDue(this, routerId)
            } catch (e: CancellationException) {
                throw e          // paused or removed: say nothing more about it
            } catch (e: Exception) {
                // Phones drop the connection now and then (sleep, WiFi to mobile
                // data, Tailscale reconnecting). Only say so when it lasts.
                if (failures++ == 0) failingSince = System.currentTimeMillis()
                if (failures >= 3 && System.currentTimeMillis() - failingSince >= 60_000L)
                    update(routerId, "Can't reach router, retrying…")
                delay(backoff)
                backoff = (backoff * 2).coerceAtMost(120_000L)
            }
        }
    }

    private fun routerName(id: String) = Prefs(this).router(id)?.name ?: "Router"

    /** With several routers, alerts say which one they are about. */
    private fun prefix(id: String) = if (Prefs(this).routers.size > 1) "${routerName(id)}: " else ""

    private suspend fun alertNewDevices(routerId: String, api: Api, snap: Snapshot, prefs: Prefs) {
        val pending = snap.devices.filter { it.state == "pending" }.map { it.mac }.toSet()
        val waiting = snap.waiting
        val done = prefs.notified(routerId)
        val allowed = waiting.any { it.mac !in done } && can(api, "devices")
        waiting.filter { it.mac !in done }.forEach { Notify.newDevice(this, routerId, prefix(routerId), it, allowed, snap.devices.firstOrNull { o -> o.mac == it.sameAs }) }
        // With protection off, devices that join count as told about: turning it on doesn't bring an alert for each.
        prefs.setNotified(routerId, pending)
        prefs.ignored(routerId).let { if (!pending.containsAll(it)) prefs.setIgnored(routerId, it intersect pending) }
        val held = waiting.map { it.mac }.toSet()
        done.filter { it !in held }.forEach { Notify.cancel(this, routerId, it) }
    }

    /** Router events other than new devices, each shown once. */
    private suspend fun alertEvents(routerId: String, api: Api, prefs: Prefs) {
        val since = prefs.lastEvent(routerId)
        val res = api.events(since)
        val events = res.optJSONArray("events")?.objects().orEmpty()
        if (since == 0L) {           // first run: don't replay old history
            prefs.setLastEvent(routerId, events.maxOfOrNull { it.optLong("seq") } ?: res.optLong("seq"))
            return
        }
        val muted = prefs.mutedKinds
        val pre = prefix(routerId)
        for (e in events) {
            val kind = e.optString("kind")
            if (muteKey(kind) in muted) continue
            val d = e.optJSONObject("data") ?: JSONObject()
            val (title, text) = describe(kind, d) ?: continue
            if (kind == "time_request") {
                // An old request is no use: the router forgets it after an hour.
                if (System.currentTimeMillis() / 1000 - e.optLong("time") < 3600)
                    Notify.moreTime(this, routerId, "$pre$title", text, d.optString("mac"), can(api, "limits"))
                continue
            }
            // One alert per device for who came or left; other kinds replace their last one.
            Notify.event(this, "$pre$title", text, if (muteKey(kind) == "presence") "$routerId/presence/${d.optString("mac")}" else if (d.has("profile")) "$routerId/$kind/${d.optString("id")}/${d.optString("app")}" else "$routerId/$kind")
        }
        if (events.isNotEmpty()) prefs.setLastEvent(routerId, events.maxOf { it.optLong("seq") })
    }

    /** For the buttons of an alert. Unknown counts as yes: the router checks again. */
    private suspend fun can(api: Api, permission: String) = try { Rights.ask(api).can(permission) } catch (e: Exception) { true }

    private fun update(routerId: String, text: String) {
        status[routerId] = text
        val nm = getSystemService(android.app.NotificationManager::class.java)
        nm.notify(Notify.SERVICE_ID, Notify.service(this, line()))
    }

    /** What the standing notification says, or "" before any router answered. */
    private fun line(): String {
        val all = Prefs(this).routers.filter { it.id in status }
        return if (all.size == 1 && status.size == 1) status[all[0].id].orEmpty() else all.joinToString(" · ") { "${it.name}: ${status[it.id]}" }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        /** Router alerts the user can turn off, with their titles. */
        val KINDS = linkedMapOf(
            "wan_down" to "Internet down / back",
            "failover" to "Switched to backup internet / back",
            "isp_loss" to "ISP dropping packets",
            "unexpected_reboot" to "Power cuts and unexpected restarts",
            "time_request" to "A child asks for more time",
            "time_used" to "A child's time is used up",
            "new_app" to "A child uses a new app",
            "night_use" to "A child is online late",
            "vpn_likely" to "A child may be going around the rules",
            "presence" to "A device came home or left",
            "weekly_report" to "Weekly report on Sundays",
            "guest_password" to "New guest WiFi password",
            "ddns" to "Dynamic DNS changed",
            "temp_high" to "Router running hot",
            "wan_ip" to "Internet address changed",
            "login" to "New SSH or LuCI login",
            "flash_low" to "Router storage almost full",
            "firmware_available" to "Firmware update available",
            "reverted" to "Settings change undone",
            "guest_off" to "Guest WiFi timer ended",
            "data_80" to "Device used 80% of its data",
            "data_limit" to "Device reached its data limit",
            "data_day_80" to "Device used 80% of its daily data",
            "data_day_limit" to "Device reached its daily data limit",
            "port_slow" to "A cable or port got slow",
            "port_errors" to "Cable errors",
            "port_drops" to "A port keeps losing its link",
            "port_loop" to "Loop on the switch",
            "dns_plain" to "Encrypted DNS stopped / works again",
            "odd_upload" to "A camera or smart device uploads far more than usual",
            "second_dhcp" to "A second router hands out addresses",
            "port_closed" to "A port that was open for a while closed",
            "download" to "A download to the USB drive is done or failed",
            "visitor" to "A visitor with a card came",
            "channel_moved" to "WiFi moved to a quieter channel at night",
            "schedule" to "Scheduled action ran",
            "selfcheck" to "Problem found after an update",
        )

        /** Title and text for an event, or null when it isn't an alert. */
        fun describe(kind: String, d: JSONObject): Pair<String, String>? = when (kind) {
            "wan_down" -> "Internet is down" to "Your router lost its internet connection."
            "wan_up" -> "Internet is back" to "Your router is online again."
            "failover" -> "Using the backup internet" to "The main connection has no internet, so the router switched over."
            "failback" -> "Back on the main internet" to "The main connection works again."
            "isp_loss" -> "Your ISP is dropping packets" to
                "${maxOf(d.optInt("isp_lost"), d.optInt("net_lost"))} of 60 pings lost in the last minute. Games and calls may stutter."
            "isp_ok" -> "Connection back to normal" to "No more packet loss to your ISP."
            "selfcheck" -> {
                val fixed = d.optJSONArray("fixed")?.let { a -> (0 until a.length()).map { a.getString(it) } }.orEmpty()
                val failed = d.optJSONArray("failed")?.let { a -> (0 until a.length()).map { a.getString(it) } }.orEmpty()
                (if (failed.isEmpty()) "Router fixed a problem after the update" else "Problem after the update") to
                    (fixed.map { "Fixed: $it." } + failed.map { "Still wrong: $it. Send diagnostics from Router → Diagnostics." }).joinToString(" ")
            }
            "temp_over" -> "${who(d)} waits again" to "Its time was over. It has no internet until you approve it."
            "reverted" -> "Settings change undone" to "The router undid a change because the app couldn't confirm it."
            "guest_off" -> "Guest WiFi turned off" to "Its timer ran out."
            "unexpected_reboot" -> if (d.optLong("off") > 0)
                "Router was off for about ${OutagesPage.length(d.optLong("off"))}" to
                    "${OutagesPage.span(d.optLong("from"), d.optLong("to"))}. Probably a power cut, or someone pulled the plug."
                else "Router restarted unexpectedly" to "It started again without being told to: a short power cut, or it crashed."
            "time_request" -> "${who(d)} asks for more time" to "${Family.minutes(d.optInt("minutes"))} more internet."
            "time_used" -> "${d.optString("profile")}'s time is used up" to "${ScreenTime.text(d.optInt("minutes"))} of internet today. Paused until midnight, unless you give extra time."
            "app_used" -> "${d.optString("profile")}: no more ${d.optString("app")} today" to "${ScreenTime.text(d.optInt("minutes"))} are used up. Blocked until midnight, unless you give extra time."
            "new_app" -> "${d.optString("profile")} uses ${d.optString("app")}" to "For the first time since the alerts are on, on ${who(d)}."
            "night_use" -> "${d.optString("profile")} is online late" to "${who(d)} is being used."
            "vpn_likely" -> "${d.optString("profile")} may be going around the rules" to (if (d.optString("why") == "dns") "${who(d)} uses Private DNS, so limits and blocked sites may not work on it."
                else "${who(d)} seems to use a VPN, so limits and blocked sites may not work on it.")
            "came_home" -> "${who(d)} came home" to "Joined the network at ${OutagesPage.hm(d.optLong("at"))}."
            "visitor" -> d.optString("name").ifEmpty { "A visitor" } + (if (d.optBoolean("back")) " is back" else " is here") to "They joined the guest WiFi with their visitor card."
            "left_home" -> "${who(d)} left" to "Last seen on the network at ${OutagesPage.hm(d.optLong("at"))}."
            "weekly_report" -> "Your network this week" to Weekly.text(d)
            "guest_password" -> "Guest WiFi has a new password" to "Open WiFi → Guest WiFi → Share with QR to show it to guests."
            "ddns" -> "${d.optString("host")} points to the new address" to "Your internet address is now ${d.optString("ip")}."
            "temp_high" -> "Router is running hot" to
                "${d.optInt("celsius")} °C for 5 minutes. Make sure it has air around it."
            "temp_ok" -> "Router cooled down" to "Temperature is back to normal (${d.optInt("celsius")} °C)."
            "wan_ip" -> "Internet address changed" to "${d.optString("old")} → ${d.optString("new")}"
            "login" -> "New ${if (d.optString("via") == "luci") "LuCI" else "SSH"} login" to
                "${d.optString("user")} logged in from ${d.optString("from")}. If that wasn't you, change the router password."
            "flash_low" -> "Router storage almost full" to "Only ${d.optInt("free_kb")} KB free. Remove packages you don't use."
            "firmware_available" -> "Firmware update available" to
                "OpenWrt ${d.optString("latest")} is out (you have ${d.optString("current")}). Upgrade from Router → Firmware and backup."
            "data_80" -> "${who(d)} used 80% of its data" to
                "${formatBytes(d.optLong("used"))} of ${formatBytes(d.optLong("cap"))} this month."
            "data_limit" -> "${who(d)} reached its data limit" to
                "${formatBytes(d.optLong("used"))} of ${formatBytes(d.optLong("cap"))} this month." +
                    if (d.optBoolean("paused")) " Its internet is paused until next month (or until you resume it)." else ""
            "data_day_80" -> "${who(d)} used 80% of today's data" to
                "${formatBytes(d.optLong("used"))} of ${formatBytes(d.optLong("cap"))} today."
            "data_day_limit" -> "${who(d)} reached its daily data limit" to
                "${formatBytes(d.optLong("used"))} of ${formatBytes(d.optLong("cap"))} today." +
                    if (d.optBoolean("paused")) " Its internet is paused until midnight (or until you resume it)." else ""
            "port_slow" -> "${port(d)} is only ${NetMap.speedName(d.optInt("speed"))}" to
                "It can do ${NetMap.speedName(d.optInt("could", 1000))}. Often a bad cable or a loose plug."
            "port_errors" -> "Cable errors on ${port(d)}" to "${d.optInt("errors")} damaged packets in the last hour. Try another cable."
            "port_drops" -> "${port(d)} keeps losing its link" to "${d.optInt("times")} times in ${d.optInt("minutes")} min. Often a loose plug or a bad cable."
            "port_loop" -> "Loop on ${port(d)}" to "A cable leads back to the switch. Unplug it, or the whole network gets slow."
            "dns_plain" -> "Encrypted DNS doesn't answer" to "The router asks ${d.optString("provider")} without encryption until it is back."
            "dns_encrypted" -> "Encrypted DNS works again" to "Lookups through ${d.optString("provider")} are encrypted again."
            "odd_upload" -> "${who(d)} uploads far more than usual" to
                "${formatBytes(d.optLong("used"))} today. Its biggest day in two weeks was ${formatBytes(d.optLong("usual"))}. If that isn't you, block it and change its password."
            "second_dhcp" -> "A second router hands out addresses" to "${d.optString("name").ifEmpty { d.optString("ip") }} (${d.optString("mac")})" +
                (if (d.isNull("port")) "" else " on ${d.optString("port")}") + ". Devices that join may get no internet. Unplug it, or see Router → Network guard."
            "download" -> (if (d.optBoolean("ok")) "Download finished" else "Download failed") to d.optString("name") + if (d.optBoolean("ok")) " is on the USB drive, in Downloads." else ": ${d.optString("error")}."
            "port_closed" -> "Port ${d.optString("port")} is closed again" to "${d.optString("name").ifEmpty { "The port forward" }} was open for a while and closed by itself."
            "channel_moved" -> "WiFi moved to channel ${d.optInt("to")}" to "${if (d.optString("band") == "5g") "5 GHz" else "2.4 GHz"}: channel ${d.optInt("from")} had too many neighbours tonight."
            "channel_back" -> "WiFi stayed on its channel" to "Channel ${d.optInt("to")} looked better, but the WiFi didn't come back there, so the router went back to ${d.optInt("from")}."
            "schedule" -> "Scheduled: ${d.optString("title")}" to "Done by the router's schedule."
            else -> null
        }

        private fun port(d: JSONObject) = d.optString("name").ifEmpty { NetMap.portName(d.optString("port")) }

        private fun who(d: JSONObject) = d.optString("name").ifEmpty { d.optString("mac") }

        /** Kinds muted together with their "all clear" follow-up. */
        fun muteKey(kind: String) = when (kind) {
            "wan_up" -> "wan_down"; "failback" -> "failover"; "isp_ok" -> "isp_loss"; "temp_ok" -> "temp_high"; "dns_encrypted" -> "dns_plain"
            "app_used" -> "time_used"; "channel_back" -> "channel_moved"
            "came_home", "left_home" -> "presence"; else -> kind
        }

        fun start(context: Context) {
            val p = Prefs(context)
            if (p.watched.isEmpty()) stop(context)
            else if (p.configured) ContextCompat.startForegroundService(context, Intent(context, GuardService::class.java))
        }

        fun stop(context: Context) { context.stopService(Intent(context, GuardService::class.java)) }
    }
}
