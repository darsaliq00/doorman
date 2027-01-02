import SwiftUI

// Router, Tools: status, outages, weekly report, open port check, schedules,
// activity log, system log, diagnostics.

// MARK: - Router status

struct StatusView: View {
    @EnvironmentObject var app: AppState
    @State private var fresh: J?

    var body: some View {
        Loader(load: { try await $0.need("router_status", "full=1", since: "4.3.0") }) { first in
            let s = fresh ?? first, found = s["problems"].array
            List {
                Section {
                    if found.isEmpty { DotRow(.green, "All good", "Nothing needs a look right now.") }
                    ForEach(found.indices, id: \.self) { i in
                        DotRow(found[i]["level"].string == "bad" ? .red : .orange, found[i]["title"].string, found[i]["detail"].string)
                    }
                }
                Section("Right now") { meters(s) }
                programs(s["programs"])
                Section(header: Text("This router"), footer: Text("Updates by itself while this page is open.")) {
                    Text(s["model"].text ?? "Router").subtitle(s["firmware"].string)
                    LabeledContent("Running for", value: formatDuration(s["uptime"].int))
                    let load = s["loads"].array.map(\.double)
                    if load.count == 3 {
                        Text("Load").subtitle(String(format: "%.2f · %.2f · %.2f", load[0], load[1], load[2]) + " (last 1, 5 and 15 minutes), \(plural(s["cores"].int, "core"))")
                    }
                }
            }
        }
        .navigationTitle("Router status")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if Task.isCancelled { return }
                if let r = try? await app.api.get("router_status", "full=1"), !r["error"].exists { fresh = r }
            }
        }
    }

    @ViewBuilder private func meters(_ s: J) -> some View {
        Meter(name: "Processor", value: "\(s["cpu"].int)%", part: s["cpu"].double / 100)
        used("Memory", s["memory"]["total"].double, s["memory"]["available"].double)
        used("Storage", s["storage"]["total"].double, s["storage"]["free"].double)
        let c = s["connections"]
        if c["max"].double > 0 { Meter(name: "Open connections", value: "\(c["now"].int) of \(c["max"].int)", part: c["now"].double / c["max"].double) }
        // From 30 °C (cool) to 105 °C (where chips slow down).
        if s["temperature"].exists { Meter(name: "Temperature", value: "\(s["temperature"].int) °C", part: (s["temperature"].double - 30) / 75) }
    }
    @ViewBuilder private func used(_ name: String, _ total: Double, _ free: Double) -> some View {
        if total > 0 { Meter(name: name, value: "\(formatBytes(free)) free of \(formatBytes(total))", part: (total - free) / total) }
    }

    @ViewBuilder private func programs(_ p: J) -> some View {
        let cpu = p["cpu"].array, mem = p["memory"].array
        if p.exists {
            Section("Busiest programs") {
                if cpu.isEmpty { Text("No program uses the processor much").foregroundStyle(.secondary) }
                ForEach(cpu.indices, id: \.self) { i in LabeledContent(cpu[i]["name"].string, value: String(format: "%.1f%%", cpu[i]["cpu"].double)) }
            }
            Section("Most memory") {
                ForEach(mem.indices, id: \.self) { i in LabeledContent(mem[i]["name"].string, value: formatBytes(mem[i]["memory"].double)) }
            }
        }
    }
}

/// A name and its value over a bar that turns orange, then red, as it fills up.
struct Meter: View {
    let name: String
    let value: String
    let part: Double
    var body: some View {
        let p = min(1, max(0.01, part))
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(name); Spacer(); Text(value).font(.callout).foregroundStyle(.secondary) }
            ProgressView(value: p).tint(p > 0.92 ? .red : p > 0.8 ? .orange : .accentColor)
        }.padding(.vertical, 2)
    }
}

// MARK: - Outages

