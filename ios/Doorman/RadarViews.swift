import CoreMotion
import SwiftUI

// The WiFi radar: the own devices around the router, the way to the router, and the networks around it.
// iOS doesn't give apps a list of networks, so for that one the router listens.

/// One dot. The id stays the same from look to look, so the dot stays on its side.
struct Blip: Identifiable, Equatable {
    let id: String
    let name: String
    let dbm: Int

    /// 0 in the middle, 1 at the edge.
    var distance: Double { 0.2 + 0.74 * (1 - signalPart(Double(dbm))) }

    /// An angle for every dot: from its id, and moved along when another one is already there.
    static func angles(_ list: [Blip]) -> [String: Double] {
        var out: [String: Double] = [:], taken: [(Double, Double)] = []
        for b in list.sorted(by: { $0.id < $1.id }) {
            let hash = b.id.utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) }
            let first = Double((hash &* 2654435761) >> 16) * 360 / 65536
            func spot(_ deg: Double) -> (Double, Double) { let a = deg * .pi / 180; return (b.distance * sin(a), b.distance * cos(a)) }
            func room(_ deg: Double) -> Double { let p = spot(deg); return taken.map { hypot($0.0 - p.0, $0.1 - p.1) }.min() ?? 9 }
            let tries: [Double] = (0..<24).map { i in
                let by = Double((i + 1) / 2) * 15
                return Turn.turned(i % 2 == 0 ? first + by : first - by)
            }
            let deg = tries.first { room($0) >= 0.3 } ?? tries.max { room($0) < room($1) } ?? first
            taken.append(spot(deg)); out[b.id] = deg
        }
        return out
    }
}

/// Turning around once: which side has the strongest signal?
struct Turn {
    static let parts = 12
    /// With less than this between the best and the worst side it is only noise.
    static let clear = 3.0
    /// The strongest side, with the signal there and on the other side; clear when they really differ.
    struct Found { let deg: Double, best: Int, worst: Int, clear: Bool }

    let each: Int
    private var sum = [Double](repeating: 0, count: Turn.parts), count = [Int](repeating: 0, count: Turn.parts)
    init(each: Int) { self.each = each }

    static func part(_ deg: Double) -> Int { min(Int(turned(deg) / (360 / Double(parts))), parts - 1) }
    /// 0 to 360.
    static func turned(_ deg: Double) -> Double { let d = deg.truncatingRemainder(dividingBy: 360); return d < 0 ? d + 360 : d }
    /// -180 to 180.
    static func between(_ from: Double, _ to: Double) -> Double { turned(to - from + 180) - 180 }

    static func words(_ rel: Double) -> String {
        let side = rel > 0 ? "right" : "left", r = abs(rel)
        return r <= 22.5 ? "Straight ahead" : r <= 67.5 ? "Ahead, to the \(side)" : r <= 112.5 ? "To the \(side)" : r <= 157.5 ? "Behind you, to the \(side)" : "Behind you"
    }

    mutating func add(_ deg: Double, _ dbm: Int) { let p = Turn.part(deg); sum[p] += Double(dbm); count[p] += 1 }
    func done(_ p: Int) -> Bool { count[p] >= each }
    var share: Double { Double(count.map { min($0, each) }.reduce(0, +)) / Double(Turn.parts * each) }
    func value(_ p: Int) -> Double? { count[p] == 0 ? nil : sum[p] / Double(count[p]) }

    /// The direction of the first wave through all sides: one odd reading doesn't turn it.
    var found: Found? {
        guard (0..<Turn.parts).allSatisfy(done) else { return nil }
        let v = (0..<Turn.parts).map { value($0) ?? 0 }, mid = v.reduce(0, +) / Double(Turn.parts)
        var x = 0.0, y = 0.0
        for i in 0..<Turn.parts { let a = (Double(i) + 0.5) * 2 * .pi / Double(Turn.parts); x += (v[i] - mid) * cos(a); y += (v[i] - mid) * sin(a) }
        let high = 2 * hypot(x, y) / Double(Turn.parts)
        return Found(deg: Turn.turned(atan2(y, x) * 180 / .pi), best: Int((mid + high).rounded()), worst: Int((mid - high).rounded()), clear: 2 * high >= Turn.clear)
    }
}

