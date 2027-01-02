import SwiftUI

// The room radar: in which room is a phone, and who is that stranger on the
// WiFi? The comparing happens on the router (rooms.uc), only while a page here
// is open. A room, never a spot; for the owner only.

/// One device as the router places it now.
struct Here: Identifiable, Equatable {
    let mac: String, name: String, signal: Int, band: String, stranger: Bool, firstSeen: Int
    let room: String?, or: String?, outside: Bool, likely: Bool
    var id: String { mac }

    init(_ j: J) {
        mac = j["mac"].string; name = j["name"].string; signal = j["signal"].int; band = bandName(j["band"].string)
        stranger = j["stranger"].bool; firstSeen = j["first_seen"].int
        room = j["room"].text; or = j["or"].text; outside = j["outside"].bool; likely = j["likely"].bool
    }

    var label: String { !name.isEmpty ? name : stranger ? "Unknown device" : mac }
    var place: String { outside ? "Outside or far away" : room ?? "Can't tell" }
    /// With the floor, in a home with more than one.
    func place(_ p: HousePlan) -> String { !outside ? room.map { p.full($0) } ?? place : place }
    var how: String {
        if room == nil && !outside { return "" }
        if likely { return "likely" }
        return or.map { "maybe \($0)" } ?? "not sure"
    }
    var dbm: String { "\u{2212}\(abs(signal)) dBm" }
}

enum RoomRadar {
    static let since = "4.11.0"
    @MainActor private static func key(_ app: AppState) -> String { "taught_" + app.currentId }

    /// For the map: the walk test's rooms and the taught ones share it.
    @MainActor static func keep(_ app: AppState, _ rooms: [J]) {
        if app.demo { return }
        var out: [String: Int] = [:]
        for r in rooms { out[r["name"].string] = r["signal"].exists ? r["signal"].int : r["level"].exists ? r["level"].int : -70 }
        UserDefaults.standard.set(out, forKey: key(app))
    }

    /// The rooms measured in the walk test, and the ones only the room radar knows: those have no speed.
    @MainActor static func onMap(_ app: AppState) -> [WalkRoom] {
        let have = WalkRoom.stored(app)
        if app.demo { return have }
        let taught = UserDefaults.standard.dictionary(forKey: key(app)) as? [String: Int] ?? [:]
        let more = taught.keys.sorted().filter { n in !have.contains { $0.name == n } }
        return have + more.map { WalkRoom(name: $0, signal: taught[$0], band: "", mbps: 0) }
    }

    /// When a device is usually here, from the minutes online in each hour of the last days.
    static func usual(_ days: [[Int]]) -> String {
        if days.count < 2 { return "Too new to say" }
        let on: [Bool] = (0..<24).map { h in days.reduce(0) { $0 + $1[h] } >= 20 * days.count }
        if !on.contains(false) { return "All day" }
        var best = 0, from = 0
        for s in 0..<24 where on[s] && !on[(s + 23) % 24] {
            var n = 0
            while on[(s + n) % 24] { n += 1 }
            if n > best { best = n; from = s }
        }
        return best == 0 ? "No regular time" : String(format: "%02d:00 to %02d:00", from, (from + best) % 24)
    }

    static func warmth(_ v: Double) -> String { v >= 85 ? "Hot, it sounds right here" : v >= 65 ? "Warm" : v >= 40 ? "Lukewarm" : "Cold" }

    /// Things that are carried around; a lamp stays where it is.
    static func moves(_ d: Device?) -> Bool {
        guard let d else { return true }
        return [.phone, .tablet, .laptop, .watch, .other].contains(DeviceTypes.of(d).kind)
    }
}

// MARK: - Who is where

