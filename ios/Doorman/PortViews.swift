import SwiftUI
import Charts

// Router: ports and cables, DNS, speed tests.

/// One socket of the router or switch, from its "jacks".
struct Jack: Identifiable {
    let j: J
    var id: String { j["id"].string }
    var title: String { j["title"].string }
    var name: String { j["name"].string }
    var on: Bool { j["on"].bool }
    var up: Bool { j["up"].bool }
    var wan: Bool { j["wan"].bool }
    var uplink: Bool { j["uplink"].bool }
    /// Mbit/s, or 0 when it isn't known.
    var speed: Int { j["speed"].int }
    /// Nil when it doesn't apply, empty when the port carries several VLANs.
    var job: String? { j["job"].exists ? j["job"].string : nil }
    var limitDown: Int { j["limit"]["down"].int }
    var limitUp: Int { j["limit"]["up"].int }
    var warns: Bool { j["trouble"].exists && j["trouble"]["level"].string != "info" }
    /// Nil when this switch can't tell.
    var devices: [String]? { j["devices"].exists ? j["devices"].strings.map { $0.lowercased() } : nil }
    // Seen from the router: what it receives is the device's upload.
    var down: Double { j["tx"].double }
    var upload: Double { j["rx"].double }
}

/// Router, Ports and cables: every socket on the back, what is in it and how
/// well it is linked. On a switch, also the switch's own settings.
struct PortsView: View {
    var body: some View {
        Loader(load: { api -> (J, [String: String]) in
            async let d = api.need("jacks", since: "4.7.0")
            async let l = api.get("list")
            let jacks = try await d
            // A switch doesn't know its devices' names; the router does.
            var names: [String: String] = [:]
            for x in ((try? await l)?["devices"].array ?? []) {
                let dev = Device(j: x)
                names[dev.mac.lowercased()] = DeviceTypes.label(dev)
            }
            return (jacks, names)
        }) { first, names in PortsPage(first: first, names: names) }
    }

    /// For the row in the Router tab.
    static func summary(_ p: J) -> String {
        let bad = p["trouble"].int
        return "\(p["up"].int) of \(p["count"].int) in use" + (bad > 0 ? " · \(bad) need\(bad == 1 ? "s" : "") a look" : "")
    }
}

