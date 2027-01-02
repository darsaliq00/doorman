package com.msinfotech.doorman

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RectF
import android.os.SystemClock
import android.text.TextUtils
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.widget.LinearLayout
import androidx.core.content.ContextCompat
import org.json.JSONObject
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** Where one device is connected, from the router's "netmap". */
data class MapLink(val via: String, val band: String?, val port: String?, val node: String?, val signal: Int?,
    /** The access point or port (a MapNode) it is behind. */
    val under: String? = null)

/**
 * Something between the main router and devices: a mesh router ("mesh"), an
 * access point ("ap") or a switch ("switch") on a cable, a port with several devices on it ("port"),
 * or, on an access point's own map, what is on the main router's side of the cable ("beyond").
 */
data class MapNode(val mac: String, val name: String, val ip: String, val linked: Boolean, val signal: Int?, val lanMac: String?,
    val kind: String = "mesh", val port: String? = null, val speed: Int? = null, val routerId: String? = null) {
    /** An access point that got less than its cable should carry. */
    val slow get() = (kind == "ap" || kind == "switch") && speed != null && speed <= 100
}

/** The main router in front of an access point or switch. */
class MainRouter(val ip: String, val mac: String?)

/** [self]: the router's own addresses. [ports]: the ports in use and their speed in Mbit/s. [main]: null on the main router itself. */
class NetMap(val links: Map<String, MapLink>, val nodes: List<MapNode>, val self: Set<String> = emptySet(),
    val ports: Map<String, Int?> = emptyMap(), val mode: String = "", val main: MainRouter? = null) {
    /** The port the main router is on. */
    val uplink get() = main?.mac?.let { links[it] }?.takeIf { it.via == "wired" }?.port

    /**
     * Puts access points on the cable they are on, and the devices they see
     * under them. The main router only sees all of those on one port.
     */
    fun withAccessPoints(aps: List<Pair<Router, NetMap>>): NetMap {
        val links = links.toMutableMap()
        val found = mutableListOf<MapNode>()
        for ((r, ap) in aps) {
            val mac = ap.self.firstOrNull { this.links[it]?.let { l -> l.via == "wired" && l.port != null } == true } ?: continue
            val port = this.links[mac]?.port ?: continue
            // Through this port of its own it sees the main router and all behind it.
            val uplink = self.firstNotNullOfOrNull { ap.links[it]?.port }
            for ((dev, l) in ap.links) {
                if (dev in self || dev in ap.self) continue
                if (l.via != "wifi" && !(l.via == "wired" && l.port != null && uplink != null && l.port != uplink)) continue
                // Just moved to the main router's own WiFi: that is the newer news.
                val here = this.links[dev]
                if (here != null && (here.via != "wired" || here.port != port)) continue
                links[dev] = l.copy(under = mac)
            }
            ap.self.forEach { links.remove(it) }
            found += MapNode(mac, r.name, "", true, null, null, "ap", port, ports[port], r.id)
        }
        return NetMap(links, nodes + found, self + aps.filter { (r, _) -> found.any { it.routerId == r.id } }.flatMap { it.second.self }, ports, mode)
    }

    /** Puts switches with Doorman on their port, and what is on that port under them. After [withAccessPoints]. */
    fun withSwitches(all: List<Pair<Router, NetMap>>): NetMap {
        val links = links.toMutableMap()
        val found = mutableListOf<MapNode>(); val own = mutableSetOf<String>()
        for ((r, sw) in all) {
            val mac = sw.self.firstOrNull { this.links[it]?.let { l -> l.via == "wired" && l.port != null } == true } ?: continue
            val port = this.links[mac]?.port ?: continue
            if (found.any { it.port == port }) continue        // two in a row: the first stands for both
            sw.self.forEach { links.remove(it) }
            for ((dev, l) in links.toMap()) if (dev !in self && l.via == "wired" && l.port == port && l.under == null) links[dev] = l.copy(under = mac)
            own += sw.self
            found += MapNode(mac, r.name, if (sw.ports.isEmpty()) "" else "${sw.ports.size} ports in use", true, null, null, "switch", port, ports[port], r.id)
        }
        return NetMap(links, nodes + found, self + own, ports, mode)
    }

    /** Several devices on one port hang behind a switch, or an access point without Doorman. */
    fun withPorts(online: Set<String>): NetMap {
        val taken = nodes.mapNotNull { it.port }.toSet()
        val some = links.filter { (mac, l) -> mac in online && l.via == "wired" && l.port != null && l.under == null && l.port !in taken }
            .entries.groupBy({ it.value.port!! }, { it.key }).filter { it.value.size > 1 || it.key == uplink }
        if (some.isEmpty()) return this
        val links = links.toMutableMap()
        for ((port, macs) in some) for (m in macs) links[m] = links.getValue(m).copy(under = "port $port")
        return NetMap(links, nodes + some.map { (port, macs) ->
            val n = if (macs.size == 1) "1 device" else "${macs.size} devices"
            if (port == uplink) MapNode("port $port", "On the main router", n, true, null, null, "beyond", port)
            else MapNode("port $port", portName(port), n, true, null, null, "port", port, ports[port])
        }, self, ports, mode, main)
    }

    companion object {
        /** Null when the router's Doorman is too old to say where devices are connected. */
        fun parse(o: JSONObject?): NetMap? {
            if (o == null || !o.has("links")) return null
            val l = o.optJSONObject("links") ?: JSONObject()
            val links = l.keys().asSequence().associate { mac ->
                val x = l.getJSONObject(mac)
                mac.lowercase() to MapLink(x.optString("via", "unknown"), x.optString("band").ifEmpty { null },
                    x.optString("port").ifEmpty { null }, x.optString("node").ifEmpty { null },
                    if (x.has("signal")) x.optInt("signal") else null)
            }
            val nodes = o.optJSONArray("nodes")?.objects().orEmpty().map {
                MapNode(it.optString("mac").lowercase(), it.optString("name"), it.optString("ip"), it.optBoolean("linked"),
                    if (it.has("signal")) it.optInt("signal") else null,
                    if (it.isNull("lan_mac")) null else it.optString("lan_mac").lowercase().ifEmpty { null })
            }
            val p = o.optJSONObject("ports") ?: JSONObject()
            return NetMap(links, nodes, o.optJSONArray("self")?.strings().orEmpty().map { it.lowercase() }.toSet(),
                p.keys().asSequence().associateWith { k -> p.optJSONObject(k)?.optInt("speed")?.takeIf { it > 0 } }, o.optString("mode"),
                o.optJSONObject("main")?.let { m -> MainRouter(m.optString("ip"), if (m.isNull("mac")) null else m.optString("mac").lowercase().ifEmpty { null }) })
        }

        /** "lan2" as it is printed on most routers: "LAN 2". */
        fun portName(port: String) = port.uppercase().replace(Regex("^(LAN|ETH|WAN)(\\d)"), "$1 $2")

        fun speedName(mbit: Int) = if (mbit < 1000) "$mbit Mbps" else "${(mbit / 100 / 10.0).toString().removeSuffix(".0")} Gbps"
    }
}