struct RoomRadarView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var rooms: [J]?
    @State private var here: [Here] = []
    @State private var known: [String: Device] = [:]
    @State private var plan = HousePlan()
    @State private var floor: Int?
    @State private var error: String?
    @State private var open: Here?
    @State private var still = false

    var body: some View {
        List {
            if let rooms { page(rooms) }
            else if let error { Text(error).foregroundStyle(.secondary) }
            else { ProgressView().frame(maxWidth: .infinity) }
        }
        .page("Room radar", ui)
        .navigationDestination(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) {
            if let open { if open.stranger { StrangerView(mac: open.mac) } else { DeviceDetail(mac: open.mac) } }
        }
        .task {
            if let l = try? await app.api.get("list") { for j in l["devices"].array { let d = Device(j: j); known[d.mac] = d } }
            while !Task.isCancelled { await look(); try? await Task.sleep(nanoseconds: 6_000_000_000) }
        }
    }

    @ViewBuilder private func page(_ rooms: [J]) -> some View {
        let strangers = here.filter(\.stranger), rest = here.filter { !$0.stranger }
        let moving = rest.filter { RoomRadar.moves(known[$0.mac]) }, staying = rest.filter { !RoomRadar.moves(known[$0.mac]) }
        if rooms.count < 2 {
            Section {
                Text(rooms.isEmpty ? "Teach the rooms first" : "Teach one more room").font(.headline).subtitle("Walk around in each room once with this phone. After that the router can tell which room a phone is in.")
                LinkRow("Teach the rooms") { TeachView() }
            }
        } else {
            let now = min(floor ?? plan.routerFloor, plan.floors.count - 1)
            Section {
                FloorPicker(names: plan.floors, floor: Binding(get: { now }, set: { floor = $0 })) { f in
                    let n = (strangers + moving).filter { h in !h.outside && h.room.map { plan.has($0, on: f) } == true }.count
                    return n > 0 ? " · \(n)" : ""
                }
                RoomsPicture(rooms: RoomRadar.onMap(app).filter { plan.has($0.name, on: now) }, plan: plan, floor: now, list: strangers + moving) { open = $0 }.padding(.vertical, 4)
            }
        }
        if !strangers.isEmpty {
            Section {
                Text(strangers.count == 1 ? "1 device you don't know" : "\(strangers.count) devices you don't know").font(.headline).foregroundStyle(.red)
                    .subtitle("No name, and new or hiding who it is. Often it is something of your own.")
                ForEach(strangers) { h in row(h, "Who is it?") }
            }
        }
        if !moving.isEmpty { Section { ForEach(moving) { h in row(h, h.how) } } }
        if !staying.isEmpty {
            Section { DisclosureGroup("\(staying.count) that stay in place: TVs, cameras, smart home", isExpanded: $still) { ForEach(staying) { h in row(h, h.how) } } }
        }
        if here.isEmpty { Section { Note("No device is on this router's WiFi now.") } }
        if rooms.count >= 2 {
            Section { LinkRow("Teach the rooms", "Again, or more of them") { TeachView() }; LinkRow("Move rooms", "On the house map") { HouseMapView() } }
        }
        Section {
            Note("Rooms, not exact spots, and it can be the wrong one: rooms next to each other, or one above the other, can sound alike, and a phone in a pocket sounds further away. Where a dot is inside a room means nothing. Devices on another access point are not here.")
            Note("Only you as the owner see this. The router compares only while this page is open, and doesn't keep where anyone was. Tell the people at home that you use it.")
        }
    }

    private func row(_ h: Here, _ trailing: String) -> some View {
        Button { open = h } label: {
            HStack(spacing: 14) {
                SignalBars(dbm: h.signal)
                Text(h.label).subtitle("\(h.place(plan)) · \(h.dbm)")
                Spacer()
                Text(trailing).font(.callout).foregroundStyle(.secondary)
            }.foregroundStyle(Color.primary).contentShape(Rectangle())
        }
    }

    private func look() async {
        do {
            let d = try await app.api.need("rooms", since: RoomRadar.since), l = d["rooms"].array
            RoomRadar.keep(app, l)
            var p = HousePlan.stored(app)
            p.fit(RoomRadar.onMap(app).map(\.name))
            plan = p; rooms = l; here = d["devices"].array.map(Here.init); error = nil
        } catch { if rooms == nil && !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

/// The house map with the devices in their rooms, and a strip for the ones outside.
struct RoomsPicture: View {
    let rooms: [WalkRoom]
    let plan: HousePlan
    let floor: Int
    let list: [Here]
    let tapped: (Here) -> Void
    private struct Dot: Identifiable { let id: String, here: Here?, at: CGPoint, more: Int }
    private static let strip: CGFloat = 92
    private static let colors: [Color] = [.purple, .teal, .orange, .blue, .green]

    var body: some View {
        let cols = CGFloat(HousePlan.cols), bottom = CGFloat(max(plan.bottom(floor), 1))
        GeometryReader { g in
            let cell = g.size.width / cols
            ZStack(alignment: .topLeading) {
                ForEach(rooms) { r in
                    if let b = plan.boxes[r.name] {
                        RoundedRectangle(cornerRadius: 10).fill((r.signal.map { SignalLevel.of($0).color } ?? Color.gray).opacity(0.25))
                            .overlay(alignment: .topLeading) { Text(r.name).font(.subheadline.bold()).lineLimit(1).padding(8) }
                            .frame(width: CGFloat(b.w) * cell - 3, height: CGFloat(b.h) * cell - 3)
                            .offset(x: CGFloat(b.x) * cell + 1.5, y: CGFloat(b.y) * cell + 1.5)
                    }
                }
                RoundedRectangle(cornerRadius: 10).stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [6, 4]))
                    .overlay(alignment: .topLeading) { Text("Outside or far away").font(.subheadline.bold()).foregroundStyle(.secondary).padding(8) }
                    .frame(width: g.size.width - 3, height: Self.strip - 6).offset(x: 1.5, y: bottom * cell + 5)
                if plan.routerFloor == floor, let x = plan.routerX, let y = plan.routerY {
                    Image(systemName: "wifi.router").font(.system(size: 14)).foregroundStyle(.white).frame(width: 30, height: 30).background(Color.blue, in: Circle())
                        .position(x: CGFloat(x) * cell, y: CGFloat(y) * cell).accessibilityLabel("Your router")
                }
                ForEach(dots(cell, g.size.width, bottom * cell)) { d in dot(d).position(d.at) }
            }
        }
        .modifier(MapHeight(cols: cols, rows: bottom, strip: Self.strip))
    }

    /// As high as the rooms at this width, and the strip.
    private struct MapHeight: ViewModifier {
        let cols: CGFloat, rows: CGFloat, strip: CGFloat
        @State private var width: CGFloat = 340
        func body(content: Content) -> some View {
            content.frame(height: width / cols * rows + strip)
                .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $0 } })
        }
    }

    @ViewBuilder private func dot(_ d: Dot) -> some View {
        if let h = d.here {
            Button { tapped(h) } label: {
                VStack(spacing: 2) {
                    Text(h.stranger ? "?" : String(h.label.first { $0.isLetter || $0.isNumber } ?? "•").uppercased()).font(.footnote.bold()).foregroundStyle(.white)
                        .frame(width: 26, height: 26).background(h.stranger ? Color.red : Self.color(h.mac), in: Circle())
                        .overlay { if h.stranger { Circle().stroke(Color.red, lineWidth: 2).padding(-4) } }
                    Text(h.stranger ? " " : h.label + (h.likely ? "" : " ?")).font(.caption2).lineLimit(1).foregroundStyle(Color.primary)
                }.frame(width: 60)
            }.buttonStyle(.plain).accessibilityLabel("\(h.label): \(h.place) \(h.how)")
        } else {
            Text("+\(d.more)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 26, height: 26).background(Color.gray, in: Circle())
        }
    }

    private static func color(_ mac: String) -> Color { colors[mac.utf8.reduce(0) { ($0 * 31 + Int($1)) % 9973 } % colors.count] }

    private func dots(_ cell: CGFloat, _ width: CGFloat, _ height: CGFloat) -> [Dot] {
        var out: [Dot] = []
        for r in rooms {
            guard let b = plan.boxes[r.name] else { continue }
            let box = CGRect(x: CGFloat(b.x) * cell, y: CGFloat(b.y) * cell, width: CGFloat(b.w) * cell, height: CGFloat(b.h) * cell)
            fill(box, list.filter { $0.room == r.name && !$0.outside }, r.name, cell, &out)
        }
        fill(CGRect(x: 0, y: height + 5, width: width, height: Self.strip - 6), list.filter(\.outside), "outside", cell, &out)
        return out
    }

    /// Places in a box, row by row, not on the router; the last one says how many more there are.
    private func fill(_ b: CGRect, _ who: [Here], _ name: String, _ cell: CGFloat, _ out: inout [Dot]) {
        if who.isEmpty { return }
        let top = b.minY + 30, across = max(1, Int((b.width - 6) / 62)), down = max(1, Int((b.maxY - top) / 50)), w = b.width / CGFloat(across)
        var spots: [CGPoint] = []
        for y in 0..<down { for x in 0..<across { spots.append(CGPoint(x: b.minX + w * (CGFloat(x) + 0.5), y: top + 22 + CGFloat(y) * 50)) } }
        if plan.routerFloor == floor, let rx = plan.routerX, let ry = plan.routerY {
            let free = spots.filter { abs($0.x - CGFloat(rx) * cell) > 46 || abs($0.y - CGFloat(ry) * cell) > 40 }
            if !free.isEmpty { spots = free }
        }
        let fits = who.count <= spots.count ? who.count : spots.count - 1
        for i in 0..<fits { out.append(Dot(id: who[i].mac, here: who[i], at: spots[i], more: 0)) }
        if fits < who.count { out.append(Dot(id: "more " + name, here: nil, at: spots[fits], more: who.count - fits)) }
    }
}

