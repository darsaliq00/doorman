import SwiftUI

// The pictures of the WiFi walk test: the live meter, the measuring screen, the rooms and the house map.

/// The four steps of a WiFi signal: one word, one colour and one number of bars everywhere.
enum SignalLevel: Int, CaseIterable {
    case weak = 1, fair, good, best
    static let steps = [-72, -66, -58]
    /// The scale of the meter, with those steps in between.
    static let ends: [Double] = [-90, -72, -66, -58, -30]
    static func of(_ dbm: Int) -> SignalLevel { dbm >= -58 ? .best : dbm >= -66 ? .good : dbm >= -72 ? .fair : .weak }
    /// What a signal is enough for, judged by the signal alone.
    static let uses: [(name: String, need: Int)] = [("Browsing", -78), ("Video calls", -70), ("4K video", -66), ("Gaming", -66)]

    var word: String { ["Weak", "Fair", "Good", "Very good"][rawValue - 1] }
    var color: Color {
        switch self {
        case .best: return Color(red: 0.18, green: 0.49, blue: 0.20)
        case .good: return .green
        case .fair: return .orange
        case .weak: return .red
        }
    }
}

/// 0 to 1 on the scale of the meter and the bars (-90 to -30 dBm).
func signalPart(_ dbm: Double) -> Double { min(max((dbm + 90) / 60, 0), 1) }

/// Four bars like on a phone.
struct SignalBars: View {
    let dbm: Int?
    var size: CGFloat = 20
    var body: some View {
        let l = dbm.map { SignalLevel.of($0) }
        HStack(alignment: .bottom, spacing: size * 0.1) {
            ForEach(1..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: size * 0.07).fill(i <= (l?.rawValue ?? 0) ? l!.color : Color.gray.opacity(0.3))
                    .frame(width: size * 0.19, height: size * (0.1 + 0.225 * CGFloat(i)))
            }
        }.frame(height: size, alignment: .bottom).accessibilityHidden(true)
    }
}

/// The half circle with a needle.
struct SignalGauge: View {
    let dbm: Int?

    var body: some View {
        GeometryReader { g in
            let r = min(g.size.width / 2 - 24, g.size.height - 44), c = CGPoint(x: g.size.width / 2, y: r + 16)
            ZStack {
                ForEach(SignalLevel.allCases, id: \.rawValue) { l in
                    let on = dbm.map { SignalLevel.of($0) == l } ?? false
                    Path { p in
                        p.addArc(center: c, radius: r, startAngle: .degrees(180 + 180 * signalPart(SignalLevel.ends[l.rawValue - 1]) + 0.8),
                                 endAngle: .degrees(180 + 180 * signalPart(SignalLevel.ends[l.rawValue]) - 0.8), clockwise: false)
                    }.stroke(l.color.opacity(on ? 1 : 0.35), lineWidth: on ? 24 : 14)
                }
                if let dbm {
                    Image(systemName: "arrowtriangle.up.fill").font(.system(size: 18)).foregroundStyle(Color.primary)
                        .offset(y: -(r - 30)).rotationEffect(.degrees(180 * signalPart(Double(dbm)) - 90)).position(c)
                        .animation(.easeOut(duration: 0.5), value: dbm)
                }
                VStack(spacing: 0) {
                    Text(dbm.map { "\u{2212}\(abs($0))" } ?? "\u{2013}").font(.system(size: 46, weight: .bold)).monospacedDigit()
                    Text("dBm").font(.footnote).foregroundStyle(.secondary)
                }.position(x: c.x, y: c.y - 30)
                Text("Weak").font(.caption).foregroundStyle(.secondary).position(x: c.x - r, y: c.y + 18)
                Text("Very good").font(.caption).foregroundStyle(.secondary).position(x: c.x + r - 8, y: c.y + 18)
            }
        }
        .frame(height: 190)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dbm.map { "Signal \($0) dBm, \(SignalLevel.of($0).word)" } ?? "No signal value")
    }
}