private struct PortsPage: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    let first: J
    let names: [String: String]
    @State private var fresh: J?
    @State private var rates: [String: (Double, Double)] = [:]

    private var d: J { fresh ?? first }
    private var jacks: [Jack] { d["ports"].array.map { Jack(j: $0) } }
    private var isSwitch: Bool { d["mode"].string == "switch" }

    var body: some View {
        let list = jacks, bad = list.filter { $0.warns }
        List {
            if list.isEmpty {
                Text("No ports found").subtitle("Doorman doesn't know this router's ports. Diagnostics from Router, Diagnostics help to add it.")
            } else {
                Section {
                    JacksPicture(jacks: list) { open($0) }
                    Note("\(list.filter { $0.up }.count) of \(list.count) in use. Green: 1 Gbps or more. Orange: slower. Red mark: needs a look. Tap a port for its settings.")
                }
                if !bad.isEmpty {
                    Section("Needs a look") {
                        ForEach(bad) { p in DotRow(.orange, p.title + ": " + p.j["trouble"]["title"].string, p.j["trouble"]["text"].string) }
                    }
                }
                if isSwitch && !d["uplink"].exists && app.can("internet") {
                    Section {
                        TapRow("Which port leads to the main router?", "Doorman couldn't find out. Pick it, so it can't be turned off by mistake.") { pickUplink() }
                    }
                }
                Section(header: Text("Ports"), footer: Text(foot)) {
                    ForEach(list) { p in
                        Button { open(p) } label: { Text(p.title).foregroundStyle(Color.primary).subtitle(line(p)).multilineTextAlignment(.leading) }
                    }
                }
                if isSwitch && d["switch"].exists { whole(d["switch"], list) }
            }
        }
        .page("Ports and cables", ui)
        .onChange(of: app.reload) { _ in fresh = nil }
        .task(id: app.reload) { await live() }
    }

    private var foot: String {
        isSwitch ? "Changes undo themselves after 90 seconds if the switch can't be reached any more."
            : "Changes undo themselves after 90 seconds if the router can't be reached any more. The internet port can't be turned off here."
    }

    /// The speed of each port, from how much more went through it since the last look.
    private func live() async {
        let api = app.api
        var before = first
        while !Task.isCancelled {
            // A switch's small processor needs a second for this.
            try? await Task.sleep(nanoseconds: isSwitch ? 6_000_000_000 : 3_000_000_000)
            if Task.isCancelled { return }
            guard let now = try? await api.get("jacks", "fast=1"), now["ports"].exists else { continue }
            let seconds = now["time"].double - before["time"].double
            if seconds > 0.5 {
                let old = Dictionary(before["ports"].array.map { ($0["id"].string, Jack(j: $0)) }, uniquingKeysWith: { a, _ in a })
                var next: [String: (Double, Double)] = [:]
                for p in now["ports"].array.map({ Jack(j: $0) }) {
                    guard let o = old[p.id], p.down >= o.down, p.upload >= o.upload else { continue }
                    next[p.id] = ((p.down - o.down) * 8 / seconds, (p.upload - o.upload) * 8 / seconds)
                }
                rates = next
            }
            before = now
            fresh = now
        }
    }

    // MARK: Texts

    private func who(_ p: Jack) -> String? {
        guard let l = p.devices, !l.isEmpty else { return nil }
        return l.count == 1 ? names[l[0]] ?? l[0] : "\(l.count) devices"
    }
    private func jobTitle(_ id: String) -> String { d["jobs"].array.first { $0["id"].string == id }?["title"].text ?? id }
    private func kbit(_ k: Int) -> String { k <= 0 ? "no limit" : formatBits(Double(k) * 1000) }
    private func limit(_ p: Jack) -> String? { p.limitDown + p.limitUp == 0 ? nil : "↓ \(kbit(p.limitDown))  ↑ \(kbit(p.limitUp))" }

    private func line(_ p: Jack) -> String {
        if !p.on { return "Turned off" }
        var top: [String] = []
        if p.up {
            top.append(p.speed > 0 ? NetMap.speedName(p.speed) : "Linked")
            if p.uplink { top.append(p.wan ? "internet" : "to the main router") } else if let w = who(p) { top.append(w) }
        } else { top.append("Nothing plugged in") }
        var more: [String] = []
        if p.up, let r = rates[p.id], r.0 > 1000 || r.1 > 1000 { more.append("↓ \(formatBits(r.0))  ↑ \(formatBits(r.1))") }
        if let job = p.job, job != "lan" { more.append(job.isEmpty ? "Several VLANs" : jobTitle(job)) }
        if p.j["vlan"].int > 1 { more.append("VLAN \(p.j["vlan"].int)") }
        if let l = limit(p) { more.append("max " + l) }
        return [top.joined(separator: " · "), more.joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: One port

    private func set(_ p: Jack, _ done: String, _ v: [String: Any]) {
        app.act(done) { try await app.api.change("jack_set", ["id": p.id, "set": v]) }
    }

    private func open(_ p: Jack) {
        let can = d["can"], change = app.can("internet")
        ui.open {
            JackSheet(title: p.title, state: state(p), facts: facts(p), devices: p.uplink ? [] : (p.devices ?? []).map { names[$0] ?? $0 }, actions: change ? actions(p, can) : [])
        }
    }

    private func state(_ p: Jack) -> String {
        !p.on ? "Turned off" : !p.up ? "Nothing plugged in" : "Linked at " + (p.speed > 0 ? NetMap.speedName(p.speed) : "an unknown speed")
    }
    private func facts(_ p: Jack) -> String {
        var out: [String] = []
        if let t = p.j["trouble"]["text"].text { out.append(t) }
        if p.up {
            let errors = p.j["errors"].int
            out.append("Since the start: ↓ \(formatBytes(p.down)), ↑ \(formatBytes(p.upload)), " + (errors > 0 ? plural(errors, "damaged packet") : "no cable errors"))
        }
        let drops = p.j["drops"].int
        if drops > 0 { out.append("Link lost \(plural(drops, "time")) in the last hour") }
        return out.joined(separator: "\n")
    }

    private func actions(_ p: Jack, _ can: J) -> [JackAction] {
        var out: [JackAction] = [JackAction("Rename", "For example \"TV\" or \"Office\"") {
            ui.form("Name of " + p.title, [Field("Name", p.name, hint: "Empty: no name")]) { v in set(p, "Saved", ["name": v[0]]) }
        }]
        if can["jobs"].bool && !p.wan && !p.uplink {
            let now = p.job.map { $0.isEmpty ? "several VLANs" : jobTitle($0) } ?? "nothing"
            out.append(JackAction("Used for: " + now, "The home network, guests, or cameras without internet") { jobs(p) })
        }
        if can["vlan"].bool && !p.uplink {
            out.append(JackAction("VLAN \(p.j["vlan"].exists ? String(p.j["vlan"].int) : "?")", "Only when your main router sends this VLAN to the switch") { vlan(p) })
        }
        if can["limits"].bool { out.append(JackAction("Speed limit", limit(p) ?? "None") { limits(p) }) }
        if can["restart"].bool && p.on {
            out.append(JackAction("Restart the link", "Like unplugging the cable for 3 seconds") {
                let text = p.uplink ? "This port leads to the \(p.wan ? "internet" : "main router"): the connection is gone for up to a minute." : "What is plugged in loses its connection for a few seconds."
                ui.ask("Restart \(p.title)?", text, "Restart") { app.act("Restarting the link") { try await app.api.post("jack_restart", ["id": p.id]) } }
            })
        }
        if p.j["can_blink"].bool {
            out.append(JackAction("Blink its light", "For 30 seconds, to find this port") {
                app.act("\(p.title) blinks for 30 seconds") { try await app.api.post("jack_blink", ["id": p.id, "on": true] as [String: Any]) }
            })
        }
        if can["off"].bool && !p.uplink {
            if p.on {
                out.append(JackAction("Turn off", "Nothing plugged in here works then", danger: true) {
                    let lost = who(p).map { $0 + " loses its connection. " } ?? ""
                    ui.ask("Turn off \(p.title)?", lost + "It stays off, also after a restart, until you turn it on again.", "Turn off", danger: true) { set(p, "\(p.title) is off", ["on": false]) }
                })
            } else {
                out.append(JackAction("Turn on", nil) { set(p, "\(p.title) is on", ["on": true]) })
            }
        }
        return out
    }

    private func jobs(_ p: Jack) {
        if p.job == "" { ui.info("Several VLANs", "This port carries more than one network. Change it in Router, Interfaces."); return }
        let l = d["jobs"].array
        ui.choose("What is \(p.title) for?", l.map { Option($0["title"].string, $0["text"].string) }, now: l.firstIndex { $0["id"].string == p.job }) { i in
            let x = l[i], id = x["id"].string
            if id == p.job { return }
            if x["missing"].bool { ui.info("Guest", "Set up guest WiFi first, in the WiFi tab. After that this port can join it."); return }
            ui.ask("\(x["title"].string) on \(p.title)?", x["text"].string + ". What is plugged in reconnects and gets a new address. Fixed addresses and port forwards for it don't work there.", "Change") {
                set(p, "\(p.title): \(x["title"].string)", ["job": id])
            }
        }
    }

    private func vlan(_ p: Jack) {
        let now = p.j["vlan"].exists ? p.j["vlan"].int : 1
        ui.form("VLAN of " + p.title, [Field("VLAN number (1 = normal)", String(now), .number, needed: true)],
                note: "What is plugged in joins this VLAN. The cable to the main router carries it with its number (tagged), so the main router must have the same VLAN on that port. Otherwise the device has no connection.") { v in
            guard let n = Int(v[0]), n >= 1, n <= 4094 else { app.show("A number from 1 to 4094"); return }
            set(p, "\(p.title) is in VLAN \(n)", ["vlan": n])
        }
    }

    private func limits(_ p: Jack) {
        func text(_ k: Int) -> String {
            if k <= 0 { return "" }
            return k % 1000 == 0 ? String(k / 1000) : String(format: "%.1f", Double(k) / 1000)
        }
        ui.form("Speed limit of " + p.title, [Field("Download, Mbps", text(p.limitDown), .decimal, hint: "Empty: no limit"), Field("Upload, Mbps", text(p.limitUp), .decimal, hint: "Empty: no limit")],
                note: "For everything plugged in here together.") { v in
            let k: [Int] = v.map { t in t.isEmpty ? 0 : Double(t.replacingOccurrences(of: ",", with: ".")).map { $0 <= 1000 ? Int($0 * 1000) : -1 } ?? -1 }
            if k.contains(where: { $0 < 0 || ($0 > 0 && $0 < 64) }) { app.show("From 0.1 to 1000 Mbps"); return }
            set(p, "Saved", ["limit": ["down": k[0], "up": k[1]]])
        }
    }

    // MARK: The whole switch

    private func setSwitch(_ done: String, _ v: [String: Any]) {
        app.act(done) { try await app.api.change("switch_set", ["set": v]) }
    }

    private func pickUplink() {
        let l = jacks.filter { $0.up }
        ui.choose("Port to the main router", l.map { Option($0.title) } + [Option("Find it by itself")]) { i in
            let id = i < l.count ? l[i].id : ""
            app.act("Saved") { try await app.api.post("switch_set", ["set": ["uplink": id]]) }
        }
    }

    @ViewBuilder private func whole(_ s: J, _ list: [Jack]) -> some View {
        let can = d["can"], change = app.can("internet")
        Section("The whole switch") {
            if can["loop"].bool {
                SwitchRow("Loop detection", "Warns when a cable leads back to the switch, which slows down the whole network", on: s["loop"].bool) { on in
                    setSwitch(on ? "Loop detection is on" : "Loop detection is off", ["loop": on])
                }.disabled(!change)
            }
            if can["igmp"].bool {
                SwitchRow("IPTV and streams only where wanted", "IGMP snooping: such streams don't go to every port", on: s["igmp"].bool) { on in setSwitch("Saved", ["igmp": on]) }.disabled(!change)
            }
            if can["mirror"].bool {
                TapRow("Copy a port", s["mirror"].exists ? "\(name(s["mirror"]["from"].string, list)) is copied to \(name(s["mirror"]["to"].string, list)). Tap to stop"
                       : "Off. Sends all traffic of one port to another as well, to look at it with a computer") { mirror(list, s["mirror"].exists) }.disabled(!change)
            }
            if can["trunk"].bool {
                ForEach(s["trunks"].array, id: \.["id"].string) { t in
                    let from = t["ports"].strings, on = t["members"].strings
                    TapRow("Join ports \(name(from.first ?? "", list)) to \(name(from.last ?? "", list))",
                           on.isEmpty ? "Off. Two or more cables to the same device, as one faster link" : "Joined: " + on.map { name($0, list) }.joined(separator: ", ")) { trunk(t, list) }.disabled(!change)
                }
            }
            TapRow("Port to the main router", list.first { $0.uplink }.map { $0.title + (d["uplink_set"].bool ? ", picked by you" : ", found by itself") } ?? "Not known") { pickUplink() }.disabled(!change)
        }
    }
    private func name(_ id: String, _ list: [Jack]) -> String { list.first { $0.id == id }?.title ?? id }

    private func mirror(_ list: [Jack], _ on: Bool) {
        if on { setSwitch("Stopped", ["mirror": NSNull()]); return }
        ui.choose("Copy the traffic of", list.map { Option($0.title) }) { i in
            let from = list[i], rest = list.filter { $0.id != from.id && !$0.uplink }
            ui.choose("To", rest.map { Option($0.title) }) { k in
                let to = rest[k]
                ui.ask("Copy \(from.title) to \(to.title)?", "Everything \(from.title) sends and receives also goes to \(to.title), where a computer can read what isn't encrypted. Only do this on your own network.", "Copy") {
                    setSwitch("\(from.title) is copied to \(to.title)", ["mirror": ["from": from.id, "to": to.id]])
                }
            }
        }
    }

    private func trunk(_ t: J, _ list: [Jack]) {
        let ids = t["ports"].strings, members = t["members"].strings
        let from = list.filter { ids.contains($0.id) && !$0.uplink }
        ui.checks("Join which ports?", from.map { Option($0.title) }, on: from.map { members.contains($0.id) }, note: "Set up the other end the same way. None: not joined.") { on in
            let picked = from.indices.filter { on[$0] }.map { from[$0].id }
            if picked.count == 1 { app.show("Pick at least two, or none"); return }
            setSwitch(picked.isEmpty ? "Not joined any more" : "Joined. Set up the other end the same way", ["trunks": [t["id"].string: picked]])
        }
    }
}

private struct JackAction: Identifiable {
    let id = UUID()
    let title: String
    let sub: String?
    let danger: Bool
    let run: () -> Void
    init(_ title: String, _ sub: String?, danger: Bool = false, run: @escaping () -> Void) { self.title = title; self.sub = sub; self.danger = danger; self.run = run }
}

private struct JackSheet: View {
    let title: String
    let state: String
    let facts: String
    let devices: [String]
    let actions: [JackAction]
    @Environment(\.dismiss) var dismiss

    var body: some View {
        List {
            Section { Text(state).subtitle(facts.isEmpty ? nil : facts) }
            if !devices.isEmpty {
                Section(plural(devices.count, "device")) { ForEach(devices.indices, id: \.self) { Text(devices[$0]) } }
            }
            if !actions.isEmpty {
                Section { ForEach(actions) { a in TapRow(a.title, a.sub, danger: a.danger) { dismiss(); a.run() } } }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

/// The sockets, side by side as on the back of the router.
struct JacksPicture: View {
    let jacks: [Jack]
    let tap: (Jack) -> Void

    private var columns: [GridItem] {
        let n = jacks.count <= 6 ? jacks.count : jacks.count <= 16 ? (jacks.count + 1) / 2 : 8
        return Array(repeating: GridItem(.flexible(), spacing: 6), count: min(8, max(1, n)))
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(jacks) { p in
                Button { tap(p) } label: { socket(p) }.buttonStyle(.plain)
                    .accessibilityLabel(p.title + ", " + (!p.on ? "off" : p.up ? "in use" : "empty"))
            }
        }.padding(.vertical, 6)
    }

    private func color(_ p: Jack) -> Color { !p.on || !p.up ? .gray : p.speed == 0 || p.speed >= 1000 ? .green : .orange }
    private func text(_ p: Jack) -> String {
        if !p.on { return "off" }
        if !p.up { return "" }
        return p.speed == 0 ? "on" : p.speed >= 1000 ? NetMap.speedName(p.speed).replacingOccurrences(of: " Gbps", with: "G") : String(p.speed)
    }

    private func socket(_ p: Jack) -> some View {
        let used = p.on && p.up
        return VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                SocketShape().fill(color(p).opacity(used ? 0.24 : 0.08))
                    .overlay(SocketShape().stroke(color(p), style: StrokeStyle(lineWidth: 2, lineJoin: .round)))
                    .overlay(Text(text(p)).font(.caption2.bold()).foregroundStyle(used ? Color.primary : Color.secondary).padding(.bottom, 8))
                    .frame(maxWidth: 52).aspectRatio(1.16, contentMode: .fit)
                if p.warns { Circle().fill(Color.red).frame(width: 10, height: 10).offset(x: 4, y: -4) }
            }
            Text(p.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// A socket: wide, with the notch for the plug's clip below.
private struct SocketShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = r.height * 0.16
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - 2 * s))
        p.addLine(to: CGPoint(x: r.maxX - s, y: r.maxY - 2 * s))
        p.addLine(to: CGPoint(x: r.maxX - s, y: r.maxY - s))
        p.addLine(to: CGPoint(x: r.maxX - 2 * s, y: r.maxY - s))
        p.addLine(to: CGPoint(x: r.maxX - 2 * s, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + 2 * s, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + 2 * s, y: r.maxY - s))
        p.addLine(to: CGPoint(x: r.minX + s, y: r.maxY - s))
        p.addLine(to: CGPoint(x: r.minX + s, y: r.maxY - 2 * s))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - 2 * s))
        p.closeSubpath()
        return p
    }
}