// MARK: - Someone you don't know

/// What there is to know about a device nobody named.
struct StrangerView: View {
    struct Snap { let here: Here?, taught: Bool, device: Device?, today: Double?, days: [[Int]] }
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui = Popups()
    let mac: String

    var body: some View {
        Loader(load: { api in try await Self.load(api, mac) }) { s in
            let h = s.here, d = s.device, g = d.map { DeviceTypes.of($0) }, label = d?.label ?? h?.label ?? mac
            List {
                Section { Text(label).font(.headline).subtitle(g.flatMap { $0.kind == .other ? nil : "Looks like: " + $0.text } ?? "It doesn't tell what it is") }
                Section {
                    fact("Where", h == nil ? "Not on this router's WiFi now" : !s.taught ? "Teach your rooms to see this" : h!.place(HousePlan.stored(app)) + (h!.how.isEmpty ? "" : ", " + h!.how))
                    if let h { fact("Signal", "\(SignalLevel.of(h.signal).word), \(h.dbm), \(h.band)") }
                    if let t = d?.j["first_seen"].int, t > 0 { fact("First seen", Date(timeIntervalSince1970: Double(t)).formatted(date: .abbreviated, time: .shortened)) }
                    fact("Usually here", RoomRadar.usual(s.days))
                    if let t = s.today { fact("Used today", formatBytes(t)) }
                    if MacTools.isPrivate(mac) { fact("Maker", "Hidden: it uses a private address, like most phones") }
                    fact("MAC address", mac)
                }
                if h?.outside == true {
                    Section { Text("Maybe not in your home").font(.headline).subtitle("Weaker than in every room you taught. A phone in a far corner or in a pocket can look the same. If it is nobody's of yours, someone nearby may know your WiFi password.") }
                }
                Section {
                    if h != nil { LinkRow("Find it with my phone", "Warmer or colder, while you walk") { FindView(mac: mac, label: label) } }
                    TapRow("I know it: give it a name") { name(d) }
                    if d?.state != "blocked" { TapRow("Block it", danger: true) { block() } }
                }
                Section { Note("Nobody can see a person's name from WiFi. The hours, the signal and walking after it help to work out whose it is. Ask at home before you block: a new phone, a guest or a smart plug looks just like this.") }
            }
        }
        .page("Who is it?", ui)
    }

