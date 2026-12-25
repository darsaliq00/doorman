import SwiftUI

// Lag when the line is busy (bufferbloat), SQM (the fix), and game mode.

enum Sqm {
    static func kbit(_ k: Int) -> String { k >= 1000 ? String(format: "%.1f Mbit/s", Double(k) / 1000) : "\(k) kbit/s" }

    /// Ask the line's real speed and turn SQM on at 90% of it.
    @MainActor static func askSpeed(_ app: AppState, _ ui: Popups) {
        ui.form("Your internet speed", [Field("Download, Mbit/s", "", .decimal, needed: true), Field("Upload, Mbit/s", "", .decimal, needed: true)],
                note: "Use what a speed test shows (fast.com, or Router, Diagnostics, Speed test). Doorman sets SQM to 90% of it, so the router controls the queue instead of the modem.",
                button: "Turn on") { v in
            let n = v.map { Double($0.replacingOccurrences(of: ",", with: ".")) ?? 0 }
            guard n[0] > 0, n[1] > 0 else { app.show("Enter both speeds"); return }
            let body: [String: Any] = ["download": Int(n[0] * 900), "upload": Int(n[1] * 900)]
            app.act("SQM on at 90% of your speed") { try await app.api.change("sqm_set", body) }
        }
    }

    @MainActor static func install(_ app: AppState, _ ui: Popups, _ names: [String]) {
        ui.ask("Install SQM?", "Installs \(names.joined(separator: ", ")) on the router. Nothing changes until you turn it on.", "Install") {
            PkgQueue.shared.run(app, "pkg_install", names, done: "SQM installed")
        }
    }
}

