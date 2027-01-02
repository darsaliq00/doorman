import SwiftUI
import UIKit

// Pages of 4.12.0: the page of a device, smart plugs and lights, and downloads onto the router's USB drive.

private let since = "4.12.0"

// MARK: - The page of a device

/// Which pages a printer, camera or storage box has (router: devpage.uc).
struct DevicePagesView: View {
    let mac: String
    let label: String
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("page_look", "mac=" + mac, since: since) }) { d in
            let pages = d["pages"].array
            List {
                if pages.isEmpty {
                    Section { Text("No page found").subtitle("\(label) is online, but it doesn't answer on any of the usual ports for web pages. Many phones, TVs and bulbs have none.") }
                } else {
                    Section(footer: Text("At home the page opens straight. From away your router passes it on over Tailscale, only to this phone, until you close it. Encrypted pages open only at home.")) {
                        ForEach(pages.indices, id: \.self) { i in
                            let p = pages[i]
                            LinkRow(Self.name(p), "Port \(p["port"].int)" + (p["https"].bool ? ", encrypted" : ""), icon: "globe") {
                                RouterWebView(page: .device(DevicePage(mac: mac, name: label, ip: d["ip"].string, port: p["port"].int, https: p["https"].bool)))
                            }
                        }
                    }
                }
            }
        }
        .page("Pages of " + label, ui)
    }

    static func name(_ p: J) -> String {
        if let t = p["title"].text { return t }
        switch p["port"].int {
        case 80, 443: return "Main page"
        case 631: return "Printing (IPP)"
        case 5000, 5001: return "Storage box"
        case 8123: return "Home Assistant"
        case 8096: return "Jellyfin"
        case 32400: return "Plex"
        case 8006: return "Proxmox"
        default: return "Another page"
        }
    }
}

struct DevicePage: Equatable {
    let mac: String, name: String, ip: String
    let port: Int
    let https: Bool
    var url: URL? { URL(string: "\(https ? "https" : "http")://\(ip):\(port)/") }
}

// MARK: - Smart plugs and lights