/// One line with three marks at the left, newest at the right.
struct TraceLine: View {
    let list: [Double]
    let from: String
    /// Fixed ends of the scale; nil starts at 0 and grows with the values.
    var scale: ClosedRange<Double>?

    private var ends: ClosedRange<Double> {
        if let scale { return scale }
        let m = max(list.max() ?? 0, 10), p = pow(10, floor(log10(m)))
        return 0...(([1.0, 2, 5, 10].first { $0 * p >= m } ?? 10) * p)
    }

    var body: some View {
        let e = ends
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                VStack(alignment: .trailing) {
                    Text(mark(e.upperBound)); Spacer(); Text(mark((e.lowerBound + e.upperBound) / 2)); Spacer(); Text(mark(e.lowerBound))
                }.font(.caption2).foregroundStyle(.secondary)
                GeometryReader { g in
                    let y = { (v: Double) -> CGFloat in g.size.height * CGFloat(1 - (min(max(v, e.lowerBound), e.upperBound) - e.lowerBound) / (e.upperBound - e.lowerBound)) }
                    let x = { (i: Int) -> CGFloat in list.count < 2 ? g.size.width : g.size.width * CGFloat(i) / CGFloat(list.count - 1) }
                    Path { p in for k in 0..<3 { let h = g.size.height * CGFloat(k) / 2; p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: g.size.width, y: h)) } }.stroke(Color.gray.opacity(0.25))
                    Path { p in for (i, v) in list.enumerated() { let q = CGPoint(x: x(i), y: y(v)); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } } }
                        .stroke(Color.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    if let last = list.last { Circle().fill(Color.blue).frame(width: 9, height: 9).position(x: x(list.count - 1), y: y(last)) }
                }
            }.frame(height: 90)
            HStack { Text(from); Spacer(); Text("now") }.font(.caption2).foregroundStyle(.secondary).padding(.leading, 30)
        }.accessibilityHidden(true)
    }

    private func mark(_ v: Double) -> String { (v < 0 ? "\u{2212}" : "") + String(format: "%.0f", abs(v)) }
}

/// The signal right here. iOS doesn't tell apps, so the router says how it hears this phone, every two seconds.
struct LiveMeter: View {
    let at: J
    @EnvironmentObject var app: AppState
    @State private var now: J?
    @State private var past: [Int] = []
    @State private var why: String?

    var body: some View {
        let dbm = now.flatMap { $0.exists ? $0["signal"].int : nil }
        Section {
            VStack(spacing: 4) {
                SignalGauge(dbm: dbm)
                Text(title(dbm)).font(.title3.bold()).multilineTextAlignment(.center)
                Text(sub)
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity)
        }
        .task { while !Task.isCancelled { await look(); try? await Task.sleep(nanoseconds: 2_000_000_000) } }
        if let dbm {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Last minute").font(.subheadline.bold())
                    Text(trend).font(.footnote).foregroundStyle(.secondary)
                    TraceLine(list: past.map(Double.init), from: "1 min ago", scale: -90...(-30))
                }
            }
            Section("The signal here is enough for") {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                    ForEach(SignalLevel.uses, id: \.name) { u in
                        Label(u.name, systemImage: dbm >= u.need ? "checkmark" : "xmark").font(.callout).foregroundStyle(dbm >= u.need ? Color.primary : Color.secondary)
                            .accessibilityLabel(u.name + (dbm >= u.need ? ": enough" : ": not enough"))
                    }
                }
            }
        }
    }

    private func title(_ dbm: Int?) -> String {
        if let dbm { return SignalLevel.of(dbm).word }
        if let why { return why }
        return now == nil ? "Listening…" : "Through another access point"
    }

    private var sub: String {
        guard let now, why == nil else { return "Then walk through the house" }
        return now.exists ? bandName(now["band"].string) + " · channel \(now["channel"].int)" : "This router can't hear the phone here. Measuring the speed still works."
    }

    private var trend: String {
        guard past.count >= 6 else { return "Start walking" }
        let by = (past.suffix(2).reduce(0, +) - past.prefix(2).reduce(0, +)) / 2
        return by > 4 ? "Getting better: \(by) dB up" : by < -4 ? "Getting weaker: \(-by) dB down" : "About the same"
    }

    private func look() async {
        if app.demo {
            let v = [-71, -69, -66, -64, -61, -60, -57, -55, -54]
            past = v; now = J(["signal": -54, "band": "5g", "channel": 36] as [String: Any]); return
        }
        do {
            let h = try await Walk.heard(at)
            now = h; why = nil
            if h.exists { past.append(h["signal"].int); if past.count > 30 { past.removeFirst() } } else { past = [] }
        } catch { if !Task.isCancelled { why = "Connect this phone to your WiFi"; now = nil; past = [] } }
    }
}

