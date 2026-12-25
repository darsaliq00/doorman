import SwiftUI

/// The home network as a picture: the internet, the router, mesh routers and
/// the devices online, each on its line. Dots move along the lines with the
/// live traffic: download towards the device, upload back.
struct NetMap {
    enum Kind { case internet, router, node, device, more }
    struct Item: Identifiable {
        let id: String
        let kind: Kind
        let label: String
        let sub: String
        let icon: String
        let color: Color
        /// Where its line goes to, in `items`.
        let parent: Int?
        /// wired, wifi, mesh or unknown: how the line looks.
        let via: String
        var at = CGPoint.zero
        var down = 0.0
        var up = 0.0
    }
    private(set) var items: [Item] = []
    /// Devices online that aren't on the map (too many on one router).
    private(set) var hidden = 0

    init(devices: [Device], map: J, up: Bool, name: String, protect: Bool) {
        let nodes = map["nodes"].array, links = map["links"]
        let own = Set(nodes.flatMap { [$0["mac"].string.lowercased(), $0["lan_mac"].string.lowercased()] })
        let ips = Set(nodes.compactMap { $0["ip"].text })
        items = [Item(id: "internet", kind: .internet, label: up ? "Internet" : "Internet down", sub: "", icon: "globe", color: up ? .green : .red, parent: nil, via: ""),
                 Item(id: "router", kind: .router, label: name, sub: "", icon: "wifi.router", color: up ? .accentColor : .red, parent: 0, via: "wired")]
        var nodeAt: [String: Int] = [:]
        for n in nodes {
            let mac = n["mac"].string.lowercased(), linked = n["linked"].bool
            nodeAt[mac] = items.count
            items.append(Item(id: mac, kind: .node, label: n["name"].text ?? "Mesh router", sub: !linked ? "not linked" : n["signal"].exists ? "\(n["signal"].int) dBm" : "mesh",
                              icon: "wifi.router", color: linked ? .purple : .red, parent: 1, via: "mesh"))
        }
        var groups: [Int: [Device]] = [:]
        for d in devices where d.online && !own.contains(d.mac.lowercased()) && !(d.ip.isEmpty ? false : ips.contains(d.ip)) {
            let l = links[d.mac.lowercased()]
            let parent = l["via"].string == "mesh" ? nodeAt[l["node"].string.lowercased()] ?? 1 : 1
            groups[parent, default: []].append(d)
        }
        var children: [Int: [Int]] = [:]
        for parent in groups.keys.sorted() {
            let list = (groups[parent] ?? []).sorted { $0.label.lowercased() < $1.label.lowercased() }
            // A very full router gets a "+N more".
            let most = parent == 1 ? 24 : 12
            let keep = list.count > most ? Array(list.prefix(most - 1)) : list
            for d in keep {
                children[parent, default: []].append(items.count)
                items.append(NetMap.item(d, links[d.mac.lowercased()], parent, protect))
            }
            if list.count > keep.count {
                hidden += list.count - keep.count
                children[parent, default: []].append(items.count)
                items.append(Item(id: "more\(parent)", kind: .more, label: "+\(list.count - keep.count) more", sub: "", icon: "ellipsis", color: .gray, parent: parent, via: "unknown"))
            }
        }
        // Mesh routers sit spread out between the router's own devices.
        var around = children[1] ?? []
        for (k, n) in nodeAt.values.sorted().enumerated() {
            let middle: Double = Double(k) + 0.5, share: Double = Double(around.count - k + 1) / Double(nodeAt.count)
            let place: Int = Int(middle * share) + k
            around.insert(n, at: min(max(0, place), around.count))
        }
        children[1] = around
        layout(children)
    }

    private static func item(_ d: Device, _ l: J, _ parent: Int, _ protect: Bool) -> Item {
        let via = l["via"].text ?? "unknown"
        var sub = ""
        if via == "wired" { sub = "Cable" + (l["port"].text.map { " · " + $0.uppercased() } ?? "") }
        if via == "wifi" { sub = [bandName(l["band"].string), l["signal"].exists ? "\(l["signal"].int) dBm" : ""].filter { !$0.isEmpty }.joined(separator: " · ") }
        let color: Color = d.state == "pending" && protect ? .orange : d.state == "blocked" ? .red : d.paused || d.pausedNow ? .gray : .green
        return Item(id: d.mac.lowercased(), kind: .device, label: d.label, sub: sub, icon: icon(d), color: color, parent: parent, via: via == "mesh" ? "wifi" : via)
    }

