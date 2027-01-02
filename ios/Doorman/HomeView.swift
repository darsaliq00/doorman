import SwiftUI
import Charts

/// How the router and the home are doing, and what's used most.
struct HomeView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var look = Look.shared
    @StateObject private var ui = Popups()
    @State private var bps: J?
    /// Who is connected how. The router needs a moment for it, so Home doesn't wait.
    @State private var links: J?
    @State private var open: Place?
    @State private var testing = false

    struct Snap {
        let info: J; let health: J; let game: J; let today: J
        let enforce: Bool; let devices: [Device]; let events: [J]; let bps: J
        /// Only on a switch.
        var jacks: [Jack] = []
    }

    private static func load(_ api: Api) async throws -> Snap {
        async let i = api.get("info")
        async let h = api.get("health", "hours=24&minutes=180")
        async let s = api.get("speed")
        async let l = api.get("list")
        async let g = api.get("game")
        async let t = api.get("today")
        async let e = api.get("events", "since=0")
        let info = try await i
        if info["mode"].string == "switch" {
            let news: [J] = Array(((try? await e)?["events"].array ?? []).suffix(3).reversed())
            let jacks = (try? await api.get("jacks"))?["ports"].array ?? []
            return Snap(info: info, health: J(nil), game: J(nil), today: J(nil), enforce: false, devices: [], events: news, bps: J(nil), jacks: jacks.map { Jack(j: $0) })
        }
        let list = try await l
        let devices = list["devices"].array.map { Device(j: $0) }
        let events: [J] = Array(((try? await e)?["events"].array ?? []).suffix(3).reversed())
        return Snap(info: info, health: (try? await h) ?? J(nil), game: (try? await g) ?? J(nil), today: (try? await t) ?? J(nil),
                    enforce: list["enforce"].bool, devices: devices, events: events, bps: (try? await s)?["bps"] ?? J(nil))
    }

    var body: some View {
        Loader(load: { try await HomeView.load($0) }) { d in
            List {
                if d.info["mode"].string == "switch" {
                    update
                    if d.info["pending_change"].exists { pending }
                    SwitchHome(ui: ui, info: d.info, events: d.events, jacks: d.jacks)
                } else { whole(d) }
            }
            .task(id: app.currentId + d.info["mode"].string) { app.isSwitch = d.info["mode"].string == "switch" }
        }
        .navigationTitle("Home")
        .popups(ui)
        .navigationDestination(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) { if let open { open.page() } }
        .task(id: app.currentId) { await live() }
        .task(id: "\(app.currentId)-\(app.reload)") {
            // An access point that takes longer to say who is on it: look again.
            for _ in 0..<5 {
                guard let m = try? await NetOthers.loadAll(app.api), !Task.isCancelled else { return }
                links = m.map
                if !m.late { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    @ViewBuilder private func whole(_ d: Snap) -> some View {
        Group {
            update
            hero(d)
            if d.info["pending_change"].exists { pending }
            waiting(d)
            Section { tiles(d) }.listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            if app.can("terminal") { Section { PlaceRow(place: Places.tools[0]) } }
            favourites
        }
        Group {
            network(d)
            connection(d.health)
            Section { game(d.game) }
            recent(d.events)
            if app.can("restart", "wifi") { quick(d) }
            SupportCard()
        }
    }

    /// The speeds, every few seconds while Home is on the screen.
    private func live() async {
        bps = nil; links = nil
        let api = app.api
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { return }
            if let r = try? await api.get("speed") { bps = r["bps"] }
        }
    }

    // MARK: On top

    @ViewBuilder private var update: some View {
        if updates.routerBehind && !updates.hidden && app.can("software") {
            Section {
                Text("Doorman \(updates.latest ?? "") for your router").subtitle("The router has \(updates.router ?? "an older version")")
                TapRow("Update router") { updates.updateRouter(app, ui) }
                TapRow("Later") { updates.hidden = true }
            }
        }
    }

    private func hero(_ d: Snap) -> some View {
        let wan = d.info["wan"], up = wan["up"].bool
        let rates = (bps ?? d.bps).dict.values
        let down = rates.reduce(0.0) { $0 + $1["down"].double }, upload = rates.reduce(0.0) { $0 + $1["up"].double }
        let ping = d.health["minutes"].array.last?["net"]["avg"].double ?? 0
        let style = look.style
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Circle().fill(up ? Color(red: 0.42, green: 0.94, blue: 0.56) : Color(red: 1, green: 0.7, blue: 0.67)).frame(width: 12, height: 12)
                    Text(up ? "Online" : "Internet down").font(.title2.bold())
                    if up && ping > 0 { Text(String(format: "%.0f ms", ping)).font(.title3).opacity(0.85) }
                }
                HStack(spacing: 18) {
                    Label(formatBits(down), systemImage: "arrow.down")
                    Label(formatBits(upload), systemImage: "arrow.up")
                }.font(.title3.monospacedDigit().weight(.semibold))
                if up {
                    Text("\(wan["proto"].string.uppercased()) \(wan["ip"].string) · up \(formatDuration(wan["uptime"].int))").font(.footnote).opacity(0.85)
                }
                if let m = d.info["model"].text { Text(m).font(.footnote).opacity(0.85) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .listRowBackground(LinearGradient(colors: [style.from, style.to], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private var pending: some View {
        Section {
            Text("A change is waiting for confirmation").subtitle("The router undoes it by itself if the app can't confirm it.")
            if !app.rights.none { TapRow("Keep the change") { app.act("Change kept") { try await app.api.post("confirm") } } }
        }
    }

    /// With protection off new devices already have internet: nothing waits.
    @ViewBuilder private func waiting(_ d: Snap) -> some View {
        let list = d.enforce ? d.devices.filter { $0.state == "pending" } : []
        if !list.isEmpty {
            Section("Waiting for approval") {
                ForEach(list) { dev in
                    VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(dev.label).subtitle(dev.mac)
                        Spacer()
                        if app.can("devices") {
                            Button("Block") { app.act("Blocked") { try await app.api.post("block", ["mac": dev.mac]) } }.buttonStyle(.bordered).tint(.red)
                            Button("Approve") { app.act("Approved") { try await app.api.post("approve", ["mac": dev.mac]) } }.buttonStyle(.borderedProminent)
                        }
                    }
                    if app.can("devices") && dev.canOnly { Button("Internet only: try it first") { app.tryOnly(dev, ui) }.buttonStyle(.borderless).font(.footnote) }
                    }
                }
            }
        }
    }

    // MARK: Tiles

    private func tiles(_ d: Snap) -> some View {
        let s = d.health["summary"], i = d.info
        let waiting = d.devices.filter { $0.state == "pending" }.count
        let quality = !s.exists || s["minutes"].int == 0 ? "…" : s["alerting"].bool ? "Drops" : s["bad_minutes"].int > 0 ? "Mostly ok" : "Stable"
        let hot = i["temperature"].exists
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            tile("\(d.devices.filter(\.online).count)", "online of \(d.devices.count)") { app.tab = 1 }
            tile("\(waiting)", d.enforce ? "waiting for approval" : "not approved yet", d.enforce && waiting > 0 ? .orange : nil) { app.tab = 1 }
            tile(d.today["available"].bool ? formatBytes(d.today["total"].double) : "Off", "data today") { data(d.today) }
            tile(quality, "connection, 24 h", s["alerting"].bool ? .red : nil) { show("Outages") }
            tile(hot ? "\(i["temperature"].int) °C" : formatDuration(i["uptime"].int), hot ? "up \(formatDuration(i["uptime"].int))" : "router uptime") { show("Router status") }
            tile(formatBytes(i["memory"]["available"].double), "memory free") { show("Router status") }
        }
    }

    private func tile(_ value: String, _ label: String, _ color: Color? = nil, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 2) {
                Text(value).font(.headline).foregroundStyle(color ?? Color.primary).lineLimit(1).minimumScaleFactor(0.7)
                Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private func show(_ id: String) { open = Places.all(app).first { $0.id == id } }

    private func data(_ today: J) {
        if today["available"].bool || !app.can("software") { show("Data use"); return }
        ui.ask("Count data per device?", "Installs nlbwmon on the router (about 100 KB). It counts each device's download and upload, and keeps the numbers in the router's memory, so its flash isn't worn out (they start again after a restart).", "Install") {
            PkgQueue.shared.run(app, "pkg_install", ["nlbwmon"], done: "Data counting is on")
        }
    }

    // MARK: Favourites

    private var favourites: some View {
        let mine = app.favourites.compactMap { id in Places.all(app).first { $0.id == id } }
        return Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(mine) { p in favourite(p.id, p.icon) { open = p } }
                if mine.count < 6 { favourite(mine.isEmpty ? "Add favourites" : "Edit", mine.isEmpty ? "star" : "pencil") { edit() } }
            }
            if mine.count >= 6 { TapRow("Edit favourites") { edit() } }
        }.listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
    }

    private func favourite(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor).frame(height: 24)
                Text(title).font(.caption).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(Color.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private func edit() {
        let known = Places.all(app), saved = app.favourites
        // The ones in use first, in their order.
        let picked = saved.compactMap { id in known.first { $0.id == id } }
        let all = picked + known.filter { p in !saved.contains(p.id) }
        ui.checks("Favourites on Home", all.map { Option($0.id, $0.sub) }, on: all.map { saved.contains($0.id) }, note: "Up to 6.") { on in
            let ids = all.indices.filter { on[$0] }.map { all[$0].id }
            if ids.count > 6 { app.show("Up to 6: the first ones are used") }
            app.favourites = Array(ids.prefix(6))
        }
    }

    // MARK: Network and connection

    @ViewBuilder private func network(_ d: Snap) -> some View {
        if !d.devices.isEmpty {
            Section(header: Text("Your network"), footer: Text("Tap to open the map.")) {
                Button { show("Network map") } label: {
                    NetMapCanvas(map: map(d)).frame(height: 240).frame(maxWidth: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Network map. Opens the full map.")
            }
        }
    }
    private func map(_ d: Snap) -> NetMap {
        var m = NetMap(devices: d.devices, map: links ?? J(nil), up: d.info["wan"]["up"].bool, name: app.current?.name ?? "Router", protect: d.enforce)
        m.rates(bps ?? d.bps)
        return m
    }

    @ViewBuilder private func connection(_ h: J) -> some View {
        let s = h["summary"], minutes = h["minutes"].array
        Section("Connection · last 3 hours") {
            if s["minutes"].int == 0 { Text("Measuring…").subtitle("Doorman checks your connection every minute.") } else {
                Note(HomeView.quality(s, minutes))
                if !minutes.isEmpty { PingChart(minutes: minutes).frame(height: 130).padding(.vertical, 4) }
            }
            PlaceRow(place: Places.internet[5])
            if s["minutes"].int > 0 { ShareLink("Report for ISP", item: HomeView.report(s), subject: Text("Packet loss on my connection")) }
            Button { speedTest() } label: { HStack { Text("Speed test").subtitle("Measured on the router itself, about 30 seconds"); Spacer(); if testing { ProgressView() } } }.disabled(testing)
        }
    }

    /// Lines that answer no pings can't be measured, and say so.
    private static func quality(_ s: J, _ minutes: [J]) -> String {
        var loss: [String] = []
        if s["isp_minutes"].int > 0 || !s["isp_minutes"].exists { loss.append(String(format: "to ISP %.2f%%", s["isp_loss_pct"].double)) }
        if s["net_minutes"].int > 0 || !s["net_minutes"].exists { loss.append(String(format: "to internet %.2f%%", s["net_loss_pct"].double)) }
        if loss.isEmpty { return "The internet works, but nothing answers pings on this line, so lag and lost packets can't be measured." }
        let worst = minutes.map { $0["net"]["max"].double }.max() ?? 0
        var parts: [String] = []
        if s["avg_ping"].exists { parts.append(String(format: "Average %.0f ms, worst %.0f ms", s["avg_ping"].double, worst)) }
        parts.append(plural(s["bad_minutes"].int, "minute") + " with lost packets (24 h)")
        parts.append("loss " + loss.joined(separator: ", "))
        return parts.joined(separator: " · ")
    }

    private static func report(_ s: J) -> String {
        let w = s["worst"], gateway = s["isp_minutes"].int > 0 || !s["isp_minutes"].exists
        // Routers with Doorman 4.0.2 and older ping only 1.1.1.1.
        let to = s["net_minutes"].exists ? "1.1.1.1 and 8.8.8.8, the better of the two" : "1.1.1.1"
        var t = "Connection report from my router (last \(s["minutes"].int) minutes measured):\n"
        t += gateway ? "- Packet loss to your gateway \(s["gateway"].string): " + String(format: "%.2f%%\n", s["isp_loss_pct"].double)
            : "- Your gateway \(s["gateway"].string) doesn't answer pings, so loss is measured to the internet\n"
        t += "- Packet loss to the internet (\(to)): " + String(format: "%.2f%%\n", s["net_loss_pct"].double)
        t += "- Minutes with 3 or more lost pings out of 60: \(s["bad_minutes"].int)\n"
        if s["avg_ping"].exists { t += String(format: "- Average ping to the internet: %.1f ms\n", s["avg_ping"].double) }
        if w.exists {
            var lost: [String] = []
            if w["isp"].exists { lost.append("\(w["isp"]["lost"].int) of 60 pings lost to your gateway") }
            if w["net"].exists { lost.append("\(w["net"]["lost"].int) of 60 pings lost to the internet") }
            t += "- Worst minute: \(Clock.stamp(w["time"].int)), " + lost.joined(separator: ", ") + "\n"
        }
        if gateway { t += "\nMy router pings your gateway once a second. Loss there means packets are lost between my connection and your network." }
        return t + "\nPlease check my line and the equipment it connects to."
    }

    private func speedTest() {
        testing = true
        Task {
            do {
                let r = try await app.api.post("speedtest")
                let up = r["up_bps"].exists ? formatBits(r["up_bps"].double) : "needs curl"
                let text = "Download \(formatBits(r["down_bps"].double))\nUpload \(up)\n" + String(format: "Ping %.1f ms", r["ping_ms"].double) + ", loss \(r["loss"].int)%"
                if r["upload_needs"].string == "curl" && app.can("software") {
                    ui.ask("Speed test", text + "\n\nInstall curl on the router to test upload?", "Install curl") { app.act("curl installed") { try await app.api.post("install", ["package": "curl"]) } }
                } else { ui.info("Speed test", text) }
            } catch { app.show("Failed: " + error.localizedDescription) }
            testing = false
        }
    }

    // MARK: Below

    private func game(_ g: J) -> some View {
        LinkRow("Game mode", g["on"].bool ? "On · \(plural(g["gamers"].array.count, "gaming device")) first" : "Gaming devices go first, big downloads last", icon: "gamecontroller") { GameView() }
    }

    @ViewBuilder private func recent(_ list: [J]) -> some View {
        if !list.isEmpty {
            Section("Recent") {
                ForEach(list.indices, id: \.self) { i in Text(Alerts.line(list[i])).subtitle(Clock.stamp(list[i]["time"].int)) }
                LinkRow("Activity log", "Who changed what, with undo") { ActivityView() }
            }
        }
    }

    private func quick(_ d: Snap) -> some View {
        let lit = d.info["lights_on"].bool || !d.info["lights_on"].exists
        return Section("Quick actions") {
            if app.can("restart", "wifi") {
                TapRow("Restart WiFi") {
                    ui.ask("Restart WiFi?", "Every WiFi device drops off for a few seconds, this phone too.", "Restart") { app.act("WiFi restarting") { try await app.api.post("wifi_restart") } }
                }
            }
            if app.can("restart") {
                TapRow(lit ? "Router lights off" : "Router lights on") { app.act(lit ? "Lights off" : "Lights on") { try await app.api.post("lights", ["on": !lit]) } }
                TapRow("Restart the router", danger: true) { app.askReboot(ui) }
            }
        }
    }
}

/// Ping over time, with lost packets as red bars.
struct PingChart: View {
    private struct Point: Identifiable { let id: Int; let time: Date; let ping: Double?; let lost: Int }
    private let points: [Point]

    init(minutes: [J]) {
        points = minutes.enumerated().map { i, m in
            Point(id: i, time: Date(timeIntervalSince1970: m["time"].double), ping: m["net"]["avg"].exists ? m["net"]["avg"].double : nil,
                  lost: max(m["isp"]["lost"].int, m["net"]["lost"].int))
        }
    }

    private func lostHeight(_ lost: Int, _ top: Double) -> Double {
        let part: Double = 0.15 + Double(lost) / 20
        return top * min(1, part)
    }

    var body: some View {
        let highest: Double = points.compactMap(\.ping).max() ?? 0
        let top: Double = max(20, highest * 1.15)
        Chart {
            ForEach(points.filter { $0.lost > 0 }) { p in
                BarMark(x: .value("Time", p.time), y: .value("Lost", lostHeight(p.lost, top)), width: 3).foregroundStyle(Color.red.opacity(0.65))
            }
            ForEach(points.filter { $0.ping != nil }) { p in
                LineMark(x: .value("Time", p.time), y: .value("Ping", p.ping ?? 0)).foregroundStyle(Color.accentColor).interpolationMethod(.monotone)
            }
        }
        .chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { v in
                AxisGridLine()
                AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d)) ms") } }
            }
        }
        .accessibilityLabel("Ping in milliseconds, with lost packets in red")
    }
}

/// One small card, a week after the first start, until it is answered.
private struct SupportCard: View {
    @EnvironmentObject var app: AppState
    @AppStorage("support_card_done") private var done = false
    @AppStorage("first_start") private var first = 0.0

    var body: some View {
        if !done && first > 0 && Date().timeIntervalSince1970 - first > 7 * 86400 {
            Section {
                LinkRow("Enjoying Doorman?", "It's free and open source, made by one developer. A coffee helps keep it going.", icon: "heart") { SupportView() }
                TapRow("No thanks") { done = true; app.show("OK. It's always under Router, Support Doorman.") }
            }
        }
    }
}