/// What is on screen while a room is measured.
struct MeasureProgress: View {
    let room: String
    @ObservedObject var state: WalkProgress
    let cancel: () -> Void

    private var wait: String {
        if state.part >= 1 { return "Almost done…" }
        if state.part <= 0 { return "Stand still…" }
        return "Stand still… " + plural(max(1, Int(ceil((1 - state.part) * 4))), "second") + " left"
    }

    var body: some View {
        Section {
            VStack(spacing: 14) {
                Text(room).font(.title3.bold())
                ZStack {
                    Circle().stroke(Color.accentColor.opacity(0.18), lineWidth: 15)
                    Circle().trim(from: 0, to: state.part).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 15, lineCap: .round)).rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: state.part)
                    VStack {
                        Text("from the router").font(.footnote).foregroundStyle(.secondary)
                        Text(state.speeds.last.map { String(format: "%.0f", $0) } ?? "…").font(.system(size: 50, weight: .bold)).monospacedDigit()
                        Text("Mbps").font(.footnote).foregroundStyle(.secondary)
                    }
                }.frame(width: 220, height: 220)
                Text(wait).font(.headline)
            }.frame(maxWidth: .infinity).padding(.vertical, 8)
        }
        Section { VStack(alignment: .leading, spacing: 6) { Text("Speed while measuring").font(.subheadline.bold()); TraceLine(list: state.speeds, from: "start") } }
        Section { Button("Cancel", role: .cancel, action: cancel) }
    }
}

/// How far a measurement is.
@MainActor final class WalkProgress: ObservableObject {
    @Published var part = 0.0
    @Published var speeds: [Double] = []
    func reset() { part = 0; speeds = [] }
}

/// One room with its bars, speed, and how it was last time.
struct RoomRow: View {
    let r: WalkRoom
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { SignalBars(dbm: r.signal); Text(r.name).font(.headline); Spacer(); Text(String(format: "%.0f Mbps", r.mbps)).font(.callout.bold()).monospacedDigit() }
            if let s = r.signal {
                GeometryReader { g in
                    ZStack(alignment: .leading) { Capsule().fill(Color.gray.opacity(0.2)); Capsule().fill(SignalLevel.of(s).color).frame(width: max(8, g.size.width * signalPart(Double(s)))) }
                }.frame(height: 8)
            }
            Text(r.word + (r.signal.map { " · \u{2212}\(abs($0)) dBm" } ?? "") + (r.band.isEmpty ? " · through another access point" : " · " + r.band) + change).font(.footnote).foregroundStyle(.secondary)
        }.foregroundStyle(Color.primary).contentShape(Rectangle())
    }

    private var change: String {
        guard let s = r.signal, let b = r.beforeSignal else { return r.before.map { "\nBefore: " + $0 } ?? "" }
        return s - b > 2 ? "\n▲ \(s - b) dB better than last time" : s - b < -2 ? "\n▼ \(b - s) dB weaker than last time" : "\nSame as last time"
    }
}