// MARK: - A switch

/// Home on a switch: its sockets instead of the internet, WiFi and devices.
struct SwitchHome: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var ui: Popups
    let info: J
    let events: [J]
    let jacks: [Jack]

    var body: some View {
        let bad = jacks.filter { $0.warns }
        Section {
            DotRow(bad.isEmpty ? .green : .orange, bad.isEmpty ? "Switch is working" : "\(plural(bad.count, "port")) \(bad.count == 1 ? "needs" : "need") a look",
                   [info["model"].string, "running for " + formatDuration(info["uptime"].int)].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if !jacks.isEmpty {
            Section("Ports") {
                NavigationLink { PortsView() } label: { Text("Ports and cables").subtitle("\(jacks.filter { $0.up }.count) of \(jacks.count) in use") }
                ForEach(bad) { p in DotRow(.orange, p.title + ": " + p.j["trouble"]["title"].string, p.j["trouble"]["text"].string) }
            }
        }
        if !events.isEmpty {
            Section("Recent") {
                ForEach(events.indices, id: \.self) { i in Text(Alerts.line(events[i])).subtitle(Clock.stamp(events[i]["time"].int)) }
            }
        }
        if app.can("terminal") { Section { LinkRow("Terminal", "Command line on the switch", icon: "terminal") { RouterTerminal() } } }
        if app.can("restart") { Section { TapRow("Restart the switch", "Everything on its ports is offline for about a minute", danger: true) { app.askReboot(ui) } } }
    }
}

/// In the Devices and WiFi tabs of a switch.
struct NotOnSwitch: View {
    let title: String
    let text: String
    var body: some View { List { Section { Text(title).subtitle(text) } } }
}

// MARK: - DNS

/// Router, DNS: who looks up the names of websites, and whether that is encrypted.
struct DnsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var busy = false

    var body: some View {
        Loader(load: { try await $0.need("dns", since: "4.7.0") }) { d in
            List {
                switch d["via"].string {
                case "main": Text("The main router does this").subtitle("Devices ask it for the names of websites. Change DNS there.")
                case "none": Text("Not possible here").subtitle("This router has no dnsmasq.")
                default:
                    if d["login"].bool { Text("Connect AdGuard Home first").subtitle("It looks up the names on this router. Router, Ad blocking.") } else { settings(d) }
                }
            }
        }
        .page("DNS", ui)
    }

    @ViewBuilder private func settings(_ d: J) -> some View {
        let now = d["provider"].string, enc = d["encrypted"].bool, list = d["providers"].array, home = d["via"].string == "adguard"
        let mine = app.can("internet") && !busy
        if d["fallback"].bool {
            Section { DotRow(.orange, "Not encrypted right now", "\(title(now, list)) didn't answer over HTTPS, so the router asks it the normal way. It goes back by itself.") }
        }
        Section("Who looks up website names") {
            let isp = d["isp"].strings.joined(separator: ", ")
            choice("Automatic", home ? "What was set in AdGuard Home before" : "Your internet provider" + (isp.isEmpty ? "" : " (\(isp))"), now == "auto", mine) { set("auto", false, "Back to automatic") }
            ForEach(list, id: \.["id"].string) { p in
                choice(p["title"].string, p["text"].string, now == p["id"].string, mine) { set(p["id"].string, enc || home, p["title"].string + " looks up names now") }
            }
            if now == "custom" { choice("Your own servers", d["servers"].strings.joined(separator: "\n"), true, false) {} }
        }
        if list.contains(where: { $0["id"].string == now }) {
            Section {
                SwitchRow("Encrypted", "Your provider can't read which names are looked up", on: enc) { on in
                    if !on || home || d["installed"].bool { set(now, on, on ? "Lookups are encrypted" : "Not encrypted any more"); return }
                    ui.ask("Install https-dns-proxy?", "The router needs this small package for it. It comes from OpenWrt's own package list.", "Install") { set(now, true, "Lookups are encrypted") }
                }.disabled(!mine)
            }
        }
        if busy { Section { HStack { Text("Setting up, this can take a minute"); Spacer(); ProgressView() } } }
        Section {
            Note((home ? "AdGuard Home looks up the names on this router, so its servers are changed. Ad blocking stays on. " : "")
                 + "Blocked sites and safe search keep working. Every change is tested with a real lookup and taken back if it fails. The company you pick sees which names your home looks up. Your provider still sees which addresses you connect to.")
        }
    }

    private func title(_ id: String, _ list: [J]) -> String { list.first { $0["id"].string == id }?["title"].text ?? id }

    private func choice(_ title: String, _ sub: String, _ on: Bool, _ enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button { if !on { run() } } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary).subtitle(sub).multilineTextAlignment(.leading)
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }.disabled(!enabled && !on)
    }

    private func set(_ provider: String, _ encrypted: Bool, _ done: String) {
        busy = true
        Task {
            do {
                try await app.api.post("dns_set", ["set": ["provider": provider, "encrypted": encrypted] as [String: Any]])
                app.show(done)
            } catch { ui.info("DNS was not changed", error.localizedDescription.capitalizedFirst) }
            busy = false
            app.reload += 1
        }
    }

    static func summary(_ d: J) -> String {
        if d["via"].string == "adguard" { return "Through AdGuard Home" }
        if d["via"].string == "main" { return "The main router does this" }
        let p = d["provider"].string
        let name = ["auto": "Automatic", "custom": "Your own servers", "cloudflare": "Cloudflare", "google": "Google", "adguard": "AdGuard"][p] ?? p
        return name + (d["encrypted"].bool ? ", encrypted" : "")
    }
}