private enum RadarInk {
    static let middle = Color(red: 0.11, green: 0.31, blue: 0.60), edge = Color(red: 0.04, green: 0.12, blue: 0.26)
    static let ring = Color(red: 0.35, green: 0.61, blue: 0.92).opacity(0.55), beam = Color(red: 0.30, green: 0.61, blue: 1)
    static func dot(_ dbm: Int) -> Color {
        [Color(red: 1, green: 0.48, blue: 0.44), Color(red: 1, green: 0.70, blue: 0.25), Color(red: 0.65, green: 0.89, blue: 0.18), Color(red: 0.31, green: 0.84, blue: 0.48)][SignalLevel.of(dbm).rawValue - 1]
    }

    static func disc(_ c: GraphicsContext, _ mid: CGPoint, _ r: CGFloat) {
        c.fill(circle(mid, r), with: .radialGradient(Gradient(colors: [middle, edge]), center: mid, startRadius: 0, endRadius: r))
        for i in 1...4 { c.stroke(circle(mid, r * CGFloat(i) / 4), with: .color(ring), lineWidth: 1) }
    }
    static func circle(_ p: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }
    static func router(_ c: GraphicsContext, _ p: CGPoint) {
        c.fill(circle(p, 19), with: .color(.white))
        c.draw(Text(Image(systemName: "wifi.router")).font(.system(size: 17)).foregroundColor(.blue), at: p)
    }
}

/// Dots around the router, with the turning beam.
struct RadarPicture: View {
    let list: [Blip]
    let tapped: (Blip) -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    static let most = 24

    var body: some View {
        let shown = Array(list.sorted { $0.dbm > $1.dbm }.prefix(Self.most)), angles = Blip.angles(shown)
        GeometryReader { g in
            let r = min(g.size.width, g.size.height) / 2 - 2, mid = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let place = { (b: Blip) -> CGPoint in
                let a = (angles[b.id] ?? 0) * .pi / 180, d = Double(r) * b.distance
                return CGPoint(x: Double(mid.x) + d * sin(a), y: Double(mid.y) - d * cos(a))
            }
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { t in
                Canvas { c, size in
                    let beam: Double? = still ? nil : t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90
                    draw(c, size, mid, r, shown.map { ($0, place($0), angles[$0.id] ?? 0) }, beam)
                }
            }
            .contentShape(Circle())
            .gesture(SpatialTapGesture().onEnded { e in
                let near = shown.min { hypot(place($0).x - e.location.x, place($0).y - e.location.y) < hypot(place($1).x - e.location.x, place($1).y - e.location.y) }
                if let near, hypot(place(near).x - e.location.x, place(near).y - e.location.y) < 26 { tapped(near) }
            })
        }
        .aspectRatio(1, contentMode: .fit).frame(maxWidth: 420).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore).accessibilityLabel("Radar with \(list.count) dots. The list below says the same in words.")
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize, _ mid: CGPoint, _ r: CGFloat, _ dots: [(Blip, CGPoint, Double)], _ beam: Double?) {
        RadarInk.disc(c, mid, r)
        if let beam {
            var turned = c
            turned.translateBy(x: mid.x, y: mid.y); turned.rotate(by: .degrees(beam - 90))
            let light = Gradient(stops: [.init(color: RadarInk.beam.opacity(0), location: 0), .init(color: RadarInk.beam.opacity(0), location: 0.84), .init(color: RadarInk.beam.opacity(0.5), location: 1)])
            turned.fill(RadarInk.circle(.zero, r), with: .conicGradient(light, center: .zero))
        }
        c.draw(Text("near").font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: mid.x, y: mid.y + r * 0.25 - 8))
        c.draw(Text("far").font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: mid.x, y: mid.y + r - 13))
        RadarInk.router(c, mid)
        var used: [CGRect] = [CGRect(x: mid.x - 22, y: mid.y - 20, width: 44, height: 40)]
        used.append(CGRect(x: mid.x - 14, y: mid.y + r * 0.25 - 15, width: 28, height: 14)); used.append(CGRect(x: mid.x - 10, y: mid.y + r - 20, width: 20, height: 14))
        for d in dots { used.append(CGRect(x: d.1.x - 7, y: d.1.y - 7, width: 14, height: 14)) }
        for (b, p, deg) in dots {
            let color = RadarInk.dot(b.dbm), since = beam.map { Turn.turned($0 - deg) / 360 } ?? 1
            c.fill(RadarInk.circle(p, 12), with: .color(color.opacity(0.6 - 0.38 * since)))
            c.fill(RadarInk.circle(p, 7.5), with: .color(RadarInk.edge)); c.fill(RadarInk.circle(p, 5.5), with: .color(color))
        }
        // The weak ones first: they are what one looks for.
        for (b, p, _) in dots.reversed() {
            let text = c.resolve(Text(b.name.count > 15 ? String(b.name.prefix(14)) + "…" : b.name).font(.caption.bold()).foregroundColor(.white)), s = text.measure(in: size)
            // Under the dot, above it, or only in the list when both are taken.
            for y in [p.y + 20, p.y - 20] {
                // Inside the round screen: white on a white card can't be read.
                let far = abs(y - mid.y) + s.height / 2 - 2, half = sqrt(max(0, r * r - far * far)) - s.width / 2 - 2
                if half < 0 { continue }
                let x = min(max(p.x, mid.x - half), mid.x + half)
                let box = CGRect(x: x - s.width / 2 - 1, y: y - s.height / 2, width: s.width + 2, height: s.height)
                if box.minY < 0 || box.maxY > size.height || used.contains(where: { $0.intersects(box) }) { continue }
                used.append(box); c.draw(text, at: CGPoint(x: x, y: y)); break
            }
        }
    }
}

