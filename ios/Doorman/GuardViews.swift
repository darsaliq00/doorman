import SwiftUI

// Pages of 4.10.0: holiday mode, network guard, programs, and the WiFi walk test.

private let since = "4.10.0"

// MARK: - Holiday mode

/// Guest WiFi off, new devices blocked without asking, a report every morning.
struct HolidayView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var until = 0          // picked, but not on yet

    var body: some View {
        Loader(load: { try await $0.need("holiday", since: since) }) { d in
            let on = d["on"].bool, end = on ? d["until"].int : until, may = app.can("devices") && app.can("guest")
            List {
                if on {
                    Section { DotRow(.orange, "Holiday mode is on", "Since \(Clock.stamp(d["since"].int)), " + (end > 0 ? "until \(Self.day(end))" : "until you turn it off")) }
                }
                Section("While it is on") {
                    Text("Guest WiFi is off").subtitle("It comes back afterwards if it was on")
                    Text("New devices are blocked at once").subtitle("Without asking you. Devices the router already knows keep working")
                    if d["report"].bool || !app.can("system") {
                        Text("A short report every morning").subtitle(d["report"].bool ? "Sent by the router, at 7 o'clock" : "Needs \"Alerts sent by the router\"")
                    } else {
                        LinkRow("A short report every morning", "First turn on \"Alerts sent by the router\", so that it can reach you") { RouterAlertsView() }
                    }
                }
                if may {
                    Section {
                        TapRow("Last day", end > 0 ? Self.day(end) : "Until I turn it off") { pick(end, on) }
                        TapRow(on ? "Turn off" : "Turn on", danger: on) { set(!on, until) }
                    }
                } else { Section { Note("Turning it on needs the permissions for devices and for the guest WiFi.") } }
                let stopped = d["stopped"].array.sorted { $0["time"].int > $1["time"].int }
                if !stopped.isEmpty {
                    Section(on ? "Blocked since then" : "Blocked in the last holiday") {
                        ForEach(stopped, id: \.["mac"].string) { s in
                            let name = s["name"].text ?? s["mac"].string, sub = s["mac"].string + " · " + Clock.stamp(s["time"].int)
                            if app.can("devices") {
                                TapRow(name, sub + ". Tap to allow it.") {
                                    ui.ask("Allow this device?", name + " gets internet.", "Allow") { app.act("Allowed") { try await app.api.post("approve", ["mac": s["mac"].string]) } }
                                }
                            } else { Text(name).subtitle(sub) }
                        }
                    }
                }
                Section { Note("Turn it off before you come home, or pick a last day: a phone that changed its private Wi-Fi address looks new and would be blocked too. Blocked devices stay blocked afterwards until you allow them.") }
            }
        }
        .page("Holiday mode", ui)
    }

    private func set(_ on: Bool, _ t: Int) {
        app.act(on ? "Holiday mode is on. Have a good time!" : "Welcome home") {
            _ = try await app.api.change("holiday_set", ["on": on, "until": t])
            until = 0
        }
    }

    private func pick(_ now: Int, _ on: Bool) {
        ui.open { DayForm(now: now) { t in until = t; if on { set(true, t) } } }
    }

    static func day(_ t: Int) -> String { Date(timeIntervalSince1970: Double(t)).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
    static func summary(_ h: J) -> String? {
        guard h["on"].bool else { return nil }
        return h["until"].int > 0 ? "On until " + day(h["until"].int) : "On"
    }
}

/// The last day of the holiday, or none.
private struct DayForm: View {
    let save: (Int) -> Void
    @State private var day: Date
    @State private var open: Bool

    init(now: Int, save: @escaping (Int) -> Void) {
        self.save = save
        _day = State(initialValue: now > 0 ? Date(timeIntervalSince1970: Double(now)) : Date().addingTimeInterval(7 * 86400))
        _open = State(initialValue: false)
    }
    var body: some View {
        Form {
            Toggle("Until I turn it off", isOn: $open)
            if !open { DatePicker("Last day", selection: $day, in: Date()..., displayedComponents: .date).datePickerStyle(.graphical) }
        }
        .formBar("Last day", ok: true, button: "Save") {
            let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: day) ?? day
            save(open ? 0 : Int(end.timeIntervalSince1970))
            return true
        }
    }
}

// MARK: - Network guard