    static func icon(_ d: Device) -> String {
        let n = (d.name + " " + d.hostname).lowercased()
        func has(_ words: String) -> Bool { words.split(separator: " ").contains { n.contains($0) } }
        if has("iphone android oneplus galaxy vivo redmi realme oppo pixel phone poco samsung xiaomi") { return "iphone" }
        if has("ipad tablet") { return "ipad" }
        if has("tv chromecast firestick roku hisense") { return "tv" }
        if has("laptop desktop macbook ubuntu windows lenovo dell -pc") { return "laptopcomputer" }
        if has("printer") { return "printer" }
        if has("camera cam-") { return "video" }
        if has("playstation xbox switch ps5 ps4") { return "gamecontroller" }
        if has("esp tasmota shelly sonoff tuya bulb plug") { return "lightbulb" }
        return "desktopcomputer"
    }

    /// The internet on top, devices around the router, a mesh router's
    /// devices around it, facing away from the main router.
    private mutating func layout(_ children: [Int: [Int]]) {
        items[0].at = CGPoint(x: 0, y: -120)
        let around = children[1] ?? []
        func weight(_ i: Int) -> Double {
            if items[i].kind != .node { return 1 }
            let own = Double(children[i]?.count ?? 0)
            return max(3, 1.5 + own * 0.7)
        }
        let total = around.reduce(0.0) { $0 + weight($1) }
        if total == 0 { return }
        let from = 35.0, span = 290.0       // degrees, 0 is straight up, clockwise
        let arc: Double = span * Double.pi / 180
        let far: Double = max(130, 72 * total / arc)
        var done = 0.0
        for i in around {
            let w = weight(i)
            let degrees: Double = from + span * (done + w / 2) / total
            let a: Double = degrees * Double.pi / 180
            done += w
            items[i].at = CGPoint(x: far * sin(a), y: -far * cos(a))
            let own = children[i] ?? []
            if own.isEmpty { continue }
            let half: Double = min(200, 40 * Double(own.count)) * Double.pi / 180
            let r: Double = max(84, 66 * Double(own.count) / max(half, 0.1))
            for (k, c) in own.enumerated() {
                let step: Double = (Double(k) + 0.5) / Double(own.count)
                let b: Double = a - half / 2 + half * step
                let x: Double = Double(items[i].at.x) + r * sin(b), y: Double = Double(items[i].at.y) - r * cos(b)
                items[c].at = CGPoint(x: x, y: y)
            }
        }
    }

    /// The live speeds, added up along the way to the internet.
    mutating func rates(_ bps: J) {
        for i in items.indices { items[i].down = 0; items[i].up = 0 }
        for i in items.indices where items[i].kind == .device {
            let r = bps[items[i].id], down = r["down"].double, up = r["up"].double
            if down + up <= 0 { continue }
            var at: Int? = i
            while let k = at, items[k].kind != .internet { items[k].down += down; items[k].up += up; at = items[k].parent }
        }
    }

    var box: CGRect {
        var r = CGRect(x: -60, y: -150, width: 120, height: 180)
        for i in items { r = r.union(CGRect(x: i.at.x - 46, y: i.at.y - 30, width: 92, height: 76)) }
        return r
    }
}

struct NetMapCanvas: View {
    let map: NetMap
    var zoom: CGFloat = 1
    var move = CGSize.zero

