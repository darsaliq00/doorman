package com.msinfotech.doorman

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.ConcurrentHashMap

/**
 * The other routers in this app that work as access points or switches: their own
 * maps say who is on their WiFi, which the main router can't see. Asked by the app, so
 * the routers need no login for each other.
 */
object NetOthers {
    private class Answer(val at: Long, val map: NetMap)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val known = ConcurrentHashMap<String, Answer>()
    private val asking = ConcurrentHashMap<String, Job>()
    private val silent = ConcurrentHashMap<String, Long>()

    /** The current router's map, with the access points and switches on its cables. Null when its Doorman is too old. */
    suspend fun load(context: Context, api: Api): NetMap? {
        val main = NetMap.parse(api.get("netmap")) ?: return null
        if (main.mode != "router") return main
        val others = others(context)
        return main.withAccessPoints(others.filter { it.second.mode == "ap" }).withSwitches(others.filter { it.second.mode == "switch" })
    }

    private suspend fun others(context: Context): List<Pair<Router, NetMap>> {
        val p = Prefs(context)
        val others = p.routers.filter { it.id != p.current?.id && !it.paused }.take(8)
        val now = System.currentTimeMillis()
        // One that isn't an access point is asked again after ten minutes only.
        // One that doesn't answer holds the map up only once, and gets another try after two minutes.
        others.filter { r -> known[r.id].let { it == null || now - it.at > if (it.map.mode == "ap") 10_000 else if (it.map.mode == "switch") 45_000 else 600_000 } &&
            asking[r.id]?.isActive != true && now - (silent[r.id] ?: 0) > 120_000 }.map { r ->
            scope.launch {
                val map = try { NetMap.parse(Api(context, r.id).get("netmap")) } catch (e: Exception) { null }
                if (map != null) known[r.id] = Answer(System.currentTimeMillis(), map) else silent[r.id] = System.currentTimeMillis()
            }.also { asking[r.id] = it }
        }.let { jobs -> withTimeoutOrNull(2500) { jobs.joinAll() } }
        return others.mapNotNull { r -> known[r.id]?.takeIf { it.map.mode in listOf("ap", "switch") && System.currentTimeMillis() - it.at < 90_000 }?.let { r to it.map } }
    }
}