/// Odd uploads from cameras and smart devices, and a second router that hands out addresses.
struct GuardView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api -> (J, [Device]) in
            let w = try await api.need("watch", since: since)
            return (w, try await api.get("list")["devices"].array.map { Device(j: $0) })
        }) { w, devices in
            List {
                uploads(w["odd"], devices)
                second(w["dhcp"])
            }
        }
        .page("Network guard", ui)
    }

    @ViewBuilder private func uploads(_ o: J, _ devices: [Device]) -> some View {
        let on = o["on"].bool, macs = o["macs"].strings, may = app.can("devices"), need = o["need"].int
        if !o["can"].bool {
            Section("Strange uploads") { Text("Not possible here").subtitle(o["small"].bool ? "This router has too little memory to count data (small-router mode)." : "The router needs nlbwmon to count data: see Data use on Home.") }
        } else {
            Section("Strange uploads") {
                if may {
                    SwitchRow("Watch cameras and smart devices", "An alert when one uploads far more than it ever does", on: on) { v in
                        if !v { app.act("Off") { try await app.api.post("odd_set", ["on": false]) } }
                        else if !macs.isEmpty { save(macs, true) }
                        else { choose(devices, smart(devices)) { save($0, true) } }
                    }
                    if on || !macs.isEmpty { TapRow("Watched devices", "\(macs.count) picked") { choose(devices, macs) { save($0, on) } } }
                } else { Text("Watch cameras and smart devices").subtitle(on ? "On" : "Off") }
                if on {
                    ForEach(macs, id: \.self) { m in
                        let s = o["devices"][m], odd = s["odd"].bool
                        DotRow(odd ? .red : .green, devices.first { $0.mac == m }?.label ?? m, state(s, need) + (odd ? "\nStrange: far more than usual" : ""))
                    }
                }
                Note("Strange means three times its biggest day of the last two weeks, and at least 50 MB. It can be wrong, for example after a camera got a new recording setting. Phones and computers upload a lot now and then (photos, backups), so leave them out.")
            }
        }
    }

    private func state(_ s: J, _ need: Int) -> String {
        if !s.exists { return "No numbers yet" }
        let days = s["days"].int
        return "Uploaded today: \(formatBytes(s["today"].double))\n" + (days < need ? "Still learning: \(days) of \(need) days" : "Biggest day in two weeks: \(formatBytes(s["usual"].double))")
    }

    private func smart(_ all: [Device]) -> [String] {
        let kinds: [DeviceTypes.Kind] = [.camera, .iot, .speaker, .printer, .tv]
        return all.filter { $0.state == "approved" && kinds.contains(DeviceTypes.of($0).kind) }.map(\.mac)
    }

    private func save(_ macs: [String], _ on: Bool) {
        app.act(on ? "Watching " + plural(macs.count, "device") : "Saved") { try await app.api.post("odd_set", ["on": on && !macs.isEmpty, "macs": macs]) }
    }

    private func choose(_ devices: [Device], _ now: [String], _ done: @escaping ([String]) -> Void) {
        let list = devices.filter { $0.state == "approved" }.sorted { a, b in
            let x = now.contains(a.mac), y = now.contains(b.mac)
            return x == y ? a.label.lowercased() < b.label.lowercased() : x
        }
        if list.isEmpty { app.show("No devices yet"); return }
        ui.checks("Which devices?", list.map { Option($0.label) }, on: list.map { now.contains($0.mac) }) { v in done(zip(list, v).filter { $0.1 }.map { $0.0.mac }) }
    }

    @ViewBuilder private func second(_ d: J) -> some View {
        let may = app.can("devices"), found = d["found"].array
        if !d["can"].bool {
            Section("A second router") {
                Text("Not checked here").subtitle(d["why"].string == "package" ? "The router needs the small package ucode-mod-socket. You can install it from the Store." : "Another router gives devices their addresses, so this one can't tell which is right.")
            }
        } else {
            Section("A second router") {
                ForEach(found.filter { !$0["ok"].bool }, id: \.["mac"].string) { f in
                    DotRow(.red, name(f) + " hands out addresses", f["ip"].string + " · " + f["mac"].string + (f["port"].text.map { "\nOn " + $0 } ?? "")
                        + "\nDevices that join may get no internet. Unplug it, or put its cable in a LAN port and turn off its DHCP server.")
                    if may { TapRow("This is meant to be there") { allow(f, true) } }
                }
                if may {
                    SwitchRow("Look for a second router", "One that hands out addresses too, plugged in the wrong way round", on: d["on"].bool) { v in
                        app.act(v ? "Looking every 15 minutes" : "Off") { try await app.api.post("dhcp_watch_set", ["on": v]) }
                    }
                } else { Text("Look for a second router").subtitle(d["on"].bool ? "On" : "Off") }
                if let e = d["error"].text { DotRow(.orange, "The last look didn't work", e) }
                else if d["time"].int > 0 && !found.contains(where: { !$0["ok"].bool }) { DotRow(.green, "All good", "Only this router answers. Looked " + Clock.stamp(d["time"].int)) }
                ForEach(found.filter { $0["ok"].bool }, id: \.["mac"].string) { f in
                    if may { TapRow(name(f), "Allowed to hand out addresses. Tap to undo.") { allow(f, false) } } else { Text(name(f)).subtitle("Allowed to hand out addresses") }
                }
                if may { SlowRow("Look now") { try await app.api.post("dhcp_look"); app.reload += 1 } }
            }
        }
    }

    private func name(_ f: J) -> String { f["name"].text ?? f["ip"].string }
    private func allow(_ f: J, _ v: Bool) {
        app.act("Saved") { try await app.api.post("dhcp_watch_set", ["mac": f["mac"].string, "ok": v]) }
    }

    static func summary(_ w: J) -> String {
        if w["second"].int > 0 { return "A second router hands out addresses" }
        let on = [w["odd"].bool ? "uploads" : nil, w["dhcp"].bool ? "second router" : nil].compactMap { $0 }
        return on.isEmpty ? "Off" : "Watching: " + on.joined(separator: ", ")
    }
}