struct OutagesView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    private let shown = 50

    static func cause(_ c: String) -> String {
        ["line": "No connection to the provider", "internet": "Connected, but no internet", "off": "Router was off"][c] ?? c
    }

    var body: some View {
        Loader(load: { try await $0.need("outages", since: "4.1.0") }) { d in
            let list = d["entries"].array, now = d["current"]
            List {
                if now.exists {
                    Section { DotRow(.red, "Internet is down now", "Since \(Clock.stamp(now["start"].int)) · \(OutagesView.cause(now["cause"].string))") }
                }
                if d["cycle"].exists { cycle(d["cycle"]) }
                Section("In total") {
                    Text("Last 7 days").subtitle(total(d["week"]))
                    Text("Last 30 days").subtitle(total(d["month"]))
                }
                Section(header: Text("Outages"), footer: Text(list.count > shown ? "\(list.count - shown) older ones are in the shared report." : "")) {
                    if list.isEmpty { Text("None recorded").subtitle(d["on"].bool ? "Outages show up here once the internet is back." : "Recording is off.") }
                    ForEach(list.prefix(shown).indices, id: \.self) { i in
                        let e = list[i], from = e["start"].int, to = e["end"].int
                        HStack {
                            Text(OutagesView.cause(e["cause"].string)).subtitle(Clock.span(from, to))
                            Spacer()
                            Text(Clock.length(to - from)).foregroundStyle(.secondary)
                        }
                    }
                    if !list.isEmpty { share(d, list) }
                }
                Section(header: Text("Recording"), footer: Text("Times are exact to about a minute. \"Router was off\" can be a power cut or a pulled plug: the router can't tell which. Its start can be up to 5 minutes early (15 on small routers).")) {
                    SwitchRow("Record outages", "Also how long the router itself was off, for example in a power cut", on: d["on"].bool) { on in
                        app.act(on ? "Recording outages" : "Stopped recording. The list stays") { try await app.api.post("outages_set", ["on": on]) }
                    }.disabled(!app.can("system"))
                    if app.can("system") && !list.isEmpty {
                        TapRow("Clear log", "Deletes every entry on the router", danger: true) {
                            ui.ask("Clear the outage log?", "All \(list.count) entries are deleted on the router. This can't be undone.", "Clear", danger: true) {
                                app.act("Log cleared") { try await app.api.post("outages_clear") }
                            }
                        }
                    }
                }
            }
        }
        .page("Outages", ui)
    }

    /// The provider hangs up a fixed time after every dial. Dialling at night moves that to the night.
    private func cycle(_ c: J) -> some View {
        let half = (c["every"].int + 900) / 1800, next = c["next"].int, planned = c["scheduled"].bool
        let every = half % 2 == 0 ? "\(half / 2)" : "\(half / 2).5"
        // In steps: the compiler gives up on one long sum.
        var text = "The last \(c["count"].int) connections that ended by themselves lasted equally long. Last time \(Clock.stamp(c["last"].int))"
        text += next > 0 ? ", next probably \(Clock.stamp(next))." : "."
        text += planned ? " A reconnect is scheduled, so it should stop soon." : " Reconnecting at night moves it to when nobody notices."
        let line = text
        return Section {
            DotRow(.orange, "Your provider seems to reset the connection every \(every) hours", line)
            if !planned && app.can("system") {
                TapRow("Schedule a reconnect") {
                    ui.open {
                        TaskForm(actions: [("wan_reconnect", "Reconnect the internet")]) { body in
                            app.act("Scheduled") { try await app.api.post("schedule_add", body) }
                        }
                    }
                }
            }
        }
    }

    private func total(_ t: J) -> String {
        let n = t["count"].int, off = t["off_count"].int
        let net = n == 0 ? "No outages" : plural(n, "outage") + ", \(Clock.length(t["seconds"].int)) without internet"
        return net + (off > 0 ? "\nRouter off \(plural(off, "time")), \(Clock.length(t["off_seconds"].int))" : "")
    }

    @ViewBuilder private func share(_ d: J, _ all: [J]) -> some View {
        // A power cut at home isn't the provider's fault: only their outages go in.
        let list = all.filter { $0["cause"].string != "off" }
        if !list.isEmpty {
            ShareLink(item: report(d["month"], list), subject: Text("Internet outages on my connection")) { Text("Share with ISP") }
        }
    }
    private func report(_ m: J, _ list: [J]) -> String {
        var s = "Internet outages recorded by my router:\nLast 30 days: \(plural(m["count"].int, "outage")), \(Clock.length(m["seconds"].int)) without internet.\n\n"
        for e in list {
            let from = e["start"].int, to = e["end"].int
            s += "- \(Clock.span(from, to)) (\(Clock.length(to - from))): \(OutagesView.cause(e["cause"].string).lowercased())\n"
        }
        return s + "\nMy router was switched on during all of these. Please check my line and the equipment it connects to.\n"
    }
}