/**
 * The home network as a picture: the internet, the router, mesh routers and
 * the devices online, each on its line (cable, WiFi or mesh). Dots move along
 * the lines with the live traffic: download towards the device, upload back.
 * [interactive]: pinch to zoom, drag to move, tap a device; otherwise the
 * whole view is one button (the small map on Home).
 */
@SuppressLint("ViewConstructor")
class NetMapView(context: Context, private val interactive: Boolean) : View(context) {
    var onDevice: ((String) -> Unit)? = null
    var onNode: ((MapNode) -> Unit)? = null
    var onMore: (() -> Unit)? = null

    private enum class Kind { INTERNET, MAIN, ROUTER, NODE, DEVICE, MORE }

    private class Item(
        val kind: Kind, val label: String, val sub: String, val icon: Int, val mac: String?,
        val parent: Item?, val via: String, val ring: Int, val node: MapNode? = null,
    ) {
        var x = 0f; var y = 0f
        var down = 0L; var up = 0L
        val children = mutableListOf<Item>()
    }

    /** Live speed in place of the small text while a device is busy. */
    var showSpeeds = true
        set(v) { field = v; invalidate() }

    private val dp = resources.displayMetrics.density
    private fun c(id: Int) = context.color(id)

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = c(R.color.tile) }
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 2.5f * dp }
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND }
    private val dot = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = c(R.color.ink); textAlign = Paint.Align.CENTER
        textSize = 11f * resources.displayMetrics.scaledDensity
    }
    private val small = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = c(R.color.ink_soft); textAlign = Paint.Align.CENTER
        textSize = 9.5f * resources.displayMetrics.scaledDensity
    }
    private val busy = Paint(small).apply { color = c(R.color.ink); textAlign = Paint.Align.LEFT }
    private val textPaint = android.text.TextPaint(text)
    private val dash = DashPathEffect(floatArrayOf(6 * dp, 5 * dp), 0f)
    private val shortDash = DashPathEffect(floatArrayOf(2 * dp, 4 * dp), 0f)

    private var items: List<Item> = emptyList()
    private var signature = ""
    private var internetUp = true

    // World to screen: screen = world * scale + offset.
    private var scale = 1f
    private var ox = 0f
    private var oy = 0f
    private var fitted = false

    /** Several devices on one port together, as behind a switch. */
    var groupPorts = true

    /** Devices online that aren't on the map (too many on one router). */
    var hidden = 0
        private set

    fun setData(devices: List<Device>, from: NetMap?, rates: Map<String, Rate>, up: Boolean, routerName: String, protect: Boolean) {
        internetUp = up
        val main = from?.main
        fun isMain(d: Device) = main != null && (d.mac.lowercase() == main.mac || (main.ip.isNotEmpty() && d.ip == main.ip))
        val map = from?.let { m -> if (groupPorts) m.withPorts(devices.filter { it.online && !isMain(it) && it.mac.lowercase() !in m.self }.map { it.mac.lowercase() }.toSet()) else m }
        val nodes = map?.nodes.orEmpty()
        val nodeOwn = nodes.flatMap { listOfNotNull(it.lanMac, it.mac) }.toSet() + map?.self.orEmpty()
        val nodeIps = nodes.filter { it.kind == "mesh" }.map { it.ip }.filter { it.isNotEmpty() }.toSet()
        val shown = devices.filter { it.online && !isMain(it) && it.mac.lowercase() !in nodeOwn && it.ip !in nodeIps }

        val internet = Item(Kind.INTERNET, if (up) "Internet" else "Internet down", "", R.drawable.ic_m_public, null, null, "", c(if (up) R.color.online else R.color.blocked))
        // An access point or switch reaches the internet through the main router.
        val above = main?.let { m ->
            val d = devices.firstOrNull { isMain(it) }
            Item(Kind.MAIN, d?.label ?: "Main router", listOfNotNull(from.uplink?.let { NetMap.portName(it) }, from.uplink?.let { from.ports[it] }?.let { NetMap.speedName(it) }).joinToString(" · ").ifEmpty { m.ip },
                R.drawable.ic_router, d?.mac?.lowercase(), internet, "internet", c(if (up) R.color.online else R.color.blocked))
        }
        val router = Item(Kind.ROUTER, routerName, "", R.drawable.ic_router, null, above ?: internet, if (above == null) "internet" else "wired", c(if (up) R.color.brand else R.color.blocked))
        above?.let { internet.children += it; it.children += router } ?: run { internet.children += router }
        val all = listOfNotNull(internet, above, router).toMutableList()
        val nodeItems = nodes.associate { n ->
            val speed = n.speed?.let { NetMap.speedName(it) }
            val item = when (n.kind) {
                "ap" -> Item(Kind.NODE, n.name, listOfNotNull(n.port?.let { NetMap.portName(it) }, speed).joinToString(" · "),
                    R.drawable.ic_router, n.mac, router, "wired", c(if (n.slow) R.color.waiting else R.color.i_teal), n)
                "switch" -> Item(Kind.NODE, n.name, listOfNotNull(n.port?.let { NetMap.portName(it) }, speed).joinToString(" · "),
                    R.drawable.ic_m_settings_ethernet, n.mac, router, "wired", c(if (n.slow) R.color.waiting else R.color.i_green), n)
                "port", "beyond" -> Item(Kind.NODE, n.name, listOfNotNull(n.ip, speed).joinToString(" · "), R.drawable.ic_m_lan, n.mac, router, "wired", c(R.color.ink_soft), n)
                else -> Item(Kind.NODE, n.name.ifEmpty { "Mesh router" }, if (!n.linked) "not linked" else n.signal?.let { "$it dBm" } ?: "mesh",
                    R.drawable.ic_router, n.mac, router, "mesh", c(if (n.linked) R.color.i_violet else R.color.blocked), n)
            }
            n.mac to item
        }
        hidden = 0
        val byParent = shown.groupBy { d ->
            val l = map?.links?.get(d.mac.lowercase())
            (l?.under ?: l?.node.takeIf { l?.via == "mesh" })?.let { nodeItems[it] } ?: router
        }
        for ((parent, list) in byParent) {
            // Busy and wired first; a very full router gets a "+N more".
            val sorted = list.sortedWith(compareByDescending<Device> { rateOf(rates, it.mac) }.thenBy { it.label.lowercase() })
            val cap = if (parent === router) 30 else 16
            val keep = if (sorted.size > cap) sorted.take(cap - 1) else sorted
            for (d in keep) {
                val l = map?.links?.get(d.mac.lowercase())
                val via = when (l?.via) { "wired" -> "wired"; "wifi" -> "wifi"; "mesh" -> "meshdev"; else -> "unknown" }
                val sub = when {
                    l == null -> ""
                    l.via == "wired" -> l.port?.let { "Cable · " + NetMap.portName(it) } ?: "Cable"
                    l.via == "wifi" -> listOfNotNull(when (l.band) { "2g" -> "2.4 GHz"; "5g" -> "5 GHz"; "6g" -> "6 GHz"; else -> "WiFi" },
                        l.signal?.let { "$it dBm" }).joinToString(" · ")
                    else -> ""
                }
                val state = when {
                    d.state == "pending" && protect -> R.color.waiting
                    d.state == "blocked" -> R.color.blocked
                    d.paused || d.pausedNow -> R.color.offline
                    else -> R.color.online
                }
                val item = Item(Kind.DEVICE, DeviceTypes.label(context, d), d.speed?.takeIf { it.active }?.let { "Max " + SpeedLimit.text(it) } ?: sub, DeviceTypes.of(context, d).kind.icon, d.mac.lowercase(), parent, via, c(state))
                parent.children += item; all += item
            }
            if (sorted.size > keep.size) {
                hidden += sorted.size - keep.size
                val more = Item(Kind.MORE, "+${sorted.size - keep.size} more", "", R.drawable.ic_dev_other, null, parent,
                    if (parent === router) "unknown" else "meshdev", c(R.color.offline))
                parent.children += more; all += more
            }
        }
        // Mesh routers sit spread out between the router's own devices.
        val merged = router.children.toMutableList()
        router.children.clear()
        val nodeList = nodeItems.values.toList()
        nodeList.forEachIndexed { k, n ->
            val at = ((k + 0.5) * (merged.size - k + 1) / nodeList.size).toInt() + k
            merged.add(at.coerceIn(0, merged.size), n)
        }
        router.children += merged
        all += nodeList

        val sig = all.joinToString("|") { it.kind.name + it.mac + it.label }
        val sameShape = sig == signature
        val old = items.associateBy { it.kind.name + it.mac + it.label }
        items = all
        signature = sig
        layout(internet, router)
        setRates(rates)
        if (!sameShape) {
            // Keep the view where it was when only a few devices came or went.
            if (old.isEmpty()) fitted = false
            else if (kotlin.math.abs(old.size - all.size) > 3) fitted = false
        }
        invalidate()
    }

    fun setRates(rates: Map<String, Rate>) {
        for (it in items) { it.down = 0; it.up = 0 }
        for (it in items.filter { it.kind == Kind.DEVICE }) {
            val r = rates[it.mac] ?: continue
            it.down = r.down; it.up = r.up
            var p = it.parent
            while (p != null && p.kind != Kind.INTERNET) { p.down += r.down; p.up += r.up; p = p.parent }
        }
        invalidate()
    }

    private fun rateOf(rates: Map<String, Rate>, mac: String) = rates[mac.lowercase()]?.let { it.down + it.up } ?: 0L

    // --- Layout: the internet on top, devices around the router, a mesh
    // router's devices around it, facing away from the main router. ---

    private fun weight(it: Item) = if (it.kind == Kind.NODE) max(3f, 1.5f + it.children.size * 0.7f) else 1f

    private fun layout(internet: Item, router: Item) {
        router.x = 0f; router.y = 0f
        router.parent?.takeIf { it.kind == Kind.MAIN }?.let { it.x = 0f; it.y = -120 * dp }
        internet.x = 0f; internet.y = (if (router.parent === internet) -120 else -240) * dp
        val kids = router.children
        if (kids.isEmpty()) return
        val total = kids.sumOf { weight(it).toDouble() }.toFloat()
        val from = 35.0; val span = 290.0       // degrees, 0 = straight up, clockwise
        val r1 = max(130 * dp, 72 * dp * total / (span * PI / 180).toFloat())
        var acc = 0f
        for (k in kids) {
            val w = weight(k)
            val a = (from + span * (acc + w / 2) / total) * PI / 180
            acc += w
            val r = if (k.kind == Kind.NODE) r1 + 110 * dp else r1
            k.x = (r * sin(a)).toFloat(); k.y = (-r * cos(a)).toFloat()
            if (k.kind == Kind.NODE && k.children.isNotEmpty()) {
                val n = k.children.size
                val arc = 220.0
                val rc = max(95 * dp, 70 * dp * n / (arc * PI / 180).toFloat())
                val start = a * 180 / PI - arc / 2
                for ((i, d) in k.children.withIndex()) {
                    val b = (start + arc * (i + 0.5) / n) * PI / 180
                    d.x = k.x + (rc * sin(b)).toFloat(); d.y = k.y - (rc * cos(b)).toFloat()
                }
            }
        }
    }

    private fun bounds(): RectF {
        val b = RectF(Float.MAX_VALUE, Float.MAX_VALUE, -Float.MAX_VALUE, -Float.MAX_VALUE)
        for (it in items) b.union(it.x - 56 * dp, it.y - 30 * dp, it.x + 56 * dp, it.y + 52 * dp)
        return b
    }

    private fun fit() {
        if (width == 0 || height == 0 || items.isEmpty()) return
        val b = bounds()
        scale = min(width / b.width(), height / b.height()).coerceIn(0.25f, 1.4f)
        ox = width / 2f - b.centerX() * scale
        oy = height / 2f - b.centerY() * scale
        fitted = true
    }

    override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) { fitted = false }

    // --- Drawing ---

    private fun radius(it: Item) = when (it.kind) {
        Kind.ROUTER -> 28 * dp; Kind.INTERNET, Kind.MAIN, Kind.NODE -> 24 * dp; else -> 19 * dp
    }

    override fun onDraw(canvas: Canvas) {
        if (items.isEmpty()) return
        if (!fitted) fit()
        canvas.save()
        canvas.translate(ox, oy)
        canvas.scale(scale, scale)
        val now = SystemClock.uptimeMillis() / 1000.0
        var moving = false
        // Lines first, then the moving dots, then the circles on top.
        for (it in items) {
            val p = it.parent ?: continue
            styleLine(it)
            canvas.drawLine(p.x, p.y, it.x, it.y, line)
        }
        for (it in items) {
            val p = it.parent ?: continue
            if ((it.kind == Kind.ROUTER || it.kind == Kind.MAIN) && !internetUp) continue
            moving = packets(canvas, p, it, it.down, true, now) or moving
            moving = packets(canvas, p, it, it.up, false, now) or moving
        }
        for (it in items) drawItem(canvas, it)
        canvas.restore()
        if (moving && isShown) postInvalidateOnAnimation()
    }

    private fun styleLine(it: Item) {
        line.pathEffect = null
        line.alpha = 255
        when (it.via) {
            "internet" -> { line.color = c(if (internetUp) R.color.line else R.color.blocked); line.strokeWidth = 4 * dp
                if (!internetUp) line.pathEffect = dash }
            "wired" -> { line.color = c(R.color.ink_soft); line.strokeWidth = 3 * dp }
            "mesh" -> { line.color = c(R.color.i_violet); line.strokeWidth = 3 * dp; line.pathEffect = dash
                if (it.node?.linked == false) line.color = c(R.color.blocked) }
            "unknown" -> { line.color = c(R.color.line); line.strokeWidth = 1.5f * dp; line.pathEffect = shortDash }
            else -> { line.color = c(R.color.line); line.strokeWidth = 2 * dp }   // WiFi, and devices behind a mesh router
        }
    }

    /** Dots for one direction of one line; true while any are moving. */
    private fun packets(canvas: Canvas, p: Item, it: Item, bps: Long, down: Boolean, now: Double): Boolean {
        if (bps < 2_000) return false
        val n = when { bps < 100_000 -> 1; bps < 1_000_000 -> 2; bps < 10_000_000 -> 3; else -> 4 }
        val secs = (2.4 - 0.35 * log10(bps / 1000.0)).coerceIn(0.55, 2.4)
        val len = hypot((it.x - p.x).toDouble(), (it.y - p.y).toDouble())
        if (len < 1) return false
        // Keep the dots off the circles at both ends.
        val a = radius(p) / len; val b = 1 - radius(it) / len
        if (b <= a) return false
        dot.color = c(if (down) R.color.chart_down else R.color.chart_up)
        // Download and upload side by side, not on top of each other.
        val nx = -(it.y - p.y) / len.toFloat() * 3.5f * dp * (if (down) 1 else -1)
        val ny = (it.x - p.x) / len.toFloat() * 3.5f * dp * (if (down) 1 else -1)
        val seed = ((it.mac ?: it.label).hashCode() and 0xff) / 255.0
        for (i in 0 until n) {
            var t = (now / secs + i.toDouble() / n + seed) % 1.0
            if (!down) t = 1 - t
            val f = (a + (b - a) * t).toFloat()
            canvas.drawCircle(p.x + (it.x - p.x) * f + nx, p.y + (it.y - p.y) * f + ny, 3.6f * dp, dot)
        }
        return true
    }

    private fun drawItem(canvas: Canvas, it: Item) {
        val r = radius(it)
        canvas.drawCircle(it.x, it.y, r, fill)
        ring.color = it.ring
        canvas.drawCircle(it.x, it.y, r, ring)
        ContextCompat.getDrawable(context, it.icon)?.mutate()?.let { d ->
            val s = (r * 1.05f).toInt()
            d.setBounds((it.x - s / 2).toInt(), (it.y - s / 2).toInt(), (it.x + s / 2).toInt(), (it.y + s / 2).toInt())
            d.setTint(if (it.kind == Kind.ROUTER || it.kind == Kind.MAIN || it.kind == Kind.NODE) it.ring else c(R.color.ink_soft))
            d.draw(canvas)
        }
        val label = TextUtils.ellipsize(it.label, textPaint, 104 * dp, TextUtils.TruncateAt.END).toString()
        canvas.drawText(label, it.x, it.y + r + 14 * dp, text)
        if (showSpeeds && it.kind == Kind.DEVICE && (it.down >= BUSY || it.up >= BUSY)) drawSpeed(canvas, it, it.y + r + 27 * dp)
        else if (interactive && it.sub.isNotEmpty()) canvas.drawText(it.sub, it.x, it.y + r + 27 * dp, small)
    }

    /** Download and upload with their marks, short enough for the space between two devices: "2.6  0.1 Mbps". */
    private fun drawSpeed(canvas: Canvas, it: Item, y: Float) {
        fun mbps(bps: Long) = if (bps >= 10_000_000) "${(bps + 500_000) / 1_000_000}" else "%.1f".format(bps / 1_000_000.0)
        val parts = listOf(true to it.down, false to it.up).filter { (_, bps) -> bps >= BUSY }.map { (down, bps) -> down to mbps(bps) }
        val mark = 6.5f * dp; val gap = 2.5f * dp; val between = 5 * dp; val unit = " Mbps"
        val wide = parts.sumOf { (_, t) -> (mark + gap + busy.measureText(t)).toDouble() }.toFloat() + between * (parts.size - 1) + busy.measureText(unit)
        var x = it.x - wide / 2
        parts.forEachIndexed { i, (down, t) ->
            if (i > 0) x += between
            dot.color = c(if (down) R.color.chart_down else R.color.chart_up)
            SpeedView.triangle(canvas, dot, x + mark / 2, y + (busy.ascent() + busy.descent()) / 2, mark, down)
            x += mark + gap
            canvas.drawText(t, x, y, busy)
            x += busy.measureText(t)
        }
        canvas.drawText(unit, x, y, busy)
    }

    private companion object { const val BUSY = 50_000L }      // bit/s: shows as 0.1 Mbps

    // --- Touch ---

    private val scaler = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean {
            val ns = (scale * d.scaleFactor).coerceIn(0.2f, 3f)
            ox = d.focusX - (d.focusX - ox) * ns / scale
            oy = d.focusY - (d.focusY - oy) * ns / scale
            scale = ns
            invalidate()
            return true
        }
    })

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, dx: Float, dy: Float): Boolean {
            ox -= dx; oy -= dy; invalidate(); return true
        }
        override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
            val wx = (e.x - ox) / scale; val wy = (e.y - oy) / scale
            val hit = items.minByOrNull { hypot((it.x - wx).toDouble(), (it.y - wy).toDouble()) - radius(it) } ?: return false
            if (hypot((hit.x - wx).toDouble(), (hit.y - wy).toDouble()) > radius(hit) + 14 * dp) return false
            when (hit.kind) {
                Kind.DEVICE, Kind.MAIN -> hit.mac?.let { onDevice?.invoke(it) }
                Kind.NODE -> hit.node?.let { onNode?.invoke(it) }
                Kind.MORE -> onMore?.invoke()
                else -> {}
            }
            return true
        }
        override fun onDoubleTap(e: MotionEvent): Boolean { fit(); invalidate(); return true }
    })

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (!interactive) return super.onTouchEvent(e)
        // The page around the map must not scroll or refresh while it's moved.
        if (e.actionMasked == MotionEvent.ACTION_DOWN) parent?.requestDisallowInterceptTouchEvent(true)
        scaler.onTouchEvent(e)
        if (!scaler.isInProgress) gestures.onTouchEvent(e)
        return true
    }
}