// MARK: - Programs

/// What runs on the router, and start, stop or restart it.
struct ProgramsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("services", since: since)["services"].array }) { all in
            List {
                Section("Extra programs") { rows(all.filter { !$0["needed"].bool }) }
                Section("Needed by the router") { rows(all.filter { $0["needed"].bool }) }
                Section { Note("OpenWrt calls these services. What the router needs can only be restarted here.") }
            }
        }
        .page("Programs", ui)
    }

    @ViewBuilder private func rows(_ l: [J]) -> some View {
        if l.isEmpty { Text("None") }
        ForEach(l, id: \.["id"].string) { s in
            Button { menu(s) } label: {
                DotRow(s["running"].bool ? .green : .gray, s["title"].string, state(s) + (s["text"].text.map { " · " + $0 } ?? "")).foregroundStyle(Color.primary)
            }
        }
    }

    private func state(_ s: J) -> String {
        !s["running"].exists ? (s["start"].bool ? "Starts with the router" : "Off") : s["running"].bool ? "Running" : "Stopped"
    }

    private func menu(_ s: J) {
        let runs = s["running"].bool, start = s["start"].bool, own = !s["needed"].bool
        var can: [(String, String)] = []
        if own && (runs || !s["running"].exists) { can.append(("Stop", "stop")) }
        if own && !runs { can.append(("Start", "start")) }
        can.append(("Restart", "restart"))
        if own { can.append(start ? ("Don't start with the router", "disable") : ("Start with the router", "enable")) }
        let list = can
        ui.choose(s["title"].string, list.map { Option($0.0) }) { ask(s, list[$0].0, list[$0].1) }
    }

    private func ask(_ s: J, _ label: String, _ what: String) {
        let id = s["id"].string
        var why: String?
        if what == "restart" && id == "network" { why = "Internet and WiFi are gone for about half a minute, for everyone." }
        else if what == "restart" && id == "wpad" { why = "Everyone loses the WiFi for a moment." }
        else if ["stop", "disable"].contains(what), let w = s["warn"].text { why = w }
        else if what == "stop" { why = s["start"].bool ? "It comes back when the router restarts, unless you also turn that off." : "What it does stops right away." }
        let go = { app.act("Done") { try await app.api.post("service_act", ["id": id, "action": what]) } }
        if let why { ui.ask("\(label): \(s["title"].string)?", why, label, go) } else { go() }
    }
}

// MARK: - Best channel at night

/// The switch on the WiFi tab.
struct NightRow: View {
    @EnvironmentObject var app: AppState
    let n: J

    var body: some View {
        if n["on"].exists {
            if app.can("wifi") {
                SwitchRow("Best channel by itself at night", text, on: n["on"].bool) { v in
                    app.act(v ? "On. The WiFi is gone for a few seconds when it moves" : "Off") { try await app.api.post("night_channel_set", ["on": v]) }
                }
            } else { Text("Best channel by itself at night").subtitle(n["on"].bool ? "On" : "Off") }
        }
    }

    private var text: String {
        let s = "At \(n["hour"].int) o'clock, only when another one is clearly better"
        guard let l = n["moves"].array.first else { return s }
        return s + "\nLast: " + (l["ok"].bool ? "\(bandName(l["band"].string)) moved from \(l["from"].int) to \(l["to"].int), " : "tried channel \(l["to"].int) and went back, ") + Clock.stamp(l["time"].int)
    }
}