// MARK: - Weekly report

struct WeeklyView: View {
    var body: some View {
        Loader(load: { try await $0.need("weekly", since: "4.1.0") }) { r in
            let lines = self.lines(r)
            List {
                Section(footer: Text(r["counted"].bool ? "" : "Data use isn't counted on this router. Turn it on under Devices, Data use.")) {
                    ForEach(lines.indices, id: \.self) { i in Text(lines[i].0).subtitle(lines[i].1) }
                }
            }
        }
        .navigationTitle("Last 7 days")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func lines(_ r: J) -> [(String, String)] {
        var out: [(String, String)] = []
        if r["counted"].bool {
            out.append(("Data used", "↓ \(formatBytes(r["down"].double)) ↑ \(formatBytes(r["up"].double))"))
            let top = r["top"].array.prefix(3).map { "\($0["name"].string) (\(formatBytes($0["bytes"].double)))" }
            if !top.isEmpty { out.append(("Most by", top.joined(separator: ", "))) }
        }
        let o = r["outages"]
        if o["on"].bool {
            let n = o["count"].int, off = o["off_count"].int
            out.append(("Outages", (n == 0 ? "None" : "\(n), \(Clock.length(o["seconds"].int)) in all") + (off > 0 ? "; router off \(plural(off, "time"))" : "")))
        }
        let new = r["new_devices"].strings
        out.append(("New devices", new.isEmpty ? "None" : new.prefix(5).joined(separator: ", ") + (new.count > 5 ? " and \(new.count - 5) more" : "")))
        for c in r["children"].array { out.append((c["name"].string, ScreenTime.week(c))) }
        if r["avg_ping"].exists { out.append(("Average ping", String(format: "%.0f ms", r["avg_ping"].double))) }
        return out
    }
}

// MARK: - Open port check

struct PortCheckView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var fresh: J?
    @State private var busy = false

    var body: some View {
        Loader(load: { try await $0.need("ports", since: "4.1.0") }) { old in
            let r = fresh ?? old
            List {
                if r["time"].int > 0 { result(r) } else {
                    Section { Note("The router tries to connect to 14 well-known risky ports on every device that is online at home. It only connects, it doesn't log in or change anything. This takes up to half a minute.") }
                }
                if app.can("tests") {
                    Button { Task { await scan() } } label: {
                        HStack { Text(r["time"].int > 0 ? "Check again" : "Check now"); Spacer(); if busy { ProgressView() } }
                    }.disabled(busy)
                }
            }
        }
        .page("Open port check", ui)
    }

    private func scan() async {
        busy = true
        do { fresh = try await app.api.post("ports_scan") } catch { app.show("Failed: " + error.localizedDescription) }
        busy = false
    }

    @ViewBuilder private func result(_ r: J) -> some View {
        let devices = r["devices"].array, open = r["forwards"].array
        if !open.isEmpty {
            Section(header: Text("Open to the whole internet"), footer: Text("You find these under Router, Port forwarding.")) {
                ForEach(open.indices, id: \.self) { i in
                    let risky = open[i]["risky"].text
                    DotRow(risky != nil ? .red : .blue, "Port \(open[i]["port"].string) to \(open[i]["device"].string)",
                           risky.map { $0 + ": risky, better remove this port forward" } ?? "A port forward you or someone else made")
                }
            }
        }
        Section(header: Text("Devices at home"), footer: Text("Checked \(plural(r["checked"].int, "device")) on \(Clock.stamp(r["time"].int)). Devices that were off, or that hide from the router, aren't in this list.")) {
            if devices.isEmpty { DotRow(.green, "Nothing risky found", "None of the well-known risky ports answered") }
            ForEach(devices.indices, id: \.self) { i in
                let ports = devices[i]["ports"].array
                DotRow(ports.contains { $0["high"].bool } ? .red : .orange, devices[i]["name"].string,
                       ports.map { "\($0["name"].string) (port \($0["port"].int)): \($0["why"].string)" }.joined(separator: "\n"))
            }
        }
    }
}

// MARK: - Schedules