/// How many rooms are good, and which is the weakest.
struct RoomsSummary: View {
    let rooms: [WalkRoom]
    var body: some View {
        let known = rooms.filter { $0.signal != nil }
        if let low = known.min(by: { $0.signal! < $1.signal! }) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(known.filter { $0.signal! >= -66 }.count) of \(known.count)").font(.title.bold())
                Text("rooms with good WiFi · weakest: \(low.name)").font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 2) { ForEach(known) { r in RoundedRectangle(cornerRadius: 4).fill(SignalLevel.of(r.signal!).color).frame(height: 9) } }.padding(.top, 6).accessibilityHidden(true)
            }
        }
    }
}

// MARK: - House map

/// Where a room is on the map, in cells.
struct PlanBox: Codable, Equatable {
    var x: Int, y: Int, w: Int, h: Int
    /// Which floor, the lowest is 0. Not there in plans from before there were floors.
    var level: Int?
    var floor: Int { level ?? 0 }
    func hits(_ o: PlanBox) -> Bool { floor == o.floor && x < o.x + o.w && o.x < x + w && y < o.y + o.h && o.y < y + h }
    var inside: Bool { x >= 0 && y >= 0 && w >= 2 && h >= 2 && x + w <= HousePlan.cols && y + h <= HousePlan.rows }
    var cx: Double { Double(x) + Double(w) / 2 }
    var cy: Double { Double(y) + Double(h) / 2 }
}

/// The rooms and the router, as the person put them. No view here, only the rules.
struct HousePlan: Codable, Equatable {
    static let cols = 6, rows = 24
    var boxes: [String: PlanBox] = [:]
    var routerX: Double?
    var routerY: Double?
    var levels: [String]?
    var routerLevel: Int?

    static let ground = "Ground floor", most = 6
    /// One floor up or down counts like this many cells: a ceiling takes more than a wall.
    static let ceiling = 4.0
    /// The names of the floors, the lowest first.
    var floors: [String] { levels.flatMap { $0.isEmpty ? nil : $0 } ?? [Self.ground] }
    var routerFloor: Int { min(routerLevel ?? 0, floors.count - 1) }

    @MainActor static func key(_ app: AppState) -> String { "walkmap_" + app.currentId }
    @MainActor static func stored(_ app: AppState) -> HousePlan {
        if app.demo { return Demo.plan }
        return UserDefaults.standard.data(forKey: key(app)).flatMap { try? JSONDecoder().decode(HousePlan.self, from: $0) } ?? HousePlan()
    }

    /// Rooms without a place go into the first free one.
    mutating func fit(_ names: [String]) {
        var ok: [String: PlanBox] = [:]
        for n in names { if var b = boxes[n], b.inside { b.level = min(max(b.floor, 0), floors.count - 1); if !ok.values.contains(where: { $0.hits(b) }) { ok[n] = b } } }
        for n in names where ok[n] == nil {
            if let b = Self.free(Array(ok.values), PlanBox(x: 0, y: 0, w: 3, h: 3)) { ok[n] = b }
        }
        boxes = ok
    }

    private static func free(_ have: [PlanBox], _ b: PlanBox) -> PlanBox? {
        for y in 0...(rows - b.h) {
            for x in 0...(cols - b.w) {
                var t = b
                t.x = x; t.y = y
                if !have.contains(where: { $0.hits(t) }) { return t }
            }
        }
        return nil
    }

    func bottom(_ floor: Int) -> Int { boxes.values.filter { $0.floor == floor }.map { $0.y + $0.h }.max() ?? 3 }
    func has(_ room: String, on floor: Int) -> Bool { boxes[room]?.floor == floor }

    /// "Bedroom, 1st floor"; only the room in a home with one floor.
    func full(_ room: String) -> String {
        guard floors.count > 1, let b = boxes[room], floors.indices.contains(b.floor) else { return room }
        return room + ", " + floors[b.floor]
    }