    /// From the map's own measure to the screen.
    static func way(_ map: NetMap, _ size: CGSize, _ zoom: CGFloat, _ move: CGSize) -> (scale: CGFloat, x: CGFloat, y: CGFloat) {
        let b = map.box
        let s = min(size.width / b.width, size.height / b.height, 1.3) * zoom
        return (s, size.width / 2 - b.midX * s + move.width, size.height / 2 - b.midY * s + move.height)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !map.items.contains { $0.down + $0.up > 0 })) { tl in
            Canvas { ctx, size in draw(ctx, size, tl.date.timeIntervalSinceReferenceDate) }
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let w = NetMapCanvas.way(map, size, zoom, move)
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * w.scale + w.x, y: p.y * w.scale + w.y) }
        for i in map.items {
            guard let k = i.parent else { continue }
            let a = at(map.items[k].at), b = at(i.at)
            var line = Path()
            line.move(to: a); line.addLine(to: b)
            let dash: [CGFloat] = i.via == "wired" ? [] : i.via == "mesh" ? [2, 5] : [6, 5]
            ctx.stroke(line, with: .color(i.kind == .node ? Color.purple.opacity(0.6) : Color.secondary.opacity(0.45)), style: StrokeStyle(lineWidth: i.via == "wired" ? 2 : 1.5, lineCap: .round, dash: dash))
            dots(ctx, a, b, i.down, t, .blue)
            dots(ctx, b, a, i.up, t, .orange)
        }
        for i in map.items { draw(ctx, i, at(i.at), w.scale) }
    }

    /// More traffic: more and faster dots.
    private func dots(_ ctx: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ bps: Double, _ t: Double, _ color: Color) {
        if bps < 2000 { return }
        let busy: Double = min(1, max(0, log10(bps / 2000) / 5))
        let n = 1 + Int(busy * 4), seconds: Double = 3.2 - 2.2 * busy
        for k in 0..<n {
            let phase: Double = t / seconds + Double(k) / Double(n)
            let p = CGFloat(phase.truncatingRemainder(dividingBy: 1))
            let c = CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(color))
        }
    }

    private func draw(_ ctx: GraphicsContext, _ i: NetMap.Item, _ p: CGPoint, _ scale: CGFloat) {
        let r: CGFloat = (i.kind == .device || i.kind == .more ? 19 : 25) * min(1.4, max(0.45, scale))
        let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        ctx.fill(circle, with: .color(Color(uiColor: .secondarySystemGroupedBackground)))
        ctx.stroke(circle, with: .color(i.color), lineWidth: 2.5)
        var icon = ctx.resolve(Image(systemName: i.icon))
        icon.shading = .color(.primary)
        let side = r * 1.05, big = max(icon.size.width, icon.size.height, 1)
        let iw = icon.size.width / big * side, ih = icon.size.height / big * side
        ctx.draw(icon, in: CGRect(x: p.x - iw / 2, y: p.y - ih / 2, width: iw, height: ih))
        // Too small to read: only the picture.
        if scale < 0.5 && i.kind == .device { return }
        let name = i.label.count > 16 ? String(i.label.prefix(15)) + "…" : i.label
        ctx.draw(Text(name).font(.system(size: 10.5)).foregroundColor(.primary), at: CGPoint(x: p.x, y: p.y + r + 8))
        let sub = i.kind == .device && i.down + i.up > 20_000 ? "↓ " + formatBits(i.down) : i.sub
        if !sub.isEmpty && scale > 0.6 { ctx.draw(Text(sub).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: p.x, y: p.y + r + 20)) }
    }
}

/// The whole map: pinch to zoom, drag to move, tap a device to open it.
struct NetMapPage: View {
    @EnvironmentObject var app: AppState
    @State private var map: NetMap?
    @State private var problem: String?
    @State private var zoom: CGFloat = 1
    @State private var move = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @State private var picked: String?

    var body: some View {
        GeometryReader { g in
            ZStack {
                if let map {
                    NetMapCanvas(map: map, zoom: zoom * pinch, move: CGSize(width: move.width + drag.width, height: move.height + drag.height))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 6).updating($drag) { v, s, _ in s = v.translation }
                            .onEnded { v in move.width += v.translation.width; move.height += v.translation.height })
                        .simultaneousGesture(MagnificationGesture().updating($pinch) { v, s, _ in s = v }.onEnded { v in zoom = min(6, max(0.6, zoom * v)) })
                        .simultaneousGesture(SpatialTapGesture().onEnded { v in tap(v.location, g.size, map) })
                } else if let problem { Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center).padding() } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom) {
            Text("Line: cable. Dashes: WiFi. Dots: mesh. Tap a device to open it." + ((map?.hidden ?? 0) > 0 ? " \(map?.hidden ?? 0) more in Devices." : ""))
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(8)
        }
        .navigationTitle("Network map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button { zoom = 1; move = .zero } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }.accessibilityLabel("Show everything") } }
        .navigationDestination(isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } })) { if let picked { DeviceDetail(mac: picked) } }
        .task { await watch() }
    }

    private func tap(_ p: CGPoint, _ size: CGSize, _ map: NetMap) {
        let w = NetMapCanvas.way(map, size, zoom, move)
        func far(_ i: NetMap.Item) -> CGFloat { hypot(i.at.x * w.scale + w.x - p.x, i.at.y * w.scale + w.y - p.y) }
        if let i = map.items.min(by: { far($0) < far($1) }), far(i) < 34, i.kind == .device { picked = i.id }
    }

    private func watch() async {
        let api = app.api, name = app.current?.name ?? "Router"
        var n = 0
        while !Task.isCancelled {
            do {
                // Who is where changes slowly; the speeds are live.
                if n % 8 == 0 { map = try await NetMap.load(api, name) }
                if let r = try? await api.get("speed") { map?.rates(r["bps"]) }
                problem = nil
            } catch { if map == nil { problem = error.localizedDescription } }
            n += 1
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
}

extension NetMap {
    static func load(_ api: Api, _ name: String) async throws -> NetMap {
        async let i = api.get("info")
        async let m = api.get("netmap")
        let list = try await api.get("list")
        let up = (try? await i)?["wan"]["up"].bool ?? true
        return NetMap(devices: list["devices"].array.map { Device(j: $0) }, map: (try? await m) ?? J(nil), up: up, name: name, protect: list["enforce"].bool)
    }
}