struct SchedulesView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    private static let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        Loader(load: { try await $0.need("schedules") }) { r in
            let list = r["schedules"].array
            List {
                Section(footer: Text("Runs on the router, so it works even when your phone is off. Times are the router's clock.")) {
                    if list.isEmpty { Note("Nothing scheduled. Ideas: restart the router every Monday at 4:00, reconnect the internet at night, guest WiFi off at 23:00, a lag test every Sunday night.") }
                    ForEach(list, id: \.["id"].string) { s in
                        SwitchRow(Clock.show(s["time"].string) + "  " + s["title"].string, SchedulesView.when(s), on: s["enabled"].bool) { on in
                            app.act(on ? "Schedule on" : "Schedule off") { try await app.api.post("schedule_set", ["id": s["id"].string, "enabled": on]) }
                        }
                        .disabled(!app.can("system"))
                        .swipeActions {
                            if app.can("system") { Button("Remove", role: .destructive) { remove(s) } }
                        }
                    }
                }
                if app.can("system") {
                    TapRow("Add a schedule") { add(r["actions"], r["once"].bool) }
                    if !list.isEmpty {
                        TapRow("Remove a schedule", danger: true) {
                            ui.choose("Remove which?", list.map { Option(Clock.show($0["time"].string) + "  " + $0["title"].string, SchedulesView.when($0)) }) { remove(list[$0]) }
                        }
                    }
                }
            }
        }
        .page("Schedules", ui)
    }

    /// The days it runs on, or the one day.
    static func when(_ s: J) -> String {
        guard let date = s["date"].text else { return days(s["days"].string) }
        let p = date.split(separator: "-").compactMap { Int($0) }
        var day = date
        if p.count == 3, let d = Calendar(identifier: .gregorian).date(from: DateComponents(year: p[0], month: p[1], day: p[2])) {
            day = d.formatted(date: .abbreviated, time: .omitted)
        }
        return s["missed"].bool ? day + ": missed, the router was off then" : "Once, on " + day
    }

    static func days(_ s: String) -> String {
        let d = s.compactMap { Int(String($0)) }.filter { (1...7).contains($0) }
        return d.count == 7 ? "Every day" : d.map { names[$0 - 1] }.joined(separator: ", ")
    }

    private func remove(_ s: J) {
        ui.ask("Remove this schedule?", "\(Clock.show(s["time"].string)) \(s["title"].string), \(SchedulesView.when(s)).", "Remove", danger: true) {
            app.act("Removed") { try await app.api.post("schedule_del", ["id": s["id"].string]) }
        }
    }

    private func add(_ actions: J, _ once: Bool) {
        ui.open {
            TaskForm(actions: actions.dict.map { ($0.key, $0.value.string) }.sorted { $0.1 < $1.1 }, canOnce: once) { body in
                @MainActor func save() { app.act("Scheduled") { try await app.api.post("schedule_add", body) } }
                if body["action"] == "wifi_off" {
                    ui.ask("Turn all WiFi off?", "Every WiFi device disconnects, including extenders and mesh points that connect over WiFi. Add a \"Turn WiFi on\" schedule too, or WiFi stays off until the router restarts.", "Schedule") { save() }
                } else { save() }
            }
        }
    }
}

/// What, when and on which days. canOnce: the router can also run one on a date (4.13.0).
struct TaskForm: View {
    let actions: [(String, String)]
    var canOnce = false
    /// What to send to the router: action and time, with days or a date.
    let save: ([String: String]) -> Void
    @State private var action = ""
    @State private var time = Clock.date("04:00")
    @State private var days: Set<Int> = Set(1...7)
    @State private var once = false
    @State private var day = Date().addingTimeInterval(86_400)

    var body: some View {
        Form {
            Section("What should happen?") {
                Picker("Action", selection: $action) {
                    ForEach(actions.indices, id: \.self) { i in Text(actions[i].1).tag(actions[i].0) }
                }.pickerStyle(.inline).labelsHidden()
            }
            Section("When?") {
                DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                if canOnce { Toggle("Only once", isOn: $once) }
                if once { DatePicker("Day", selection: $day, displayedComponents: .date) } else { weekdays }
            }
        }
        .formBar("Add a schedule", ok: !action.isEmpty && (once || !days.isEmpty), button: "Add") {
            var body = ["action": action, "time": Clock.hm(time)]
            if once { body["date"] = TaskForm.iso(day) } else { body["days"] = days.sorted().map { String($0) }.joined() }
            save(body)
            return true
        }
    }