    /// To another floor, into its first free place. False when that is full.
    mutating func move(_ name: String, toFloor floor: Int) -> Bool {
        guard var b = boxes[name] else { return false }
        b.level = floor
        guard let to = Self.free(boxes.filter { $0.key != name }.map(\.value), b) else { return false }
        boxes[name] = to
        return true
    }
    mutating func addFloor(_ name: String, below: Bool) {
        if !below { levels = floors + [name]; return }
        let router = routerFloor
        levels = [name] + floors
        routerLevel = router + 1
        boxes = boxes.mapValues { var b = $0; b.level = b.floor + 1; return b }
    }
    mutating func rename(_ floor: Int, _ name: String) { var l = floors; l[floor] = name; levels = l }

    /// Its rooms go to the floor below, or above when it was the lowest. False when they don't fit, or it is the only one.
    mutating func removeFloor(_ floor: Int) -> Bool {
        if floors.count < 2 { return false }
        let to = floor > 0 ? floor - 1 : 1
        var p = self
        for n in boxes.keys.sorted() where boxes[n]?.floor == floor { if !p.move(n, toFloor: to) { return false } }
        func down(_ f: Int) -> Int { f > floor ? f - 1 : f }
        p.routerLevel = down(routerFloor == floor ? to : routerFloor)
        p.boxes = p.boxes.mapValues { var b = $0; b.level = down(b.floor); return b }
        var l = floors
        l.remove(at: floor)
        p.levels = l
        self = p
        return true
    }

    /// Moved or resized. Dropped on one other room they change places; false when it doesn't fit.
    mutating func move(_ name: String, to b: PlanBox) -> Bool {
        guard b.inside, let old = boxes[name] else { return false }
        let hit = boxes.filter { $0.key != name && $0.value.hits(b) }
        if hit.isEmpty { boxes[name] = b; return true }
        guard hit.count == 1, let o = hit.first, b.w == old.w, b.h == old.h else { return false }
        boxes[name] = o.value; boxes[o.key] = old
        return true
    }

    /// The room for one more access point: near the weak rooms, but where the signal is
    /// still good, and not where the router already is. nil without weak rooms or a router.
    func best(_ rooms: [WalkRoom]) -> String? {
        guard let rx = routerX, let ry = routerY else { return nil }
        let weak = rooms.filter(\.weak).compactMap { boxes[$0.name] }
        if weak.isEmpty { return nil }
        let can = rooms.filter { r in
            guard let b = boxes[r.name], r.signal != nil, !r.weak else { return false }
            return !(b.floor == routerFloor && rx >= Double(b.x) && rx < Double(b.x + b.w) && ry >= Double(b.y) && ry < Double(b.y + b.h))
        }
        let good = can.filter { ($0.signal ?? -100) >= -66 }
        func far(_ r: WalkRoom) -> Double { let b = boxes[r.name]!; return weak.map { hypot($0.cx - b.cx, $0.cy - b.cy) + Self.ceiling * Double(abs($0.floor - b.floor)) }.max() ?? 0 }
        return (good.isEmpty ? can : good).min { far($0) < far($1) }?.name
    }
}