struct LagView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var fresh: J?
    @State private var testing = false

    var body: some View {
        Loader(load: { api -> (J, [J]) in
            let b = try await api.need("bloat")
            return (b, ((try? await api.get("bloat_history")) ?? J(nil))["tests"].array)
        }) { old, tests in
            let b = fresh ?? old
            List {
                result(b)
                if tests.count >= 2 { history(tests) }
                if app.can("tests") {
                    Section {
                        Button { ask() } label: {
                            HStack { Text(b["none"].bool ? "Run test" : "Test again"); Spacer(); if testing { ProgressView() } }
                        }.disabled(testing)
                    }
                }
                sqm(old["sqm"].exists ? old["sqm"] : b["sqm"])
                suggestion(b)
                if let tip = b["autorate_tip"].text { Section { Note(tip) } }
            }
        }
        .page("Lag and SQM", ui)
    }

    @ViewBuilder private func result(_ b: J) -> some View {
        if b["none"].bool {
            Section { Note("When someone downloads or uploads, games and calls can start lagging. This test pings while loading your line and grades the extra delay from A+ to F.") }
        } else {
            Section(footer: Text(b["note"].string)) {
                let g = b["grade"].string
                HStack(spacing: 14) {
                    Text(g).font(.largeTitle.bold()).foregroundStyle(LagView.color(g))
                    Text(gradeText(g))
                }
                LabeledContent("Idle ping", value: String(format: "%.0f ms", b["idle_ms"].double))
                if b["down"].exists { Text("While downloading").subtitle(load(b["down"])) }
                if b["up"].exists { Text("While uploading").subtitle(load(b["up"])) } else if b["upload_needs"].string == "curl" && app.can("software") {
                    SlowRow("Upload test needs curl", "Installs it on the router") {
                        try await app.api.post("install", ["package": "curl"])
                        app.show("curl installed")
                    }
                }
            }
        }
    }

    private func history(_ tests: [J]) -> some View {
        Section(header: Text("History"), footer: Text("Taller means more lag. A weekly test in Schedules builds this up by itself.")) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(tests.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(LagView.color(tests[i]["grade"].string)).frame(maxWidth: 18).frame(height: height(tests[i]))
                }
                Spacer(minLength: 0)
            }.frame(height: 56, alignment: .bottom)
            Text(plural(tests.count, "test") + " since \(Clock.stamp(tests[0]["time"].int)) · last \(tests[tests.count - 1]["grade"].string)").font(.footnote).foregroundStyle(.secondary)
        }
    }
    private func height(_ t: J) -> CGFloat {
        let idle = t["idle_ms"].double
        let worst = max(t["down_ms"].exists ? t["down_ms"].double : idle, t["up_ms"].exists ? t["up_ms"].double : idle)
        let added: Double = min(max(worst - idle, 0), 200)
        let part: Double = 0.12 + 0.88 * added / 200
        return CGFloat(56 * part)
    }

    @ViewBuilder private func sqm(_ s: J) -> some View {
        let missing = s["missing"].strings.isEmpty ? ["sqm-scripts"] : s["missing"].strings
        let installed = !s["installed"].exists || s["installed"].bool
        // Installed, but only with the example queue or no speeds yet: ask for the real ones.
        let ready = s["configured"].bool && (!s["interface_ok"].exists || s["interface_ok"].bool) && s["download"].int > 0
        Section(header: Text("SQM (smart queue)"), footer: Text("The fix for lag on a busy line: the router controls the queue instead of the modem.")) {
            if !installed {
                let partly = !missing.contains("sqm-scripts")
                Text(partly ? "SQM is missing parts" : "SQM isn't installed").subtitle(partly ? "Needs: " + missing.joined(separator: ", ") : nil)
                if app.can("software") { TapRow("Install") { Sqm.install(app, ui, missing + (missing.contains("luci-app-sqm") ? [] : ["luci-app-sqm"])) } }
            } else if ready {
                let stuck = s["enabled"].bool && s["running"].exists && !s["running"].bool
                let text = "\(s["interface"].string) · down \(Sqm.kbit(s["download"].int)) · up \(Sqm.kbit(s["upload"].int))" + (stuck ? "\nOn, but not shaping yet: set the speed again" : "")
                SwitchRow("SQM", text, on: s["enabled"].bool) { on in
                    app.act(on ? "SQM on" : "SQM off") { try await app.api.change("sqm_set", ["enabled": on]) }
                }.disabled(!app.can("internet"))
                if app.can("internet") {
                    TapRow("Set it from a speed test") { Sqm.askSpeed(app, ui) }
                    TapRow("Set the exact speeds") { exact(s) }
                }
            } else {
                Text("Installed, but not set up")
                if app.can("internet") { TapRow("Enter your internet speed") { Sqm.askSpeed(app, ui) } }
            }
        }
    }

    @ViewBuilder private func suggestion(_ b: J) -> some View {
        let s = b["suggest"], d = s["download"].int, u = s["upload"].int
        if s.exists && app.can("internet") {
            Section(header: Text("Suggested"), footer: Text(s["why"].string)) {
                TapRow("Set SQM to \(Sqm.kbit(d)) down" + (u > 0 ? ", \(Sqm.kbit(u)) up" : "")) {
                    ui.ask("Turn on SQM?", "Limits the line to \(Sqm.kbit(d)) down" + (u > 0 ? " and \(Sqm.kbit(u)) up" : "") + ", a little below its speed, so the router controls the queue instead of the modem. If the router stops answering, it undoes this within 90 seconds.", "Apply") {
                        let body: [String: Any] = u > 0 ? ["download": d, "upload": u] : ["download": d]
                        app.act("SQM set. Run the test again to check.") { try await app.api.change("sqm_set", body) }
                    }
                }
            }
        }
    }

    private func exact(_ s: J) {
        ui.form("SQM speeds", [Field("Download, kbit/s", s["download"].string, .number, needed: true), Field("Upload, kbit/s", s["upload"].string, .number, needed: true)],
                note: "Set both to about 90% of what a speed test shows without SQM. Lower means less lag, but less speed.") { v in
            guard let d = Int(v[0]), let u = Int(v[1]) else { app.show("Enter both speeds"); return }
            app.act("Saved") { try await app.api.change("sqm_set", ["download": d, "upload": u]) }
        }
    }

    private func ask() {
        ui.ask("Test lag under load?", "Your internet is fully used for about 30 seconds (download, then upload). Others at home may notice a short slowdown.", "Start") {
            testing = true
            Task {
                do { fresh = try await app.api.post("bloat_test"); app.reload += 1 } catch {
                    let m = error.localizedDescription
                    if m.contains("small-router") {
                        ui.info("Test is off on this router", m + "\n\nThis router is in small-router mode, so its CPU can't load the line fully and the result would be wrong.")
                    } else { app.show("Failed: " + m) }
                }
                testing = false
            }
        }
    }

    private func load(_ x: J) -> String {
        String(format: "%.0f ms (+%.0f ms) · grade ", x["ms"].double, x["increase_ms"].double) + x["grade"].string + " · " + formatBits(x["bps"].double)
    }
    static func color(_ g: String) -> Color { g.hasPrefix("A") ? .green : g == "B" || g == "C" ? .orange : .red }
    private func gradeText(_ g: String) -> String {
        switch g {
        case "A+", "A": return "Great: busy times won't make games or calls lag"
        case "B": return "Good: small lag when the line is busy"
        case "C": return "Fair: noticeable lag when someone downloads"
        case "D": return "Poor: games and calls lag badly when the line is busy"
        default: return "Bad: heavy lag when the line is busy. SQM should fix it"
        }
    }
}