// MARK: - WiFi walk test

/// One room: how the router hears this phone there, and how fast data comes.
struct WalkRoom: Codable, Identifiable {
    var id: String { name }
    let name: String
    /// nil when another access point has the phone: this router doesn't hear it then.
    let signal: Int?
    let band: String
    let mbps: Double
    var before: String?
    var beforeSignal: Int?

    @MainActor static func stored(_ app: AppState) -> [WalkRoom] {
        if app.demo { return Demo.rooms }
        return UserDefaults.standard.data(forKey: "walk_" + app.currentId).flatMap { try? JSONDecoder().decode([WalkRoom].self, from: $0) } ?? []
    }

    var text: String { (signal.map { "\($0) dBm · " } ?? "") + String(format: "%.0f Mbps", mbps) + (band.isEmpty ? " · through another access point" : " · " + band) }
    var word: String { signal.map { $0 >= -58 ? "Very good" : $0 >= -66 ? "Good" : $0 >= -72 ? "Fair" : "Weak" } ?? "No signal value" }
    var weak: Bool { signal.map { $0 < -72 } ?? false }
}

/// Walk through the house with the iPhone and measure every room. iOS doesn't
/// tell apps the WiFi signal, so that number comes from the router.
struct WalkView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var rooms: [WalkRoom] = []
    @State private var busy: String?
    @State private var task: Task<Void, Never>?
    @StateObject private var progress = WalkProgress()
    static let names = ["Living room", "Bedroom", "Kitchen", "Bathroom", "Office", "Children's room", "Hall", "Upstairs", "Balcony", "Garden"]

    var body: some View {
        Loader(load: { try await $0.need("walk", since: since) }) { at in
            List {
                if let busy {
                    MeasureProgress(room: busy, state: progress) { task?.cancel() }
                } else {
                LiveMeter(at: at)
                Section {
                    TapRow("Measure this room") { name(at) }
                    Note("Go to a room, stand where you use the WiFi, and measure. It takes about 5 seconds and uses no internet data.")
                }
                if !rooms.isEmpty {
                    Section("Your rooms") {
                        RoomsSummary(rooms: rooms)
                        ForEach(rooms) { r in Button { again(r, at) } label: { RoomRow(r: r) } }
                            .onDelete { i in rooms.remove(atOffsets: i); keep() }
                    }
                    Section { LinkRow("House map", "Your rooms as a picture, and where an access point fits") { HouseMapView() } }
                    Section { advice }
                    Section {
                        ShareLink(item: "WiFi walk test\n\n" + rooms.map { "\($0.name): \($0.word), \($0.text)" }.joined(separator: "\n")) { Text("Share") }
                        TapRow("Start over", danger: true) { ui.ask("Forget these rooms?", "All \(rooms.count) results are deleted on this phone.", "Forget", danger: true) { rooms = []; keep() } }
                    }
                }
                Section { Note("The signal is how the router hears this phone. The speed is between this phone and the router, not your internet speed; a slow router or phone limits it too. What the signal is enough for is judged from the signal alone.") }
                }
            }
        }
        .page("WiFi walk test", ui)
        .onAppear { rooms = WalkRoom.stored(app) }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var advice: some View {
        let weak = rooms.filter(\.weak).map(\.name), slow = rooms.filter { !$0.weak && $0.mbps < 15 }.map(\.name)
        if !weak.isEmpty {
            DotRow(.red, "Weak: " + weak.joined(separator: ", "), "An access point or mesh router helps. Put it about halfway, where the signal is still good. Not in the weak room itself: there it has no good signal to pass on.")
        } else if !slow.isEmpty {
            DotRow(.orange, "Slow: " + slow.joined(separator: ", "), "Often a crowded channel, or the phone is on 2.4 GHz. Try Best channel, or 5 GHz.")
        } else if rooms.count == 1 {
            DotRow(.green, "Good here", "Measure the other rooms too, the far ones first.")
        } else { DotRow(.green, "Good everywhere you measured", "No access point needed for these rooms.") }
    }

    private func name(_ at: J) {
        let have = rooms.map(\.name), list = have + Self.names.filter { !have.contains($0) }
        ui.choose("Which room is this?", (list + ["Another name…"]).map { Option($0) }) { i in
            if i < list.count { measure(list[i], at) }
            else { ui.form("Name of the room", [Field("Name", needed: true)], button: "Measure") { v in measure(String(v[0].trimmed.prefix(30)), at) } }
        }
    }

    private func again(_ r: WalkRoom, _ at: J) {
        if busy != nil { return }
        ui.choose(r.name, [Option("Measure again"), Option("Remove")]) { i in
            if i == 0 { measure(r.name, at) } else { rooms.removeAll { $0.name == r.name }; keep() }
        }
    }

    private func measure(_ room: String, _ at: J) {
        busy = room
        progress.reset()
        task = Task {
            defer { busy = nil }
            do {
                var r = app.demo ? WalkRoom(name: room, signal: -61, band: "5 GHz", mbps: 312) : try await Walk.measure(room, at, progress)
                if Task.isCancelled { return }
                let old = rooms.first { $0.name == room }
                r.before = old?.text; r.beforeSignal = old?.signal
                rooms.removeAll { $0.name == room }
                rooms.append(r)
                keep()
            } catch { if !Task.isCancelled { app.show("Failed: " + error.localizedDescription) } }
        }
    }

    private var key: String { "walk_" + app.currentId }
    private func keep() { if !app.demo { UserDefaults.standard.set(try? JSONEncoder().encode(rooms), forKey: key) } }
}