struct HouseMapView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var rooms: [WalkRoom] = []
    @State private var plan = HousePlan()
    @State private var edit = false
    @State private var picture: URL?
    @State private var floor = 0

    var body: some View {
        let best = plan.best(rooms), weak = rooms.filter(\.weak).map { plan.full($0.name) }.joined(separator: ", "), many = plan.floors.count > 1
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if rooms.isEmpty { Text("Measure a few rooms with the walk test first.").foregroundStyle(.secondary) }
                else {
                    if edit { Note("Drag the rooms to where they are in your home, and the router to its place. Drag a corner to make a room bigger. A room dropped on another one changes places with it." + (many ? " Tap a room to put it on another floor." : " More than one floor? Tap Floors.")) }
                    else if plan.routerX == nil { hint("Put the rooms in their places", "The phone can't know how your home is built. Tap Move rooms, and drag the rooms and the router.") }
                    FloorPicker(names: plan.floors, floor: $floor)
                    HouseMapPicture(rooms: rooms, plan: $plan, best: edit ? nil : best, edit: edit, floor: floor, tapped: { if many { pickFloor($0) } }) { keep() }
                        .padding(10).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    if !rooms.contains(where: { plan.has($0.name, on: floor) }) { Note("No room is on this floor yet. " + (edit ? "Go to another floor, tap a room there, and pick this one." : "Tap Move rooms to put some here.")) }
                    if many && plan.routerX != nil && floor != plan.routerFloor { Note("The router is on: \(plan.floors[plan.routerFloor]).") }
                    if !edit && plan.routerX != nil {
                        if weak.isEmpty { hint("No weak rooms", "No access point needed for the rooms you measured.") }
                        else if let best { hint("Weak: " + weak, "An access point or mesh router fits in \(plan.full(best)): closest to the weak rooms with a signal that still reaches it well.") }
                        else { hint("Weak: " + weak, "Measure the rooms in between too, to see where an access point fits.") }
                        Note("Blue: your router. Dashed circle: a good place for one more access point, worked out from the rooms you measured. Walls and floors in between can change it, so measure again after you put one there.")
                    }
                    if edit {
                        Button { if plan.routerX == nil { plan.routerX = 3; plan.routerY = 0.8 }; keep(); edit = false } label: { Text("Done").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).controlSize(.large)
                        if many && floor != plan.routerFloor {
                            Button { plan.routerX = 3; plan.routerY = 0.8; plan.routerLevel = floor; keep() } label: { Text("Router is on this floor").frame(maxWidth: .infinity) }.buttonStyle(.bordered).controlSize(.large)
                        }
                    } else {
                        HStack {
                            Button { edit = true } label: { Text("Move rooms").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                            Button { share(best) } label: { Text("Share picture").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                        }.controlSize(.large)
                    }
                    Button { floors() } label: { Text("Floors").frame(maxWidth: .infinity) }.buttonStyle(.bordered).controlSize(.large)
                }
            }.padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .page("House map", ui)
        .onAppear { load() }
    }

    private func hint(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(title).font(.headline); Text(text).font(.footnote).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func load() {
        rooms = RoomRadar.onMap(app)
        plan = HousePlan.stored(app)
        plan.fit(rooms.map(\.name))
        floor = plan.routerFloor
    }

    private func pickFloor(_ room: String) {
        let now = plan.boxes[room]?.floor ?? 0
        ui.choose("On which floor is \(room)?", plan.floors.map { Option($0) }, now: now) { i in
            if i == now { return }
            if plan.move(room, toFloor: i) { floor = i; keep() } else { app.show("No room there") }
        }
    }

    private func floors() {
        let name = plan.floors[floor], up = ["1st floor", "2nd floor", "3rd floor", "4th floor", "5th floor"], down = ["Basement", "Basement 2"]
        var does: [(String, () -> Void)] = []
        if plan.floors.count < HousePlan.most {
            does.append(("Add a floor above", { named("Name of the new floor", up.first { !plan.floors.contains($0) } ?? "") { plan.addFloor($0, below: false); floor = plan.floors.count - 1 } }))
            does.append(("Add a floor below", { named("Name of the new floor", down.first { !plan.floors.contains($0) } ?? "") { plan.addFloor($0, below: true); floor = 0 } }))
        }
        does.append(("Rename: " + name, { named("Name of this floor", name) { plan.rename(floor, $0) } }))
        if plan.floors.count > 1 {
            does.append(("Remove: " + name, {
                ui.ask("Remove \(name)?", "Its rooms go to \(plan.floors[floor > 0 ? floor - 1 : 1]). Nothing you measured is lost.", "Remove", danger: true) {
                    let old = floor
                    floor = max(old - 1, 0)
                    if plan.removeFloor(old) { keep() } else { floor = old; app.show("Its rooms don't fit on the other floor") }
                }
            }))
        }
        ui.choose("Floors", does.map { Option($0.0) }) { does[$0].1() }
    }

    private func named(_ title: String, _ now: String, _ save: @escaping (String) -> Void) {
        ui.form(title, [Field("Name", now)]) { v in
            let t = String(v[0].trimmingCharacters(in: .whitespaces).prefix(24))
            if t.isEmpty || (t == now && plan.floors.contains(t)) { return }
            if plan.floors.contains(t) { app.show("There is a floor with this name"); return }
            save(t); keep()
        }
    }
    private func keep() { if !app.demo { UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: HousePlan.key(app)) } }

    private func share(_ best: String?) {
        let sheet = VStack(alignment: .leading, spacing: 12) {
            Text("WiFi at home").font(.title2.bold())
            // The highest floor on top, like in the house. Empty ones are left out.
            ForEach(plan.floors.indices.reversed().filter { f in rooms.contains { plan.has($0.name, on: f) } }, id: \.self) { f in
                if plan.floors.count > 1 { Text(plan.floors[f]).font(.headline).foregroundStyle(.secondary) }
                HouseMapPicture(rooms: rooms, plan: .constant(plan), best: best, edit: false, floor: f, tapped: { _ in }) {}.frame(width: 360)
            }
        }.padding(16).background(Color.white).environment(\.colorScheme, .light)
        let r = ImageRenderer(content: sheet)
        r.scale = 3
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WiFi house map.png")
        guard let data = r.uiImage?.pngData(), (try? data.write(to: url)) != nil else { app.show("The picture could not be made"); return }
        ui.sheetOnly { SheetShare(url: url) }
    }
}