// MARK: - Game mode

struct GameView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var ping: J?
    @State private var measuring = false

    var body: some View {
        Loader(load: { api -> (J, [Device]) in
            let g = try await api.need("game")
            return (g, try await api.get("list")["devices"].array.map { Device(j: $0) }.filter { $0.state == "approved" })
        }) { g, devices in
            let on = g["on"].bool, gamers = g["gamers"].strings
            List {
                Section(footer: Text("Traffic of your gaming devices goes first, big downloads last.")) {
                    switch g["needs_sqm"].string {
                    case "install":
                        Text("Game mode needs SQM").subtitle("SQM (smart queue) lets the router decide what goes first. Install it once, then set your line speed.")
                        if app.can("software") { TapRow("Install SQM") { Sqm.install(app, ui, ["sqm-scripts", "kmod-sched-ctinfo", "luci-app-sqm"]) } }
                    case "setup":
                        Text("Set your line speed").subtitle("SQM needs to know your internet speed to keep games smooth.")
                        if app.can("internet") { TapRow("Set speed") { Sqm.askSpeed(app, ui) } }
                    default:
                        SwitchRow("Game mode", on ? "\(plural(gamers.count, "gaming device")) first" : "All traffic treated the same", on: on) { v in
                            if v && gamers.isEmpty { pick(gamers, devices); return }
                            app.act(v ? "Game mode on" : "Game mode off") { try await app.api.post("game_set", ["on": v]) }
                        }.disabled(!app.can("internet"))
                        if app.can("internet") { TapRow("Gaming devices", gamers.isEmpty ? "None picked yet" : "\(gamers.count) picked") { pick(gamers, devices) } }
                        if on && !g["download_priority"].bool { Note("Uploads are prioritised. For downloads too, install kmod-sched-ctinfo on the router.") }
                    }
                }
                Section {
                    Button { Task { await measure() } } label: {
                        HStack { Text("Ping now").subtitle(pingText); Spacer(); if measuring { ProgressView() } }
                    }.disabled(measuring)
                }
            }
        }
        .page("Game mode", ui)
    }

    private var pingText: String {
        guard let p = ping else { return "Tap to measure" }
        return String(format: "%.0f ms · jitter %.1f ms · ", p["ping_ms"].double, p["jitter_ms"].double) + "\(p["lost"].int) lost of 5"
    }
    private func measure() async {
        measuring = true
        do { ping = try await app.api.need("game_ping") } catch { app.show("Failed: " + error.localizedDescription) }
        measuring = false
    }
    private func pick(_ now: [String], _ devices: [Device]) {
        ui.checks("Gaming devices", devices.map { Option($0.label, $0.online ? "Online" : nil) }, on: devices.map { now.contains($0.mac) }) { v in
            let macs = devices.indices.filter { v[$0] }.map { devices[$0].mac }
            app.act("Saved") { try await app.api.post("game_gamers", ["macs": macs]) }
        }
    }
}