    private static func load(_ api: Api, _ mac: String) async throws -> Snap {
        let r = try await api.need("rooms", since: RoomRadar.since)
        async let l = api.get("list")
        async let u = api.get("history", "mac=\(mac)&days=1")
        async let o = api.get("online", "mac=" + mac)
        let list = ((try? await l) ?? J(nil))["devices"].array.map { Device(j: $0) }
        let last = ((try? await u) ?? J(nil))["days"].array.last
        let hours = ((try? await o) ?? J(nil))["days"].array.map { $0["hours"].ints }.filter { $0.count == 24 }
        // Days before it came say nothing about when it is usually here.
        let days = Array(hours.drop { !$0.contains { $0 > 0 } })
        return Snap(here: r["devices"].array.map(Here.init).first { $0.mac == mac }, taught: r["rooms"].array.count >= 2,
                    device: list.first { $0.mac == mac }, today: last.map { $0["down"].double + $0["up"].double }, days: days)
    }

    private func fact(_ what: String, _ value: String) -> some View {
        HStack(alignment: .top) { Text(what).foregroundStyle(.secondary); Spacer(minLength: 16); Text(value).multilineTextAlignment(.trailing) }.font(.callout)
    }

    private func name(_ d: Device?) {
        ui.form("Whose is it?", [Field("Name", d?.hostname ?? "", needed: true)], note: "Like Sara's phone. Then it isn't a stranger any more.") { v in
            let n = v[0].trimmed
            app.act("Saved") { try await app.api.post("rename", ["mac": mac, "name": n]) }
            dismiss()
        }
    }

    private func block() {
        ui.ask("Block this device?", "It loses the internet at once. Whoever uses it still knows your WiFi password, and a phone can come back with a new address. So change the WiFi password too: your own devices then need the new one.", "Block", danger: true) {
            app.act("Blocked") { try await app.api.post("block", ["mac": mac]) }
        }
    }
}

// MARK: - Find it