/// Tasmota, Shelly and WLED, asked by the router at home, without a cloud (router: smart.uc).
struct SmartView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var looking = false

    var body: some View {
        Loader(load: { try await $0.need("smart", since: since) }) { d in
            let all = d["devices"].array, rules = d["rules"].array, now = d["now"].int
            List {
                if all.isEmpty {
                    Section { Text("Turn plugs and lights at home on and off from here, also from away. The router talks to them itself: no account, no cloud, and it works without internet.\n\nWorks with Tasmota, Shelly and WLED.") }
                }
                ForEach(all.indices, id: \.self) { i in device(all[i], rules.filter { $0["mac"].string == all[i]["mac"].string }, now) }
                Section(footer: Text("Set times are kept on the router, so they also run when no phone is at home.")) {
                    if app.can("devices") {
                        TapRow(looking ? "Looking, up to a minute…" : all.isEmpty ? "Look for plugs and lights" : "Look for more") { find() }.disabled(looking)
                    }
                }
            }
        }
        .page("Smart plugs and lights", ui)
    }

    @ViewBuilder private func device(_ x: J, _ rules: [J], _ now: Int) -> some View {
        let mac = x["mac"].string, name = x["name"].string, parts = x["parts"].array, may = app.can("devices")
        Section(name) {
            if parts.isEmpty { Text("Doesn't answer").subtitle("No power, or it left the WiFi") }
            ForEach(parts.indices, id: \.self) { i in
                let p = parts[i], id = p["id"].string, light = p["type"].string == "light"
                SwitchRow((light ? "Light" : "Plug") + (parts.count > 1 ? " \(i + 1)" : ""), Self.state(p, now), on: p["on"].bool) { on in turn(mac, id, on, nil) }.disabled(!may)
                if light && p["on"].bool && p["level"].exists && may {
                    TapRow("Brightness", "\(p["level"].int)%") { bright(mac, id) }
                }
            }
            ForEach(rules.indices, id: \.self) { i in rule(rules[i], name, parts, may) }
            if may { TapRow("More", "Timer, set times, take it off this list") { more(mac, name, parts) } }
        }
    }

    @ViewBuilder private func rule(_ r: J, _ name: String, _ parts: [J], _ may: Bool) -> some View {
        let what = r["on"].bool ? "On" : "Off", at = r["time"].string
        let n = parts.count > 1 ? parts.firstIndex { $0["id"].string == r["part"].string }.map { " (\($0 + 1))" } ?? "" : ""
        if may {
            TapRow("\(what) at \(at)\(n)", Self.days(r["days"])) {
                ui.ask("Remove this time?", "\(name) no longer turns \(what.lowercased()) at \(at).", "Remove") {
                    app.act("Removed") { try await app.api.post("smart_rule_del", ["id": r["id"].int]) }
                }
            }
        } else { Text("\(what) at \(at)\(n)").subtitle(Self.days(r["days"])) }
    }

    static func state(_ p: J, _ now: Int) -> String {
        var out = [p["on"].bool ? "On" : "Off"]
        if p["watts"].exists { out.append(String(format: "%.0f W", p["watts"].double)) }
        let t = p["timer"]
        if t.exists { out.append("turns \(t["on"].bool ? "on" : "off") in \(max(1, (t["until"].int - now + 59) / 60)) min") }
        return out.joined(separator: " · ")
    }

    /// The router counts from Sunday, 0; no days means every day.
    static func days(_ l: J) -> String {
        let on = Set(l.array.map(\.int))
        if on.isEmpty || on.count == 7 { return "Every day" }
        return (1...7).filter { on.contains($0 % 7) }.map { String(Schedule.names[$0 - 1].prefix(3)) }.joined(separator: ", ")
    }

    private func turn(_ mac: String, _ part: String, _ on: Bool, _ level: Int?) {
        var b: [String: Any] = ["mac": mac, "part": part, "on": on]
        if let level { b["level"] = level }
        let body = b
        app.act { try await app.api.post("smart_turn", body) }
    }

    private func find() {
        looking = true
        app.act {
            defer { looking = false }
            let r = try await app.api.post("smart_find")
            let n = r["new"].int, locked = r["locked"].strings
            if !locked.isEmpty {
                ui.info(n > 0 ? "\(n) new" : "Nothing new", "These have a password of their own, which Doorman can't use yet: \(locked.joined(separator: ", ")). Without a password in their own settings they show up here.")
            } else if n > 0 { app.show("\(n) new") } else {
                ui.info("No new plugs or lights found", "Doorman looked at the \(r["asked"].int) devices in your home that could be one, and none of them is a new Tasmota, Shelly or WLED. Others, like Tuya, Hue or Kasa, need their own app.")
            }
        }
    }

    private func bright(_ mac: String, _ part: String) {
        let all = [5, 10, 25, 50, 75, 100]
        ui.choose("Brightness", all.map { Option("\($0)%") }) { turn(mac, part, true, all[$0]) }
    }

    private func timer(_ mac: String, _ part: String, _ running: Bool) {
        let all = [10, 30, 60, 120, 240, 480] + (running ? [0] : [])
        ui.choose("Turn off after", all.map { m in Option(m == 0 ? "End the timer" : m < 60 ? "\(m) minutes" : "\(m / 60) hour\(m == 60 ? "" : "s")") }) { i in
            let m = all[i]
            app.act(m == 0 ? "Timer ended" : "It turns off by itself") { try await app.api.post("smart_timer", ["mac": mac, "part": part, "on": false, "minutes": m]) }
        }
    }

    private func more(_ mac: String, _ name: String, _ parts: [J]) {
        var adds: [(part: String, on: Bool, title: String)] = []
        for i in parts.indices {
            for on in [true, false] { adds.append((parts[i]["id"].string, on, "Turn \(on ? "on" : "off") at a set time" + (parts.count > 1 ? " (\(i + 1))" : ""))) }
        }
        let all = adds
        let timers = parts.indices.map { i in Option((parts[i]["timer"].exists ? "Change or end the timer" : "Turn off after a while") + (parts.count > 1 ? " (\(i + 1))" : "")) }
        ui.choose(name, timers + all.map { Option($0.title) } + [Option("Take off this list")]) { n in
            let i = n - timers.count
            if i < 0 { timer(mac, parts[n]["id"].string, parts[n]["timer"].exists) } else if i < all.count {
                ui.open { SmartTimeForm(on: all[i].on) { at, days in
                    app.act("Saved") { try await app.api.post("smart_rule_add", ["mac": mac, "part": all[i].part, "on": all[i].on, "time": at, "days": days]) }
                } }
            } else {
                ui.ask("Take \(name) off the list?", "Its set times and timer go too. The device itself doesn't change.", "Take off") {
                    app.act("Taken off") { try await app.api.post("smart_forget", ["mac": mac]) }
                }
            }
        }
    }
}

private struct SmartTimeForm: View {
    let on: Bool
    let save: (String, [Int]) -> Void
    @State private var time: Date
    @State private var days: Set<Int> = Set(1...7)

    init(on: Bool, save: @escaping (String, [Int]) -> Void) {
        self.on = on; self.save = save
        _time = State(initialValue: Clock.date(on ? "18:00" : "23:00"))
    }