// MARK: - Speed tests

/// Router, Speed tests: the results over time, and a test every night.
struct SpeedsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("speeds", since: "4.7.0") }) { d in
            let list = d["entries"].array, can = d["can"].bool, test = app.can("tests")
            List {
                if !can { Section { Text("Not measured here").subtitle("Either the main router has the internet connection, or this router's processor is too slow for a true result.") } }
                Section {
                    if list.count >= 2 {
                        SpeedChart(list: Array(list.suffix(60))).frame(height: 180).padding(.vertical, 6)
                        Note(SpeedsView.average(list))
                    } else { Text(list.isEmpty ? "No results yet" : "One result so far").subtitle("The graph starts with the second test.") }
                    if test && can {
                        SlowRow("Test now", "About 30 seconds, on the router itself") { try await app.api.post("speedtest"); app.reload += 1 }
                    }
                }
                if can || d["on"].bool { nightly(d, test) }
                if !list.isEmpty { results(list, test) }
                Section { Note("Measured on the router itself, so WiFi doesn't matter. If someone uses the internet during the test, the result is lower. Results stay on the router: the last 200.") }
            }
        }
        .page("Speed tests", ui)
    }

    private func save(_ done: String, _ v: [String: Any]) { app.act(done) { try await app.api.post("speeds_set", ["set": v]) } }

    private func nightly(_ d: J, _ test: Bool) -> some View {
        let mb = d["megabytes"].int, at = d["time"].string
        let month = String(format: "%.1f", Double(mb) * 30 / 1000)
        return Section {
            SwitchRow("Test every night", "At \(at). Uses about \(mb) MB each time, \(month) GB a month", on: d["on"].bool) { on in save(on ? "Every night at \(at)" : "Off", ["on": on]) }.disabled(!test)
            if test && d["on"].bool {
                TapRow("At " + at, "Change the time") { ui.open { TimeForm(at: at) { t in save("Every night at \(t)", ["on": true, "time": t]) } } }
            }
            if d["upload_needs"].string == "curl" && app.can("software") {
                TapRow("Upload isn't measured", "Tap to install curl on the router") { app.act("curl installed") { try await app.api.post("install", ["package": "curl"]) } }
            }
        }
    }

    private func results(_ list: [J], _ test: Bool) -> some View {
        let last: [J] = Array(list.reversed().prefix(30))
        return Section("Results") {
            ForEach(last.indices, id: \.self) { i in Text(speeds(last[i])).subtitle(about(last[i])) }
            if test { TapRow("Clear", danger: true) { ui.ask("Clear the results?", "They can't be brought back.", "Clear", danger: true) { save("Cleared", ["clear": true]) } } }
        }
    }
    private func speeds(_ e: J) -> String { "↓ " + formatBits(e["down"].double) + (e["up"].exists ? "   ↑ " + formatBits(e["up"].double) : "") }
    private func about(_ e: J) -> String {
        Clock.stamp(e["time"].int) + (e["ping"].exists ? String(format: " · ping %.0f ms", e["ping"].double) : "") + (e["auto"].bool ? " · by itself" : "")
    }

    static func average(_ list: [J]) -> String {
        let v = list.map { $0["down"].double }.filter { $0 > 0 }
        guard let low = v.min() else { return "" }
        return "Download on average \(formatBits(v.reduce(0, +) / Double(v.count))), lowest \(formatBits(low))."
    }
    static func summary(_ s: J) -> String {
        (s["last"].exists ? "Last: " + formatBits(s["last"]["down"].double) : "No results yet") + (s["on"].bool ? " · every night" : "")
    }
}