/// The floors side by side, the lowest first. Nothing in a home with one. [add]: what stands after each name.
struct FloorPicker: View {
    let names: [String]
    @Binding var floor: Int
    var add: (Int) -> String = { _ in "" }
    var body: some View {
        if names.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(names.indices, id: \.self) { i in
                        Button { floor = i } label: {
                            Text(names[i] + add(i)).font(.subheadline.bold()).foregroundStyle(i == floor ? Color.white : Color.primary)
                                .padding(.horizontal, 14).padding(.vertical, 8).background(i == floor ? Color.accentColor : Color.gray.opacity(0.2), in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(i == floor ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// The rooms themselves, and in [edit] what the finger does with them.
struct HouseMapPicture: View {
    let rooms: [WalkRoom]
    @Binding var plan: HousePlan
    let best: String?
    let edit: Bool
    let floor: Int
    let tapped: (String) -> Void
    let changed: () -> Void
    @State private var held: String?
    @State private var shown: PlanBox?

    private var rowsShown: Int { edit ? min(plan.bottom(floor) + 3, HousePlan.rows) : plan.bottom(floor) }

    var body: some View {
        GeometryReader { g in
            let cell = g.size.width / CGFloat(HousePlan.cols)
            ZStack(alignment: .topLeading) {
                if edit {
                    Path { p in
                        for i in 0...HousePlan.cols { p.move(to: CGPoint(x: CGFloat(i) * cell, y: 0)); p.addLine(to: CGPoint(x: CGFloat(i) * cell, y: g.size.height)) }
                        for i in 0...rowsShown { p.move(to: CGPoint(x: 0, y: CGFloat(i) * cell)); p.addLine(to: CGPoint(x: g.size.width, y: CGFloat(i) * cell)) }
                    }.stroke(Color.gray.opacity(0.25))
                }
                ForEach(rooms) { r in
                    if let saved = plan.boxes[r.name], saved.floor == floor {
                        let b = held == r.name ? shown ?? saved : saved
                        tile(r, b, cell).zIndex(held == r.name ? 1 : 0)
                            .gesture(drag(r.name, saved, cell), including: edit ? .all : .none)
                    }
                }
                if plan.routerFloor == floor && (edit || plan.routerX != nil) {
                    badge(true).position(x: CGFloat(plan.routerX ?? 3) * cell, y: CGFloat(plan.routerY ?? 0.8) * cell).zIndex(2)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("map")).onChanged { v in
                            plan.routerX = min(max(Double(v.location.x / cell), 0.4), Double(HousePlan.cols) - 0.4)
                            plan.routerY = min(max(Double(v.location.y / cell), 0.4), Double(plan.bottom(floor)) - 0.4)
                        }.onEnded { _ in changed() }, including: edit ? .all : .none)
                }
                if let best, let b = plan.boxes[best], b.floor == floor { badge(false).position(x: CGFloat(b.x + b.w) * cell - 25, y: CGFloat(b.cy) * cell + 4) }
            }.coordinateSpace(name: "map")
        }.aspectRatio(CGFloat(HousePlan.cols) / CGFloat(max(rowsShown, 1)), contentMode: .fit)
    }

    private func tile(_ r: WalkRoom, _ b: PlanBox, _ cell: CGFloat) -> some View {
        let c = r.signal.map { SignalLevel.of($0).color } ?? Color.gray
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10).fill(c.opacity(0.25))
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name).font(.subheadline.bold()).lineLimit(1)
                if r.mbps > 0 { Text(String(format: "%.0f Mbps", r.mbps)).font(.caption) }
                Spacer(minLength: 0)
                if CGFloat(b.h) * cell > 90 { HStack(spacing: 6) { SignalBars(dbm: r.signal, size: 16); Text(r.word).font(.caption).lineLimit(1) } }
            }.padding(8)
            if edit { Circle().fill(Color.accentColor).frame(width: 10, height: 10).padding(5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing) }
        }
        .foregroundStyle(Color.primary)
        .overlay { if held == r.name { RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 2.5) } }
        .frame(width: CGFloat(b.w) * cell - 3, height: CGFloat(b.h) * cell - 3)
        .contentShape(Rectangle())
        .offset(x: CGFloat(b.x) * cell + 1.5, y: CGFloat(b.y) * cell + 1.5)
    }

    private func drag(_ name: String, _ from: PlanBox, _ cell: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("map")).onChanged { v in
            let dx = Int((v.translation.width / cell).rounded()), dy = Int((v.translation.height / cell).rounded())
            let corner = CGPoint(x: CGFloat(from.x + from.w) * cell, y: CGFloat(from.y + from.h) * cell)
            var b = from
            if v.startLocation.x > corner.x - 32 && v.startLocation.y > corner.y - 32 {
                b.w = min(max(from.w + dx, 2), HousePlan.cols - from.x); b.h = min(max(from.h + dy, 2), max(2, rowsShown - from.y))
            } else {
                b.x = min(max(from.x + dx, 0), HousePlan.cols - from.w); b.y = min(max(from.y + dy, 0), max(0, rowsShown - from.h))
            }
            held = name; shown = b
        }.onEnded { v in
            if let b = shown, b != from, plan.move(name, to: b) { changed() }
            if shown == from && hypot(v.translation.width, v.translation.height) < 10 { tapped(name) }
            held = nil; shown = nil
        }
    }

    private func badge(_ router: Bool) -> some View {
        Image(systemName: "wifi.router").font(.system(size: 17)).foregroundStyle(router ? Color.white : Color.blue).frame(width: 38, height: 38)
            .background(router ? Color.blue : Color(.systemBackground), in: Circle())
            .overlay { if !router { Circle().stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4])) } }
            .accessibilityLabel(router ? "Your router" : "A good place for an access point")
    }
}