/// The measuring: straight over the WiFi, with a code the router gave for this.
enum Walk {
    private static func url(_ at: J, _ a: String) throws -> URL {
        guard let u = URL(string: "http://\(at["ip"].string):\(at["port"].int)/cgi-bin/api?code=\(at["code"].string)&a=" + a) else { throw AppError("the router gave no address") }
        return u
    }

    /// How the router hears this phone; empty when another access point has it.
    static func heard(_ at: J) async throws -> J { try await heard(try url(at, "walk_look")) }
    /// The router keeps this look for a minute: teaching a room, or searching a device.
    static func look(_ at: J, fresh: Bool) async throws -> J { try await heard(try url(at, "walk_look&keep=" + (fresh ? "new" : "1"))) }

    private static func heard(_ look: URL) async throws -> J {
            let config = URLSessionConfiguration.ephemeral
            config.allowsCellularAccess = false
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let raw: Data
            do { raw = try await session.data(for: URLRequest(url: look, timeoutInterval: 8)).0 } catch { throw AppError("no answer from the router over this WiFi. Is this phone on it?") }
            let j = J(try? JSONSerialization.jsonObject(with: raw))
            if let e = j["error"].text { throw AppError(e + ". Open this page again") }
            return j["heard"]
    }

    static func measure(_ room: String, _ at: J, _ progress: WalkProgress) async throws -> WalkRoom {
        let load = try url(at, "walk_data&mb=60")
        let first = try await heard(at)
        let mbps = try await RoomMeter { part, speeds in Task { @MainActor in progress.part = part; progress.speeds = speeds } }.run(load)
        // Heard again after the download: the value is fresher then.
        let after = (try? await heard(at)) ?? first
        let h = after.exists ? after : first
        return WalkRoom(name: room, signal: h.exists ? h["signal"].int : nil, band: h.exists ? bandName(h["band"].string) : "", mbps: mbps)
    }
}

/// Downloads for four seconds and counts; the first half second only warms up.
private final class RoomMeter: NSObject, URLSessionDataDelegate {
    private var start = Date(), from: Date?, to = Date(), bytes = 0.0
    private var done: CheckedContinuation<Double, Error>?
    private var running: URLSessionTask?, stopped = false
    // The speed of each quarter second, for the picture on screen only.
    private var speeds: [Double] = [], some = 0.0, someFrom = Date()
    private let tell: (Double, [Double]) -> Void
    init(_ tell: @escaping (Double, [Double]) -> Void) { self.tell = tell }

    func run(_ url: URL) async throws -> Double {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 5
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { c in
            queue.addOperation {
                self.done = c; self.start = Date(); self.someFrom = self.start
                let t = session.dataTask(with: url)
                self.running = t
                t.resume()
                if self.stopped { t.cancel() }
            }
        } } onCancel: { queue.addOperation { self.stopped = true; self.running?.cancel() } }
    }

    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) {
        let now = Date(), age = now.timeIntervalSince(start)
        if age > 0.5 { if from == nil { from = now } else { bytes += Double(data.count) }; to = now }
        some += Double(data.count)
        let part = now.timeIntervalSince(someFrom)
        if part > 0.25 { speeds.append(some * 8 / part / 1_000_000); some = 0; someFrom = now; tell(min(age / 4, 1), speeds) }
        if age > 4 { t.cancel() }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let time = from.map { to.timeIntervalSince($0) } ?? 0
        if bytes > 0 && time > 0 { done?.resume(returning: bytes * 8 / time / 1_000_000) }
        else { done?.resume(throwing: AppError("the WiFi is too weak here to measure, or it was lost")) }
        done = nil
    }
}