/// A device or a network with its bars.
struct SignalRow: View {
    let name: String
    let dbm: Int
    let trailing: String
    var body: some View {
        HStack(spacing: 14) {
            SignalBars(dbm: dbm)
            Text(name).subtitle("\(SignalLevel.of(dbm).word) · \u{2212}\(abs(dbm)) dBm")
            Spacer()
            Text(trailing).font(.callout).foregroundStyle(.secondary)
        }.foregroundStyle(Color.primary).contentShape(Rectangle())
    }
}

// MARK: - The page

struct RadarPage: View {
    enum Part: String, CaseIterable { case devices = "Devices", find = "Find router", around = "Around you" }
    @State var part = Part.devices

    var body: some View {
        List {
            Section { Picker("Radar", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden() }
            switch part {
            case .devices: DeviceRadar()
            case .find: FindRouter()
            case .around: AroundRadar()
            }
        }
        .navigationTitle("WiFi radar").navigationBarTitleDisplayMode(.inline)
    }
}

/// The own devices around the router, looked at every four seconds.
private struct DeviceRadar: View {
    @EnvironmentObject var app: AppState
    @State private var list: [J]?
    @State private var error: String?
    @State private var open: String?

    var body: some View {
        Section {
            if let list {
                VStack(spacing: 8) {
                    RadarPicture(list: list.map { Blip(id: $0["mac"].string, name: name($0), dbm: $0["signal"].int) }) { open = $0.id }
                    Text(list.isEmpty ? "No device is on this router's WiFi now." : "Middle: your router. Near the edge: weak signal.").font(.footnote).foregroundStyle(.secondary)
                }
            } else if let error { Text(error).foregroundStyle(.secondary) } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .task { while !Task.isCancelled { await look(); try? await Task.sleep(nanoseconds: 4_000_000_000) } }
        .navigationDestination(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) { if let open { DeviceDetail(mac: open) } }
        if let list, !list.isEmpty {
            let weak = list.filter { SignalLevel.of($0["signal"].int) == .weak }
            if !weak.isEmpty {
                Section { Text(weak.count == 1 ? "\(name(weak[0])) is at the edge" : "\(weak.count) devices are at the edge").font(.headline).subtitle("Move them or the router closer, or add an access point. The walk test helps to find the place for it.") }
            }
            Section {
                ForEach(list.sorted { $0["signal"].int < $1["signal"].int }, id: \.radarId) { d in
                    Button { open = d["mac"].string } label: { SignalRow(name: name(d), dbm: d["signal"].int, trailing: bandName(d["band"].string)) }
                }
            }
            Section { Note("Distance from the middle is the signal the router hears, so a wall counts as distance too. The side of a dot means nothing: a router can't tell where a device stands. Devices on other access points are not here.") }
        }
    }

    private func name(_ d: J) -> String { d["name"].text ?? d["mac"].string }
    private func look() async {
        do { list = try await app.api.need("wifi_clients")["clients"].array.filter { $0["signal"].exists }; error = nil }
        catch { if list == nil && !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private extension J { var radarId: String { self["mac"].string } }

/// The networks around, heard by the router when asked.
private struct AroundRadar: View {
    struct Net: Identifiable { let id: String, name: String, dbm: Int, band: String, channel: Int, own: Bool }
    @EnvironmentObject var app: AppState
    @State private var nets: [Net]?
    @State private var band = "2g"
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section {
            if !app.can("wifi") { Text("Not allowed: ask the owner").foregroundStyle(.secondary) }
            else {
                TapRow(busy ? "Listening…" : nets == nil ? "Listen now" : "Listen again") { if !busy { Task { await scan() } } }
                Note("Your router listens for a few seconds; WiFi can pause briefly while it does. iPhone apps can't see the networks around them, so this is what the router hears where it stands.")
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .onAppear { if app.demo && nets == nil { Task { await scan() } } }
        if let nets {
            let bands = ["2g", "5g", "6g"].filter { b in nets.contains { $0.band == b } }
            let list = nets.filter { $0.band == band }.sorted { $0.dbm > $1.dbm }
            Section {
                if bands.isEmpty { Text("No networks heard").foregroundStyle(.secondary) }
                if bands.count > 1 { Picker("Band", selection: $band) { ForEach(bands, id: \.self) { Text(bandName($0)) } }.pickerStyle(.segmented).labelsHidden() }
                if !list.isEmpty {
                    VStack(spacing: 8) {
                        RadarPicture(list: list.map { Blip(id: $0.id, name: $0.name, dbm: $0.dbm) }) { _ in }
                        Text("Middle: your router. Near the edge: weak signal.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let mine = list.first(where: \.own) {
                let near = list.filter { !$0.own && Self.near($0, mine) }
                Section {
                    if near.isEmpty { Text("Your channel is free").font(.headline).subtitle("No other network heard on or next to channel \(mine.channel).") }
                    else {
                        Text(near.count == 1 ? "\(near[0].name) shares your channel" : "\(near.count) networks share your channel").font(.headline)
                            .subtitle("On or next to channel \(mine.channel). Everyone there takes turns, so your WiFi gets slower while they use theirs.")
                        LinkRow("Look for a quieter channel") { ChannelView() }
                    }
                }
            }
            if !list.isEmpty {
                Section { ForEach(list) { n in SignalRow(name: n.name + (n.own ? " (yours)" : ""), dbm: n.dbm, trailing: "channel \(n.channel)") } }
                Section { Note("Distance from the middle is the signal. The side of a dot means nothing: nobody can tell where a network comes from.") }
            }
        }
    }

    private func scan() async {
        busy = true
        defer { busy = false }
        do {
            let radios = try await app.api.post("wifi_scan")["radios"].array
            if !radios.isEmpty && !radios.contains(where: { $0["nets"].exists }) { error = "Update the router for this: it needs Doorman 4.11.0."; return }
            var seen = Set<String>(), all: [Net] = []
            for r in radios {
                let b = r["band"].string
                for (i, n) in r["nets"].array.enumerated() {
                    let s = n["ssid"].string, id = s.isEmpty ? "hidden \(b) \(i)" : "\(s) \(b)"
                    // Strongest first: a name that several access points send is one network.
                    if seen.insert(id).inserted { all.append(Net(id: id, name: s.isEmpty ? "Hidden network" : s, dbm: n["signal"].int, band: b, channel: n["channel"].int, own: n["own"].bool)) }
                }
            }
            nets = all; error = nil
            if !all.contains(where: { $0.band == band }) { band = all.first?.band ?? "2g" }
        } catch { self.error = "Failed: " + error.localizedDescription }
    }

    /// On 2.4 GHz channels overlap; above it 80 MHz blocks are the usual width.
    private static func near(_ x: Net, _ y: Net) -> Bool { x.band == "2g" ? abs(x.channel - y.channel) <= 4 : block(x) == block(y) }
    private static func block(_ n: Net) -> Int {
        n.band == "6g" ? (n.channel - 1) / 16 : n.channel < 100 ? (n.channel - 36) / 16 : n.channel < 149 ? 10 + (n.channel - 100) / 16 : 20 + (n.channel - 149) / 16
    }
}

// MARK: - Find the router

/// The body of the person holding the phone blocks some of the signal, so it
/// is strongest when they face the router. The router says how it hears the phone.
@MainActor private final class Finder: ObservableObject {
    @Published var heading = 0.0
    @Published var turn: Turn?
    @Published var found: Turn.Found?
    @Published var running = false
    @Published var error: String?
    private let motion = CMMotionManager()
    private var task: Task<Void, Never>?
    var able: Bool { motion.isDeviceMotionAvailable }

    func look() {
        guard able, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1 / 20
        // No compass needed, so metal nearby doesn't turn it.
        motion.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical, to: .main) { [weak self] m, _ in
            guard let r = m?.attitude.rotationMatrix else { return }
            // Where the top and the back of the phone point together, so it works lying flat and held up.
            let deg = Turn.turned(atan2(r.m21 - r.m31, r.m22 - r.m32) * 180 / .pi)
            Task { @MainActor in self?.heading = deg }
        }
    }

    func away() { stop(); motion.stopDeviceMotionUpdates() }
    func stop() { task?.cancel(); task = nil; running = false; if found == nil { turn = nil }; UIApplication.shared.isIdleTimerDisabled = false }

    func start(_ at: J) {
        found = nil; error = nil; turn = Turn(each: 2); running = true
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            var missed = 0
            while !Task.isCancelled {
                let from = heading
                let heard = try? await Walk.heard(at)
                if Task.isCancelled { return }
                if let heard, heard.exists, heard["signal"].int < 0 {
                    missed = 0
                    let by = Turn.between(from, heading)
                    if abs(by) < 40 { turn?.add(from + by / 2, heard["signal"].int) }
                } else {
                    missed += 1
                    if missed > 5 { error = "This router doesn't hear the phone. Connect it to this router's own WiFi: with another access point it can't work on an iPhone."; break }
                }
                if let f = turn?.found { found = f; break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            stop()
        }
    }

    /// For the pictures in the demo.
    func demo() {
        var t = Turn(each: 1)
        for i in 0..<Turn.parts {
            let d = Double(i) * 30 + 15, wave = cos((d - 38) * .pi / 180)
            t.add(d, -58 + Int((6 * wave).rounded()))
        }
        turn = t; found = t.found
    }
}

private struct FindRouter: View {
    @EnvironmentObject var app: AppState
    @StateObject private var f = Finder()
    @State private var at: J?
    @State private var why: String?

    var body: some View {
        Section { TurnPicture(turn: f.turn, found: f.found, heading: f.heading).padding(.vertical, 4) }
            .task { if app.demo { f.demo() } else { f.look(); do { at = try await app.api.need("walk", since: "4.10.0") } catch { why = error.localizedDescription } } }
            .onDisappear { f.away() }
        Section {
            VStack(spacing: 4) {
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                Text(sub).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity)
        }
        if f.able || app.demo {
            Section { TapRow(f.running ? "Stop" : f.found != nil ? "Turn again" : "Start") { if f.running { f.stop() } else if let at { f.start(at) } } }
        }
        Section("How it works") {
            Note("Hold the phone in front of you and turn around once, slowly, on the spot. Your body blocks some of the signal, so it is strongest when you face the router. Walls and mirrors can fool it, so take it as a rough direction.")
        }
    }

    private var title: String {
        if !f.able && !app.demo { return "This device can't do this" }
        if let r = f.found { return r.clear ? Turn.words(Turn.between(f.heading, r.deg)) : "No clear direction" }
        if f.running, let t = f.turn { return "Turn slowly… \(Int(t.share * 100))%" }
        return "Where is the router?"
    }

    private var sub: String {
        if !f.able && !app.demo { return "It has no sensor that tells which way it turns." }
        if let r = f.found {
            return r.clear ? "Strongest that way: \u{2212}\(abs(r.best)) dBm. On the other side: \u{2212}\(abs(r.worst)) dBm."
                : "Every side is about the same. The router may be right here, above or below you. Try another spot."
        }
        if f.running { return "Green edge: this side is done. Go on until the circle is full." }
        return f.error ?? why ?? "Tap Start, then turn around once."
    }
}

/// The signal on every side of the person. Up is where the phone points now.
private struct TurnPicture: View {
    let turn: Turn?
    let found: Turn.Found?
    let heading: Double

    var body: some View {
        Canvas { c, size in
            let r = min(size.width, size.height) / 2 - 2, mid = CGPoint(x: size.width / 2, y: size.height / 2), step = 360 / Double(Turn.parts)
            func at(_ deg: Double, _ d: CGFloat) -> CGPoint { let a = (deg - heading) * .pi / 180; return CGPoint(x: mid.x + d * CGFloat(sin(a)), y: mid.y - d * CGFloat(cos(a))) }
            RadarInk.disc(c, mid, r)
            c.fill(Path { p in p.move(to: CGPoint(x: mid.x, y: mid.y - r + 9)); p.addLine(to: CGPoint(x: mid.x - 8, y: mid.y - r + 23)); p.addLine(to: CGPoint(x: mid.x + 8, y: mid.y - r + 23)); p.closeSubpath() }, with: .color(.white))
            if let turn {
                let have = (0..<Turn.parts).compactMap { p in turn.value(p).map { (p, $0) } }
                if have.count > 2 {
                    let low = have.map(\.1).min() ?? 0, span = max(8, (have.map(\.1).max() ?? 0) - low)
                    let shape = Path { p in
                        for (i, h) in have.enumerated() {
                            let q = at((Double(h.0) + 0.5) * step, r * CGFloat(0.3 + 0.5 * (h.1 - low) / span))
                            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                        }
                        p.closeSubpath()
                    }
                    c.fill(shape, with: .color(Color(red: 0.44, green: 0.69, blue: 1).opacity(0.5))); c.stroke(shape, with: .color(Color(red: 0.61, green: 0.80, blue: 1)), lineWidth: 2.5)
                }
                if found == nil {
                    for p in 0..<Turn.parts where turn.done(p) {
                        let a = Double(p) * step - heading - 90
                        c.stroke(Path { $0.addArc(center: mid, radius: r - 3, startAngle: .degrees(a + 1), endAngle: .degrees(a + step - 1), clockwise: false) }, with: .color(.green), lineWidth: 5)
                    }
                }
            }
            if let found, found.clear {
                let q = at(found.deg, r * 0.8)
                c.stroke(Path { $0.move(to: mid); $0.addLine(to: q) }, with: .color(.white), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [9, 8]))
                RadarInk.router(c, q)
            }
            c.fill(RadarInk.circle(mid, 8), with: .color(.white))
            c.draw(Text("You").font(.caption.bold()).foregroundColor(.white), at: CGPoint(x: mid.x, y: mid.y + 21))
        }
        .aspectRatio(1, contentMode: .fit).frame(maxWidth: 420).frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}
