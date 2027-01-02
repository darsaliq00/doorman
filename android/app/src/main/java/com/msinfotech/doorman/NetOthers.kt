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
    private val PLACED = listOf("ap", "switch")
    private const val AWAY_MS = 600_000L
    /** Errors that only mean "no answer", in the words of Android and of the built-in Tailscale. */
    private val SILENT = Regex("(?i)timeout|timed out|deadline|unreachable|no route|refused|failed to connect|can't reach")
    private class Answer(val at: Long, val map: NetMap)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val known = ConcurrentHashMap<String, Answer>()
    private val asking = ConcurrentHashMap<String, Job>()
    private val since = ConcurrentHashMap<String, Long>()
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
        val p = Prefs(context)
        // An access point or switch that was here before, and isn't on any cable now: switched off. Nothing to wait for.
        val away = p.routers.filter { r -> val s = p.netSelf(r.id).split(' '); s[0] in PLACED && s.drop(1).none { main.links[it]?.let { l -> l.via == "wired" && l.port != null } == true } }.map { it.id }.toSet()
        val others = others(context, away)
        val map = main.withAccessPoints(others.filter { it.second.mode == "ap" }).withSwitches(others.filter { it.second.mode == "switch" })
        notes = p.routers.filter { it.id != p.current?.id }.take(8).mapNotNull { r ->
            when {
                r.id in away -> "${r.name} is off, or not on a cable of ${p.current?.name ?: "this router"}."
                // A main router somewhere else: it has no place on this map.
                others.none { it.first.id == r.id } && p.netSelf(r.id).startsWith("router") -> null
                others.any { it.first.id == r.id } -> if (map.nodes.any { it.routerId == r.id }) null else "${r.name} answered, but ${p.current?.name ?: "this router"} doesn't see it on a cable."
                asking[r.id]?.isActive == true -> if (System.currentTimeMillis() - (since[r.id] ?: 0) > 10_000) "${r.name} doesn't answer. Is it on?" else "Waiting for ${r.name} to say who is on it."
                why[r.id] != null -> why[r.id].orEmpty().let { w -> if (SILENT.containsMatchIn(w)) "${r.name} doesn't answer. Is it on?" else "${r.name} didn't say who is on it: ${w.take(200)}" }
                else -> null
            }
        }
        return map
    }

    private suspend fun others(context: Context, away: Set<String>): List<Pair<Router, NetMap>> {
        val p = Prefs(context)
        val others = p.routers.filter { it.id != p.current?.id }.take(8)
        val now = System.currentTimeMillis()
        // Paused ones too: pausing is about background checks, and the map is on screen.
        // One that isn't an access point is asked again after a minute only: it can become one.
        // One that doesn't answer holds the map up only once, and gets another try after half a minute.
        // One that is away is asked now and then only, unseen, in case it got other addresses.
        others.filter { r -> known[r.id].let { it == null || now - it.at > if (r.id in away) AWAY_MS else if (it.map.mode == "ap") 10_000 else if (it.map.mode == "switch") 45_000 else 60_000 } &&
            asking[r.id]?.isActive != true && now - (silent[r.id] ?: 0) > if (r.id in away) AWAY_MS else 30_000 }.map { r ->
            since[r.id] = now
            r.id to scope.launch {
                val map = try {
                    val o = Api(context, r.id).get("netmap")
                    NetMap.parse(o).also { if (it == null) why[r.id] = o.optString("error").ifEmpty { "unknown action" }.let { e -> if (e == "unknown action") "its Doorman is too old" else e } }
                } catch (e: Exception) { why[r.id] = e.message ?: e.javaClass.simpleName; null }
                if (map != null) {
                    known[r.id] = Answer(System.currentTimeMillis(), map); why.remove(r.id)
                    val s = (listOf(map.mode) + map.self.sorted()).joinToString(" ")
                    if (s != p.netSelf(r.id)) p.setNetSelf(r.id, s)
                } else silent[r.id] = System.currentTimeMillis()
            }.also { asking[r.id] = it }
        }.let { all ->
            val jobs = all.filter { it.first !in away }.map { it.second }
            if (withTimeoutOrNull(2500) { jobs.joinAll() } == null) scope.launch { jobs.joinAll(); late = true }
        }
        return others.mapNotNull { r -> known[r.id]?.takeIf { it.map.mode in PLACED && System.currentTimeMillis() - it.at < 90_000 }?.let { r to it.map } }
    }
}