    var body: some View {
        Form {
            DatePicker(on ? "Turn on at" : "Turn off at", selection: $time, displayedComponents: .hourAndMinute)
            Section("On these days") {
                ForEach(1...7, id: \.self) { n in
                    Toggle(Schedule.names[n - 1], isOn: Binding(get: { days.contains(n) }, set: { if $0 { days.insert(n) } else { days.remove(n) } }))
                }
            }
        }
        .formBar(on ? "Turn on" : "Turn off", ok: !days.isEmpty) {
            save(Clock.hm(time), days.count == 7 ? [] : days.sorted().map { $0 % 7 })
            return true
        }
    }
}

// MARK: - Downloads

/// The router fetches a file onto its USB drive, with the phone off or away (router: loads.uc).
struct LoadsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var data: J?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Section { DotRow(.orange, "Not here", error) } }
            if let d = data {
                let drives = d["drives"].array, all = d["list"].array
                Section(footer: Text("Paste a direct link to a file. The router downloads it into the folder Downloads on the drive, one after another, also when this phone is off. Links that need a login, and torrents, don't work. Files are never replaced: a second one gets a number.")) {
                    if drives.isEmpty {
                        Text("No USB drive").subtitle(!d["ports"].bool ? "This router has no USB port, so it has no place for downloads."
                            : !d["support"].bool ? "The router can't read drives yet. Install that first in Router, Lights and USB." : "Plug a USB drive into the router. The files go there.")
                    } else {
                        ForEach(drives.indices, id: \.self) { i in
                            Text(Self.short(drives[i])).subtitle(drives[i]["free_kb"].exists ? formatBytes(drives[i]["free_kb"].double * 1024) + " free" : "Free space unknown")
                        }
                        TapRow("Download a file") { ask(drives) }
                    }
                }
                if !all.isEmpty {
                    Section("Files") { ForEach(all.indices, id: \.self) { i in TapRow(all[i]["name"].string, Self.state(all[i])) { tap(all[i]) } } }
                }
            } else if error == nil { ProgressView() }
        }
        .page("Downloads", ui)
        .task(id: app.reload) {
            while !Task.isCancelled {
                do { data = try await app.api.need("loads", since: since); error = nil } catch { if !Task.isCancelled { self.error = error.localizedDescription }; return }
                if !(data?["list"].array.contains { Self.busy($0) } ?? false) { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private static func short(_ d: J) -> String { d["path"].string.split(separator: "/").last.map(String.init) ?? d["path"].string }
    private static func busy(_ x: J) -> Bool { ["waiting", "running"].contains(x["state"].string) }

    private static func state(_ x: J) -> String {
        let size = x["size"].double, total = x["total"].double, now: String
        switch x["state"].string {
        case "waiting": now = "Waiting"
        case "running": now = total > 0 ? "\(min(99, Int(size * 100 / total)))% · \(formatBytes(size)) of about \(formatBytes(max(size, total)))" : formatBytes(size) + " so far"
        case "done": now = "Done · " + formatBytes(size)
        case "stopped": now = "Stopped"
        default: now = "Failed: " + x["error"].string
        }
        return now + " · from " + x["from"].string
    }

    private func tap(_ x: J) {
        let id = x["id"].int, name = x["name"].string
        if Self.busy(x) {
            ui.ask("Stop this download?", "\(name): what is there so far is deleted.", "Stop") { app.act("Stopped") { try await app.api.post("load_stop", ["id": id]) } }
        } else {
            ui.ask("Take it off the list?", x["state"].string == "done" ? "\(name) stays on the drive, in Downloads." : name, "Take off") { app.act { try await app.api.post("load_del", ["id": id]) } }
        }
    }

    private func load(_ url: String, _ name: String, _ path: String) {
        app.act("The router downloads it") { try await app.api.post("load_add", ["url": url, "name": name, "path": path]) }
    }

    private func ask(_ drives: [J]) {
        ui.form("Download a file", [Field("Link", "", .address, hint: "https://", needed: true), Field("File name (empty = from the link)")], button: "Download") { v in
            let url = v[0].trimmed, name = v[1].trimmed
            let low = url.lowercased()
            if !low.hasPrefix("http://") && !low.hasPrefix("https://") { ui.info("That's not a link", "It has to start with https:// or http://.") }
            else if drives.count == 1 { load(url, name, drives[0]["path"].string) }
            else { ui.choose("On which drive?", drives.map { Option(Self.short($0)) }) { load(url, name, drives[$0]["path"].string) } }
        }
    }
}