/** The network map, full screen: from Home's "Your network" card. */
class NetMapPage(a: MainActivity) : SubPage(a) {
    override val title get() = "Network map"
    private var snap: Snapshot? = null
    private var map: NetMap? = null
    private var old = false
    private var up = true
    private var rates: Map<String, Rate> = emptyMap()
    private var view: NetMapView? = null
    private var ticks = 0
    private var others: android.widget.TextView? = null

    private fun android.widget.TextView.show(lines: List<String>) {
        text = lines.joinToString("\n")
        visibility = if (lines.isEmpty()) android.view.View.GONE else android.view.View.VISIBLE
    }

    override suspend fun load() {
        snap = a.api.list()
        val m = try { NetOthers.load(a, a.api) } catch (e: Exception) { null }
        map = m; old = map == null
        up = try { a.api.get("info").optJSONObject("wan")?.optBoolean("up") ?: true } catch (e: Exception) { up }
        rates = try { a.api.speed() } catch (e: Exception) { emptyMap() }
    }

    override suspend fun tick(): Boolean {
        rates = try { a.api.speed() } catch (e: Exception) { return false }
        // Devices come and go: where they are is read again every 15 s.
        if (++ticks % 5 == 0 || NetOthers.late) try {
            snap = a.api.list()
            if (!old) map = NetOthers.load(a, a.api)
            view?.setData(snap?.devices.orEmpty(), map, rates, up, routerName(a), snap?.enforce == true)
            others?.show(NetOthers.notes)
            return false
        } catch (e: Exception) {}
        view?.setRates(rates)
        return false
    }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val s = snap ?: return
        root.card {
            val v = NetMapView(context, interactive = true).apply {
                showSpeeds = Prefs(a).mapSpeeds
                onDevice = { mac -> a.openDevice(mac) }
                groupPorts = Prefs(a).mapPorts
                onNode = { node(it) }
                onMore = { a.openTab(R.id.tab_devices, R.id.chipOnline) }
                setData(s.devices, map, rates, up, routerName(a), snap?.enforce == true)
            }
            view = v
            val h = a.resources.displayMetrics.heightPixels - a.dp(250)
            addView(v, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, max(h, a.dp(360))))
            others = android.widget.TextView(context).apply {
                setTextColor(context.getColor(R.color.waiting)); textSize = 13f
                setPadding(0, a.dp(8), 0, a.dp(8)); show(NetOthers.notes)
            }
            addView(others)
            note(listOfNotNull(
                "Pinch to zoom, drag to move, double tap to fit. Tap a device to open it.",
                "Moving dots: blue is download, orange is upload. Thick line: cable. Thin: WiFi. Dashed: mesh.",
                map?.nodes?.firstOrNull { it.slow }?.let { "${it.name} is linked at only ${NetMap.speedName(it.speed ?: 0)}: a damaged or old cable, or a slow port." },
                if (old || map?.mode != "router") null else "Access points on a cable show who is on them, and switches are named, when their own Doorman is added to this app too (tap the title bar, Add a router).",
                if (v.hidden > 0) "${v.hidden} quieter devices are grouped as \"more\"." else null,
                if (old) "Update Doorman on the router to see which devices use a cable, WiFi or a mesh router." else null,
            ).joinToString("\n"))
            switchRow("Live speed under devices", "Only while a device is busy", Prefs(a).mapSpeeds) { on ->
                Prefs(a).mapSpeeds = on
                view?.showSpeeds = on
            }
            switchRow("Group devices on one port", "Several devices behind a switch hang together on its port", Prefs(a).mapPorts) { on ->
                Prefs(a).mapPorts = on
                a.redraw()
            }
        }
        val offline = s.devices.count { !it.online }
        if (offline > 0) root.card { row("$offline devices offline", "Not on the map. They're in Devices.") { a.openTab(R.id.tab_devices, R.id.chipAll) } }
    }

    /** Tapped: an access point, a port or a mesh router. */
    private fun node(n: MapNode) {
        if (n.kind == "mesh") { a.startActivity(android.content.Intent(a, MeshActivity::class.java)); return }
        val on = snap?.devices.orEmpty().filter { d -> d.online && d.mac.lowercase() !in map?.self.orEmpty() && d.mac.lowercase() != map?.main?.mac && map?.links?.get(d.mac.lowercase()).let { l -> if (n.kind != "port" && n.kind != "beyond") l?.under == n.mac else l?.port == n.port && l?.under == null && l?.via == "wired" } }
        val text = listOfNotNull(
            if (n.kind == "beyond") "These are on the main router's side of the cable, not on this router." else null,
            if (n.kind == "beyond") null else n.port?.let { "On ${NetMap.portName(it)} of " + (if (map?.main == null) "the main router" else "this router") + (n.speed?.let { s -> ", linked at ${NetMap.speedName(s)}" } ?: "") + "." },
            if (n.kind == "switch" && n.ip.isNotEmpty()) "${n.ip.replaceFirstChar { it.uppercase() }}. Open it for each port." else null,
            if (n.slow) "That is slow for ${if (n.kind == "switch") "a switch" else "an access point"}. Try another cable: a damaged one often falls back to 100 Mbps." else null,
            if (n.kind == "port") "Probably a switch, or an access point that isn't in this app." else null,
            if (on.isEmpty()) "No devices are on it right now." else on.joinToString("\n") { "• " + DeviceTypes.label(a, it) },
        ).joinToString("\n\n")
        com.google.android.material.dialog.MaterialAlertDialogBuilder(a).setTitle(n.name).setMessage(text).setPositiveButton("Close", null).apply {
            if (n.routerId != null) setNeutralButton("Open this router") { _, _ -> Prefs(a).currentId = n.routerId; a.switchRouter() }
        }.show()
    }

    companion object {
        fun routerName(a: MainActivity) = Prefs(a).current?.name?.ifEmpty { null } ?: "Router"
    }
}