private struct TimeForm: View {
    let save: (String) -> Void
    @State private var time: Date

    init(at: String, save: @escaping (String) -> Void) {
        self.save = save
        let p = at.split(separator: ":").compactMap { Int($0) }
        _time = State(initialValue: Calendar.current.date(bySettingHour: p.first ?? 4, minute: p.count > 1 ? p[1] : 10, second: 0, of: Date()) ?? Date())
    }
    var body: some View {
        Form { DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute) }
            .formBar("Test every night") {
                let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                save(String(format: "%02d:%02d", c.hour ?? 4, c.minute ?? 10))
                return true
            }
    }
}

/// Download and upload of the last tests as two lines.
struct SpeedChart: View {
    private struct Point: Identifiable { let id: String; let time: Date; let kind: String; let bps: Double }
    private let points: [Point]

    init(list: [J]) {
        var out: [Point] = []
        for (i, e) in list.enumerated() {
            let t = Date(timeIntervalSince1970: e["time"].double)
            out.append(Point(id: "d\(i)", time: t, kind: "Download", bps: e["down"].double))
            if e["up"].exists { out.append(Point(id: "u\(i)", time: t, kind: "Upload", bps: e["up"].double)) }
        }
        points = out
    }

    var body: some View {
        Chart(points) { p in
            LineMark(x: .value("Time", p.time), y: .value("Speed", p.bps)).foregroundStyle(by: .value("Kind", p.kind))
        }
        .chartForegroundStyleScale(["Download": Color.blue, "Upload": Color.orange])
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { v in
                AxisGridLine()
                AxisValueLabel { Text(formatBits(v.as(Double.self) ?? 0)) }
            }
        }
        .accessibilityLabel("Speed over time")
    }
}