/// A ring from 0 to 100. [plain]: one colour, for how far something is.
struct HeatRing: View {
    let value: Double?
    var plain = false
    var body: some View {
        let v = min(max(value ?? 0, 0), 100), color: Color = plain || v < 40 ? .blue : v < 65 ? .orange : v < 85 ? Color(red: 0.88, green: 0.45, blue: 0.05) : .red
        ZStack {
            Circle().stroke(Color.gray.opacity(0.2), lineWidth: 16)
            Circle().trim(from: 0, to: CGFloat(v / 100)).stroke(color, style: StrokeStyle(lineWidth: 16, lineCap: .round)).rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Text(value == nil ? "…" : "\(Int(v))%").font(.system(size: 46, weight: .bold))
                if !plain { Text("alike").font(.subheadline).foregroundStyle(.secondary) }
            }
        }.frame(width: 200, height: 200).padding(10).frame(maxWidth: .infinity).animation(.easeOut(duration: 0.4), value: v)
    }
}

/// Warmer, colder: how alike the router hears this phone and the one that is searched.
struct FindView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    let mac: String, label: String
    @State private var value: Double?
    @State private var past: [Double] = []
    @State private var word = "Getting ready…"
    @State private var sub = "Walk slowly through your home."
    @State private var them = "…"
    @State private var me = "…"

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    HeatRing(value: value)
                    Text(word).font(.title3.bold()).multilineTextAlignment(.center)
                    Text(sub).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity)
            }
            Section("How the router hears both") {
                HStack { Text(label).lineLimit(1); Spacer(); Text(them).foregroundStyle(.secondary) }
                HStack { Text("This phone"); Spacer(); Text(me).foregroundStyle(.secondary) }
            }
            Section("Last minute") { TraceLine(list: past, from: "1 min ago", scale: 0...100) }
            Section { Note("At 100% the router hears both phones the same, as if they were side by side. A spot on the other side of the router can sound the same too, and other phones send louder or quieter than yours. So it narrows the place down; it doesn't point at a door. Don't follow anyone, and stay on your own ground: blocking the device and changing the WiFi password solves it too.") }
        }
        .page("Find it", ui)
        .task { await listen() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func listen() async {
        var at: J?, first = true, missed = 0
        while !Task.isCancelled {
            do {
                if at == nil { at = try await app.api.need("walk", since: RoomRadar.since) }
                // This phone asks over the WiFi itself, so the router knows which one it is.
                if let at, !app.demo { _ = try? await Walk.look(at, fresh: first); first = false }
                draw(try await app.api.need("room_find", "mac=" + mac, since: RoomRadar.since)); missed = 0
            } catch {
                if Task.isCancelled { return }
                missed += 1
                if missed == 3 { word = "No answer from the router"; sub = error.localizedDescription }
            }
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
    }

    private func draw(_ r: J) {
        let x = r["them"], y = r["me"]
        func tell(_ o: J) -> String { o.exists ? "\u{2212}\(abs(o["signal"].int)) dBm, \(bandName(o["band"].string))" : "not heard" }
        them = tell(x); me = tell(y)
        if r["self"].bool { value = nil; word = "That is this phone"; sub = "Give it a name, then it isn't a stranger any more."; return }
        if !y.exists { value = nil; word = "Connect this phone to your WiFi"; sub = "It has to be on this router, not on another access point."; return }
        if !x.exists { value = nil; word = "Not heard now"; sub = "It left, or it is on another access point. This page keeps listening."; return }
        let v = past.last.map { $0 * 0.65 + r["alike"].double * 0.35 } ?? r["alike"].double
        value = v; past = Array((past + [v]).suffix(45))
        let new = past.suffix(3).reduce(0, +) / Double(min(past.count, 3)), old = past.count < 6 ? new : past.suffix(6).prefix(3).reduce(0, +) / 3
        word = RoomRadar.warmth(v) + (new - old > 4 ? ", getting closer" : new - old < -4 ? ", getting further away" : "")
        let idle = x["idle"].int
        sub = idle > 20 ? "It sleeps: the last sign is \(idle) seconds old. Wait here a moment."
            : r["rough"].bool ? "One is on 2.4 GHz and one on 5 GHz, so this is only a rough guide." : "Walk on slowly. Turn back when it drops."
    }
}

// MARK: - Teach the rooms

/// Walk around in every room once, so the router learns how it sounds.
struct TeachView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var taught: [J]?
    @State private var error: String?
    @State private var busy: String?
    @State private var part = 0.0
    @State private var info = ""
    @State private var task: Task<Void, Never>?
    private static let seconds = 20.0

    var body: some View {
        List {
            if let busy { teaching(busy) } else if let taught { list(taught) }
            else if let error { Text(error).foregroundStyle(.secondary) } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .page("Teach the rooms", ui)
        .task { await load() }
        .onDisappear { task?.cancel(); UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder private func list(_ done: [J]) -> some View {
        let names = done.map { $0["name"].string }, left = RoomRadar.onMap(app).map(\.name).filter { !names.contains($0) }
        Section {
            Text("\(done.count) of \(done.count + left.count) rooms").font(.title3.bold()).subtitle("Go to a room, tap it, and walk around in it for 20 seconds. Hold the phone like you always do. The router learns how it hears you there.")
        }
        Section {
            ForEach(names.indices, id: \.self) { i in
                Button { pick(names[i]) } label: { Label { Text(names[i]).subtitle(told(done[i])) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) } }.foregroundStyle(Color.primary)
            }
            ForEach(left, id: \.self) { n in TapRow("Teach " + n, "Not taught yet") { teach(n) } }
            TapRow("Add a room") { add(names + left) }
        }
        Section { Note("Two rooms are the least; all of them work best, also the hall and the garden. Teach again after you move the router or big furniture. If your phones use 2.4 and 5 GHz, teach a room on both when you can.") }
    }

    private func told(_ r: J) -> String {
        let mixed = r["mixed"].strings
        return (mixed.isEmpty ? "Easy to tell apart" : "Can be mixed up with " + mixed.joined(separator: ", ")) + "\nTaught on " + r["bands"].strings.map { bandName($0) }.joined(separator: " and ")
    }

    @ViewBuilder private func teaching(_ room: String) -> some View {
        Section {
            VStack(spacing: 6) {
                Text(room).font(.title3.bold())
                HeatRing(value: part * 100, plain: true)
                Text("Walk around in this room").font(.headline)
                Text(info).font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity)
        }
        Section { TapRow("Cancel") { task?.cancel() }; Note("Go to the corners and the middle, and stay in this room until the circle is full.") }
    }

    private func load() async {
        do {
            let l = try await app.api.need("rooms", since: RoomRadar.since)["rooms"].array
            RoomRadar.keep(app, l); taught = l; error = nil
        } catch { if taught == nil && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func pick(_ name: String) {
        if busy != nil { return }
        ui.choose(name, [Option("Teach again"), Option("Remove")]) { i in
            if i == 0 { teach(name) } else { Task { do { _ = try await app.api.post("room_forget", ["name": name]) } catch { app.show("Failed: " + error.localizedDescription) }; await load() } }
        }
    }

    private func add(_ have: [String]) {
        let list = WalkView.names.filter { !have.contains($0) }
        ui.choose("Which room is this?", (list + ["Another name…"]).map { Option($0) }) { i in
            if i < list.count { teach(list[i]) }
            else { ui.form("Name of the room", [Field("Name", needed: true)], button: "Teach") { v in teach(String(v[0].trimmed.prefix(30))) } }
        }
    }

    private func teach(_ room: String) {
        if busy != nil { return }
        busy = room; part = 0; info = "Getting ready…"
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            var why: String?
            do {
                let at = try await app.api.need("walk", since: RoomRadar.since), start = Date()
                var heard = 0, missed = 0
                while Date().timeIntervalSince(start) < Self.seconds {
                    try Task.checkCancellation()
                    let r = app.demo ? J(["signal": -60, "band": "5g"] as [String: Any]) : ((try? await Walk.look(at, fresh: heard == 0 && missed == 0)) ?? J(nil))
                    if r.exists { heard += 1; missed = 0; info = "Heard \(heard) times, \u{2212}\(abs(r["signal"].int)) dBm" }
                    else {
                        missed += 1; info = "Not heard, trying again…"
                        if missed >= 5 { throw AppError("the router doesn't hear this phone. Connect it to this router's WiFi, not another access point") }
                    }
                    part = min(Date().timeIntervalSince(start) / Self.seconds, 1)
                    try await Task.sleep(nanoseconds: 700_000_000)
                }
                try Task.checkCancellation()
                part = 1; info = "Saving…"
                _ = try await app.api.post("room_teach", ["name": room])
                app.show(room + ": done")
            } catch is CancellationError {} catch { if !Task.isCancelled { why = error.localizedDescription } }
            busy = nil; task = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if let why { app.show("Not taught: " + why) }
            await load()
        }
    }
}
