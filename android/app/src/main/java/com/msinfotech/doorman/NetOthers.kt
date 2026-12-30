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
    private val why = ConcurrentHashMap<String, String>()

    /** An answer came after the map was drawn: worth reading it again. */
    @Volatile var late = false
        private set

    /** Why a router of this app isn't on the map, for under it. */
    @Volatile var notes: List<String> = emptyList()
        private set

    /** The current router's map, with the access points and switches on its cables. Null when its Doorman is too old. */
    suspend fun load(context: Context, api: Api): NetMap? {
        val main = NetMap.parse(api.get("netmap")) ?: return null
        notes = emptyList()
        if (main.mode != "router") return main
        late = false
        val others = others(context)
        val map = main.withAccessPoints(others.filter { it.second.mode == "ap" }).withSwitches(others.filter { it.second.mode == "switch" })
        val p = Prefs(context)
        notes = p.routers.filter { it.id != p.current?.id }.take(8).mapNotNull { r ->
            when {
                others.any { it.first.id == r.id } -> if (map.nodes.any { it.routerId == r.id }) null else "${r.name} answered, but ${p.current?.name ?: "this router"} doesn't see it on a cable."
                asking[r.id]?.isActive == true -> "Waiting for ${r.name} to say who is on it."
                why[r.id] != null -> "${r.name} didn't say who is on it: ${why[r.id]?.take(200)}"
                else -> null
            }
        }
        return map
    }

    private suspend fun others(context: Context): List<Pair<Router, NetMap>> {
        val p = Prefs(context)
        val others = p.routers.filter { it.id != p.current?.id }.take(8)
        val now = System.currentTimeMillis()
        // Paused ones too: pausing is about background checks, and the map is on screen.
        // One that isn't an access point is asked again after a minute only: it can become one.
        // One that doesn't answer holds the map up only once, and gets another try after half a minute.
        others.filter { r -> known[r.id].let { it == null || now - it.at > if (it.map.mode == "ap") 10_000 else if (it.map.mode == "switch") 45_000 else 60_000 } &&
            asking[r.id]?.isActive != true && now - (silent[r.id] ?: 0) > 30_000 }.map { r ->
            scope.launch {
                val map = try {
                    val o = Api(context, r.id).get("netmap")
                    NetMap.parse(o).also { if (it == null) why[r.id] = o.optString("error").ifEmpty { "unknown action" }.let { e -> if (e == "unknown action") "its Doorman is too old" else e } }
                } catch (e: Exception) { why[r.id] = e.message ?: e.javaClass.simpleName; null }
                if (map != null) { known[r.id] = Answer(System.currentTimeMillis(), map); why.remove(r.id) } else silent[r.id] = System.currentTimeMillis()
            }.also { asking[r.id] = it }
        }.let { jobs -> if (withTimeoutOrNull(2500) { jobs.joinAll() } == null) scope.launch { jobs.joinAll(); late = true } }
        return others.mapNotNull { r -> known[r.id]?.takeIf { it.map.mode in listOf("ap", "switch") && System.currentTimeMillis() - it.at < 90_000 }?.let { r to it.map } }
    }
}