    private var weekdays: some View {
        ForEach(1...7, id: \.self) { d in
            Toggle(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][d - 1],
                   isOn: Binding(get: { days.contains(d) }, set: { if $0 { days.insert(d) } else { days.remove(d) } }))
        }
    }

    /// 2027-01-31, whatever calendar the phone uses.
    private static func iso(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - Activity log

struct ActivityView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("log", "n=100")["entries"].array }) { list in
            List {
                if list.isEmpty { Note("No changes yet. Everything changed from the app shows up here.") }
                ForEach(list.indices, id: \.self) { i in row(list[i]) }
            }
        }
        .page("Activity log", ui)
    }

    private func row(_ e: J) -> some View {
        HStack {
            Text(e["text"].string.capitalizedFirst).subtitle(Clock.stamp(e["time"].int) + " · " + e["who"].string + (e["undone"].bool ? " · undone" : ""))
            Spacer()
            if !app.rights.none && e["can_undo"].bool {
                Button("Undo") {
                    ui.ask("Undo this change?", "\"\(e["text"].string)\" is put back as it was. If the router stops answering, it undoes the undo within 90 seconds.", "Undo") {
                        app.act("Undone") { try await app.api.change("undo", ["id": e["id"].int]) }
                    }
                }.buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - System log

struct SystemLogView: View {
    struct Line: Identifiable { let id: Int; let time: String; let text: String; let problem: Bool; let raw: String }
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var query = ""
    @State private var problems = false
    private let shown = 300

    var body: some View {
        Loader(load: { api in SystemLogView.parse(try await api.need("syslog", "n=1000", since: "4.3.0")["text"].string) }) { lines in
            let words = query.lowercased().split(separator: " ").map(String.init)
            let found = lines.filter { l in (!problems || l.problem) && words.allSatisfy { l.raw.lowercased().contains($0) } }
            List {
                Section(footer: Text(count(found.count, lines.count))) {
                    Picker("Show", selection: $problems) {
                        Text("Everything").tag(false)
                        Text("Problems").tag(true)
                    }.pickerStyle(.segmented)
                    if !found.isEmpty {
                        TapRow("Share these lines") {
                            ui.ask("Share these \(found.count) lines?", "Passwords and keys are taken out, but names and addresses of your devices are in it. Look through it before you post it somewhere.", "Share") {
                                // Oldest first, as logs are read.
                                let text = String(found.reversed().map(\.raw).joined(separator: "\n").suffix(200_000))
                                app.shareText("router-log.txt", Data(text.utf8), ui)
                            }
                        }
                    }
                }
                Section {
                    ForEach(found.prefix(shown)) { l in
                        VStack(alignment: .leading, spacing: 2) {
                            if !l.time.isEmpty { Text(l.time).font(.caption2).foregroundStyle(.secondary) }
                            Text(l.text).font(.caption.monospaced()).foregroundStyle(l.problem ? Color.orange : Color.primary).textSelection(.enabled)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search the log")
        }
        .page("System log", ui)
    }

    private func count(_ n: Int, _ all: Int) -> String {
        if n == 0 { return problems && query.isEmpty ? "No warnings or errors in the last \(all) lines." : "Nothing found." }
        return n > shown ? "The newest \(shown) of \(n) lines, newest first." : "\(plural(n, "line")), newest first."
    }

    /// "Fri Dec 25 00:28:11 2026 daemon.info dnsmasq[123]: text", newest first.
    static func parse(_ s: String) -> [Line] {
        let bad: Set<String> = ["warn", "warning", "err", "error", "crit", "alert", "emerg"]
        let rows = s.split(separator: "\n").map(String.init).filter { !$0.trimmed.isEmpty }
        return rows.reversed().enumerated().map { i, raw in
            let p = raw.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true).map(String.init)
            guard p.count == 7, p[3].contains(":"), Int(p[4]) != nil, let dot = p[5].firstIndex(of: ".") else {
                return Line(id: i, time: "", text: raw, problem: false, raw: raw)
            }
            return Line(id: i, time: "\(p[1]) \(p[2]) \(p[3])", text: p[6], problem: bad.contains(String(p[5][p[5].index(after: dot)...])), raw: raw)
        }
    }
}

extension AppState {
    /// Hand a file to the share sheet.
    func shareText(_ name: String, _ data: Data, _ ui: Popups) {
        do {
            let u = try shareFile(name, data)
            ui.share(u)
        } catch { show("Failed: " + error.localizedDescription) }
    }
}

extension Popups {
    func share(_ u: URL) { sheetOnly { ShareSheet(items: [u]).ignoresSafeArea() } }
}

// MARK: - Diagnostics

struct DiagnosticsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var busy = ""

    var body: some View {
        List {
            Section("Run on the router") {
                if app.can("tests") {
                    tool("Ping", "Is a site or device answering?") { ask("Ping", "1.1.1.1") { try await app.api.post("ping", ["host": $0, "count": 10])["output"].string } }
                    tool("Traceroute", "Where along the way do packets get lost?") { ask("Traceroute", "8.8.8.8") { try await app.api.post("traceroute", ["host": $0])["output"].string } }
                    tool("Speed test", "Measured on the router itself, about 30 seconds") {
                        run("Speed test") {
                            let r = try await app.api.post("speedtest")
                            return "Download  \(formatBits(r["down_bps"].double))\nUpload    " + (r["up_bps"].exists ? formatBits(r["up_bps"].double) : "needs curl on the router (Store)")
                                + String(format: "\nPing      %.1f ms", r["ping_ms"].double) + "\nLoss      \(r["loss"].int)%"
                        }
                    }
                }
                if app.can("tests", "logs") { LinkRow("Open port check", "Risky services on your devices, and ports open to the internet") { PortCheckView() } }
            }
            Section("When something doesn't work") {
                LinkRow("Router check", "Can this router run every Doorman feature? What to fix") { DoctorView() }
                if app.can("logs") {
                    tool("Send diagnostics", "A report for the developer (no passwords)") {
                        busy = "Send diagnostics"
                        Task {
                            do {
                                let r = try await app.api.post("diagnostics")
                                app.shareText(r["name"].text ?? "doorman-diagnostics.txt", Data(r["text"].string.utf8), ui)
                            } catch { app.show("Failed: " + error.localizedDescription) }
                            busy = ""
                        }
                    }
                }
            }
        }
        .page("Diagnostics", ui)
    }

    private func tool(_ title: String, _ sub: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack { Text(title).subtitle(sub).multilineTextAlignment(.leading); Spacer(); if busy == title { ProgressView() } }
        }.disabled(!busy.isEmpty)
    }

    private func ask(_ title: String, _ start: String, _ work: @escaping (String) async throws -> String) {
        ui.form(title + " from the router", [Field("Address or name", start, .address, needed: true)], button: "Run") { v in
            run(title) { try await work(v[0]) }
        }
    }

    private func run(_ title: String, _ work: @escaping () async throws -> String) {
        busy = title
        Task {
            do { let t = try await work(); ui.output(title, t) } catch { app.show("Failed: " + error.localizedDescription) }
            busy = ""
        }
    }
}

/// doorman doctor: what this router can do, and what to fix.
struct DoctorView: View {
    var body: some View {
        Loader(load: { try await $0.need("doctor") }) { r in
            let checks = r["checks"].array
            List {
                Section {
                    DotRow(r["ok"].bool ? .green : .red, r["ok"].bool ? "This router can run Doorman" : "Something needs fixing",
                           r["router"]["model"].string + "\nOpenWrt \(r["openwrt"]["version"].string) · \(r["openwrt"]["target"].string)")
                }
                Section {
                    ForEach(checks.indices, id: \.self) { i in
                        let c = checks[i], level = c["level"].string
                        let fix = level == "ok" ? nil : c["fix"].text
                        DotRow(level == "ok" ? .green : level == "fail" ? .red : level == "warn" ? .orange : .gray, c["title"].string,
                               [c["detail"].text, fix.map { "Fix: " + $0 }].compactMap { $0 }.joined(separator: "\n"))
                    }
                }
            }
        }
        .navigationTitle("Router check")
        .navigationBarTitleDisplayMode(.inline)
    }
}
