import SwiftUI
import CoreImage.CIFilterBuiltins

/// The WiFi tab: a row for each network, with what's behind it on a page of its own.
struct WifiView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        if app.isSwitch {
            NotOnSwitch(title: "A switch has no WiFi", text: "The WiFi settings are on your main router. Switch to it under Router, Routers and Tailscale.").navigationTitle("WiFi")
        } else { wifi }
    }

    private var wifi: some View {
        Loader(load: { api -> (J, J, J) in
            async let d = api.get("wifi")
            async let s = api.get("wifi_steer")
            async let n = api.get("night_channel")   // before 4.10.0: nothing
            return (try await d, (try? await s) ?? J(nil), (try? await n) ?? J(nil))
        }) { d, steer, night in
            let g = d["guest"]
            List {
                Section("Your WiFi") {
                    ForEach(Wifi.own(d), id: \.["id"].string) { n in
                        LinkRow(n["ssid"].string, Wifi.bandOf(n, d) + (n["enabled"].bool ? " · On · \(n["clients"].array.count) connected" : " · Off"), icon: "wifi") {
                            WifiNetworkView(id: n["id"].string)
                        }
                    }
                    LinkRow("Guest WiFi", guestText(g), icon: "person.2.wave.2") { GuestView() }
                    SteerRow(s: steer, ui: ui)
                }
                if app.can("wifi") && d.has("stamp") {
                    Section {
                        LinkRow("Passwords per person", "Take one away without a new password for everyone", icon: "person.2") { WifiKeysView(guest: false) }
                        LinkRow(WifiCopy.title, copyText, icon: "square.on.square") { WifiCopyView() }
                    }
                    if let from = d["copied"]["from"].text {
                        Section { Text("This WiFi comes from " + from).subtitle(d["copied"]["changed"].bool ? "It was changed here since. The next copy from there replaces that." : "Change names and passwords there: the next copy replaces what is changed here.") }
                    }
                }
                Section("Tools") {
                    LinkRow("WiFi doctor", "Signal of every device", icon: "stethoscope") { WifiDoctorView() }
                    if app.can("wifi") { LinkRow("Best channel", "Listens to the WiFi around you and offers a quieter channel", icon: "chart.bar") { ChannelView() } }
                    NightRow(n: night)
                    LinkRow("WiFi walk test", "Measure every room with this phone and find the weak spots", icon: "figure.walk") { WalkView() }
                    LinkRow("Mesh WiFi", "More WiFi range with a second router", icon: "point.3.connected.trianglepath.dotted") { MeshView() }
                    if app.can("restart", "wifi") {
                        TapRow("Restart WiFi", "Fixes most WiFi hiccups; devices reconnect in seconds") {
                            ui.ask("Restart WiFi?", "Every WiFi device drops off for a few seconds, this phone too.", "Restart") {
                                app.act("WiFi restarting") { try await app.api.post("wifi_restart") }
                            }
                        }
                    }
                }
                Section("Radios") {
                    ForEach(d["radios"].array, id: \.["id"].string) { r in
                        LinkRow(bandName(r["band"].string) + " radio", r["enabled"].bool ? "Channel \(r["live_channel"].text ?? r["channel"].string) · \(Wifi.width(r["htmode"].string))" : "Off",
                                icon: "slider.horizontal.3") { RadioView(id: r["id"].string) }
                    }
                }
            }
            .onAppear { WifiCopy.catchUp(app, stamp: d["stamp"].string) }
        }
        .navigationTitle("WiFi")
        .popups(ui)
    }

    private var copyText: String {
        let to = app.current.map { WifiCopy.followers(app, $0.id) } ?? []
        return to.isEmpty ? "Change the name or password once, for all your routers" : "Followed by " + to.map(\.name).joined(separator: ", ")
    }

    private func guestText(_ g: J) -> String {
        if !g["exists"].bool { return "For visitors: internet only" }
        return g["enabled"].bool ? "On · \(g["networks"].array.reduce(0) { $0 + $1["clients"].array.count }) connected" : "Off"
    }
}

enum Wifi {
    static func own(_ d: J) -> [J] { d["networks"].array.filter { !$0["guest"].bool } }
    static func bandOf(_ n: J, _ d: J) -> String {
        bandName(d["radios"].array.first { $0["id"].string == n["radio"].string }?["band"].string ?? "")
    }
    static func width(_ h: String) -> String {
        let n = String(h.reversed().prefix { $0.isNumber }.reversed())
        return n.isEmpty ? h : n + " MHz"
    }
    /// What phones read from a WiFi's QR code.
    static func qrText(_ ssid: String, _ key: String, _ enc: String, _ hidden: Bool) -> String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: #"([\\;,:"])"#, with: #"\\$1"#, options: .regularExpression) }
        let t = enc == "none" ? "nopass" : (enc.hasPrefix("sae") && !enc.contains("mixed") ? "SAE" : "WPA")
        return "WIFI:T:\(t);S:\(esc(ssid));P:\(esc(key));H:\(hidden);;"
    }
    static func qrImage(_ s: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// A QR code with a text to read or copy.
struct QRView: View {
    let title: String
    let payload: String
    let note: String
    var secret: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let img = Wifi.qrImage(payload) {
                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(width: 260, height: 260)
                        .padding(12).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                }
                Text(note).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let secret { Text(secret).font(.callout.monospaced()).textSelection(.enabled) }
            }.padding().frame(maxWidth: .infinity)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

extension AppState {
    /// The QR code phones scan to join this WiFi.
    func shareWifi(_ id: String, _ ui: Popups) {
        Task {
            do {
                let full = try await api.get("wifi", "reveal=1")
                let all = full["networks"].array + full["guest"]["networks"].array
                guard let n = all.first(where: { $0["id"].string == id }) else { return }
                let name = n["ssid"].string, key = n["key"].string
                let payload = Wifi.qrText(name, key, n["encryption"].string, n["hidden"].bool)
                ui.open { QRView(title: name, payload: payload, note: "Scan with a phone camera to join.", secret: key.isEmpty ? nil : "Password: " + key) }
            } catch { show("Failed: " + error.localizedDescription) }
        }
    }
}

// MARK: - One network

struct WifiNetworkView: View {
    let id: String
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api -> (J, String) in
            let d = try await api.need("wifi")
            guard let n = Wifi.own(d).first(where: { $0["id"].string == id }) else { throw AppError("This WiFi is gone.") }
            return (n, Wifi.bandOf(n, d))
        }) { n, band in
            List {
                Section {
                    Text(n["ssid"].string).font(.headline).subtitle(band + " · \(n["clients"].array.count) connected")
                    if app.can("wifi") { TapRow("Share with QR") { app.shareWifi(id, ui) } }
                }
                if app.can("wifi") {
                    Section {
                        SwitchRow("On", on: n["enabled"].bool) { on in
                            if on { set("WiFi on", ["enabled": true]); return }
                            ui.ask("Turn this WiFi off?", "Everything on \"\(n["ssid"].string)\" (\(band)) loses its connection. If the app loses the router too, the router turns it back on after 90 seconds.", "Turn off", danger: true) { set("WiFi off", ["enabled": false]) }
                        }
                        TapRow("Change name", n["ssid"].string) {
                            ui.form("WiFi name", [Field("Name", n["ssid"].string, needed: true)], note: "Devices must join the new name.") { v in set("Name changed", ["ssid": v[0]]) }
                        }
                        TapRow("Change password", "Devices must reconnect with the new password") {
                            ui.form("New WiFi password", [Field("Password (8 to 63 characters)", "", .secret, needed: true)]) { v in
                                guard (8...63).contains(v[0].utf8.count) else { app.show("The password needs 8 to 63 characters"); return }
                                set("Password changed", ["key": v[0]])
                            }
                        }
                        SwitchRow("Hidden", "Doesn't show up in WiFi lists", on: n["hidden"].bool) { on in set("Saved", ["hidden": on]) }
                    }
                }
            }
            .navigationTitle(n["ssid"].string)
        }
        .navigationBarTitleDisplayMode(.inline)
        .popups(ui)
    }

    private func set(_ done: String, _ v: [String: Any]) {
        app.act(done) {
            try await app.api.change("wifi_set", v.merging(["id": id]) { a, _ in a })
            if v["enabled"] == nil { await WifiCopy.after(app, ui) }
        }
    }
}

// MARK: - Guest WiFi

struct GuestView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("wifi")["guest"] }) { g in
            let nets = g["networks"].array, first = nets.first ?? J(nil)
            List {
                if !g["exists"].bool {
                    Section { Text("A separate network for visitors: internet only, no access to your devices.") }
                    if app.can("guest") { TapRow("Set up guest WiFi") { setup(nil) } }
                    LinkRow("Visitor cards", "A QR code for one visitor, that ends by itself. Needs guest WiFi first") { WifiKeysView(guest: true) }
                } else {
                    Section(footer: Text(g["off_at"].int > 0 ? "Turns off by itself at \(Clock.time(g["off_at"].int))." : "")) {
                        SwitchRow(first["ssid"].text ?? "Guest WiFi", g["enabled"].bool ? "On · \(nets.reduce(0) { $0 + $1["clients"].array.count }) connected" : "Off", on: g["enabled"].bool) { on in
                            app.act(on ? "Guest WiFi on" : "Guest WiFi off") { try await app.api.change("guest_enable", ["on": on]) }
                        }.disabled(!app.can("guest"))
                        if app.can("guest") {
                            TapRow("Share with QR") { app.shareWifi(first["id"].string, ui) }
                            TapRow("Name, password and timer") { setup(first["ssid"].string) }
                            if g["rotate"].exists { TapRow("New guest password", rotateText(g)) { rotate(first["id"].string) } }
                        }
                    }
                    LinkRow("Visitor cards", "A QR code for one visitor, that ends by itself") { WifiKeysView(guest: true) }
                    LinkRow("Login page for guests", "Guests see your page and tap Connect, with a code if you like") { PortalView() }
                }
            }
        }
        .page("Guest WiFi", ui)
    }

    private func setup(_ name: String?) {
        ui.form("Guest WiFi", [Field("Name", name ?? "Guest", needed: true), Field(name == nil ? "Password (empty = a random one)" : "Password (empty = keep)", "", .secret),
                               Field("Turn off after hours (0 = never)", "0", .number)], button: "Turn on") { v in
            if !v[1].isEmpty && !(8...63).contains(v[1].utf8.count) { app.show("The password needs 8 to 63 characters"); return }
            var b: [String: Any] = ["ssid": v[0], "enabled": true, "hours": Int(v[2]) ?? 0]
            if !v[1].isEmpty { b["key"] = v[1] }
            let body = b
            app.act("Guest WiFi on") { try await app.api.change("guest_setup", body) }
        }
    }

    private func rotateText(_ g: J) -> String {
        let every = ["week": "Every week", "month": "Every month"][g["rotate"].string] ?? "Only when you change it"
        return every + (g["rotate_at"].int > 0 ? ", next on \(Clock.stamp(g["rotate_at"].int))" : "")
    }

    private func rotate(_ id: String) {
        ui.choose("New guest password", [Option("Every week", "At 4 in the morning"), Option("Every month", "On the 1st at 4 in the morning"), Option("Never by itself"),
                                         Option("Make a new one now", "Guests have to join again")]) { i in
            if i == 3 {
                app.act("New password, here is its QR code") {
                    try await app.api.post("guest_rotate", ["now": true])
                    app.shareWifi(id, ui)
                }
            } else { app.act("Saved") { try await app.api.post("guest_rotate", ["every": ["week", "month", ""][i]]) } }
        }
    }
}

/// Guests see your text and tap Connect before they get internet.
struct PortalView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("portal", since: "3.7.0") }) { s in
            let guests = s["guests"].array
            List {
                if s["on"].bool {
                    Section(footer: Text("Guests see your page and tap Connect" + (s["has_code"].bool ? " (with the code)" : "") + " to get internet for \(hours(s["hours"].int)).")) {
                        Text(s["title"].text ?? "Guest WiFi").font(.headline).subtitle(s["message"].string)
                    }
                    Section("Logged in now") {
                        if guests.isEmpty { Text("No guests are logged in").foregroundStyle(.secondary) }
                        ForEach(guests.indices, id: \.self) { i in
                            let g = guests[i], name = g["name"].text ?? g["mac"].string
                            let sub = "\(g["ip"].string) · \(formatDuration(g["left"].int)) left"
                            if app.can("guest") {
                                TapRow(name, sub) {
                                    ui.ask("Log \(name) out?", "It has to use the login page again.", "Log out") {
                                        app.act("Logged out") { try await app.api.post("portal_kick", ["mac": g["mac"].string]) }
                                    }
                                }
                            } else { Text(name).subtitle(sub) }
                        }
                    }
                    if app.can("guest") {
                        Section {
                            TapRow("Edit the page", "Title, text, code and time") { edit(s) }
                            TapRow("Turn off login page", "Guests get internet right away", danger: true) {
                                app.act("Login page is off") { try await app.api.post("portal_set", ["set": ["on": false]]) }
                            }
                        }
                    }
                } else {
                    Section { Text("People on the guest WiFi see a page of yours first and tap Connect. Their phone opens it by itself. It's off now.") }
                    if app.can("guest") { TapRow("Turn on") { edit(s) } }
                }
            }
        }
        .page("Login page for guests", ui)
    }

    private func hours(_ h: Int) -> String { h == 24 ? "1 day" : h > 0 && h % 24 == 0 ? "\(h / 24) days" : plural(h, "hour") }

    private func edit(_ s: J) {
        ui.form("Login page", [Field("Title", s["title"].string), Field("Text for your guests", s["message"].string), Field("Code (empty = none)", s["code"].string),
                               Field("Hours of internet per login", String(s["hours"].exists ? s["hours"].int : 12), .number)],
                note: "People on the guest WiFi see this page first. Their phone opens it by itself.", button: s["on"].bool ? "Save" : "Turn on") { v in
            let set: [String: Any] = ["on": true, "title": v[0], "message": v[1], "code": v[2], "hours": Int(v[3]) ?? 12]
            app.act("Login page is on") { try await app.api.post("portal_set", ["set": set]) }
        }
    }
}

// MARK: - Radios

struct RadioView: View {
    let id: String
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api -> J in
            guard let r = try await api.need("wifi")["radios"].array.first(where: { $0["id"].string == id }) else { throw AppError("This radio is gone.") }
            return r
        }) { r in
            let band = r["band"].string, live = r["live_channel"].string, channel = r["channel"].string
            List {
                Section(footer: Text("If the app loses the router after a change, the router puts the old setting back by itself within 90 seconds.")) {
                    SwitchRow("Radio on", "When off, there is no WiFi on \(bandName(band))", on: r["enabled"].bool) { on in
                        if on { set("Radio on", ["enabled": true]); return }
                        ui.ask("Turn the \(bandName(band)) radio off?", "Every device on it moves to another band or loses WiFi.", "Turn off", danger: true) { set("Radio off", ["enabled": false]) }
                    }.disabled(!app.can("wifi"))
                    let now = channel + (live.isEmpty || live == channel ? "" : ", now on \(live)")
                    if app.can("wifi") {
                        TapRow("Channel", now) { pickChannel(band, channel) }
                        TapRow("Channel width", Wifi.width(r["htmode"].string)) { pickWidth(band, r["htmode"].string) }
                    } else {
                        Text("Channel").subtitle(now)
                        Text("Channel width").subtitle(Wifi.width(r["htmode"].string))
                    }
                }
            }
            .navigationTitle(bandName(band) + " radio")
        }
        .navigationBarTitleDisplayMode(.inline)
        .popups(ui)
    }

    private func set(_ done: String, _ v: [String: Any]) {
        app.act(done) { try await app.api.change("radio_set", v.merging(["id": id]) { a, _ in a }) }
    }
    private func pickChannel(_ band: String, _ now: String) {
        let list = ["auto"] + (band == "5g" ? ["36", "40", "44", "48", "149", "153", "157", "161", "165"] : (1...13).map { String($0) })
        ui.choose("Channel", list.map { Option($0 == "auto" ? "Automatic" : $0) }, now: list.firstIndex(of: now)) { set("Channel changed", ["channel": list[$0]]) }
    }
    private func pickWidth(_ band: String, _ mode: String) {
        let kind = String(mode.prefix { $0.isLetter }), prefix = kind.isEmpty ? "HT" : kind
        let widths = band == "5g" ? ["20", "40", "80", "160"] : ["20", "40"]
        ui.choose("Channel width", widths.map { Option($0 + " MHz") }, now: widths.firstIndex { mode == prefix + $0 }, note: "Wider is faster near the router, narrower reaches further.") { i in
            set("Width changed", ["htmode": prefix + widths[i]])
        }
    }
}

// MARK: - One name for both bands

/// The router moves each device to the better band.
struct SteerRow: View {
    let s: J
    @ObservedObject var ui: Popups
    @EnvironmentObject var app: AppState

    var body: some View {
        let nets = s["networks"].array.filter { $0["enabled"].bool }, on = s["on"].bool
        if nets.count >= 2 {
            SwitchRow("One WiFi name for 2.4 and 5 GHz", text(nets, on), on: on) { want in
                if want { turnOn(nets); return }
                ui.ask("Separate names again?", "The networks get their old names back. Devices on the 5 GHz network have to join it again.", "Separate") {
                    app.act("Separate names again") { try await app.api.change("wifi_steer_set", ["on": false]); await WifiCopy.after(app, ui) }
                }
            }.disabled(!app.can("wifi"))
        }
    }

    private func text(_ nets: [J], _ on: Bool) -> String {
        if on { return "Devices near the router use 5 GHz, far ones 2.4 GHz" + (s["running"].bool ? "" : " (steering not running)") }
        return "Off: " + nets.map { "\"\($0["ssid"].string)\" (\(bandName($0["band"].string)))" }.joined(separator: " and ")
    }

    private func turnOn(_ nets: [J]) {
        let base = nets[0], others = nets.dropFirst().filter { $0["ssid"].string != base["ssid"].string }
        let moved = others.reduce(0) { $0 + $1["clients"].int }
        var msg = "Both bands get one name and password. The router then moves each device: to 5 GHz (faster) when it's near, to 2.4 GHz (reaches further) when it's far."
        if !others.isEmpty {
            msg += "\n\n" + others.map { "\"\($0["ssid"].string)\"" }.joined(separator: ", ") + " goes away" + (moved > 0 ? ": its \(plural(moved, "connected device")) must join the new name" : "") + "."
        }
        if !s["usteer"].bool { msg += "\n\nThe usteer package (about 60 KB) is installed first." }
        ui.form("One WiFi name", [Field("Name", base["ssid"].string, needed: true), Field("Password (empty = keep the \(bandName(base["band"].string)) one)", "", .secret)], note: msg, button: "Turn on") { v in
            var x: [String: Any] = ["ssid": v[0]]
            if !v[1].isEmpty { x["key"] = v[1] }
            let set = x
            app.act { try await apply(set) }
        }
    }

    @MainActor private func apply(_ set: [String: Any]) async throws {
        let api = app.api
        if !s["usteer"].bool {
            app.show("Installing usteer…")
            try await api.post("pkg_install", ["name": "usteer"])
            var ok = false
            for _ in 0..<90 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                if let r = try? await api.get("wifi_steer"), r["usteer"].bool { ok = true; break }
            }
            if !ok { throw AppError("usteer didn't install: see Store for details") }
        }
        let r = try await api.change("wifi_steer_set", ["on": true, "set": set])
        if !r["checking"].bool { app.show("One WiFi name on"); await WifiCopy.after(app, ui); return }
        // The router checks in the background that the WiFi comes back (up to
        // about a minute). The phone may drop off WiFi meanwhile.
        app.show("Checking the WiFi comes back (up to a minute)…")
        for _ in 0..<50 {
            try await Task.sleep(nanoseconds: 2_500_000_000)
            guard let c = try? await api.get("wifi_steer")["check"], c.exists, c["state"].string != "checking" else { continue }
            if c["state"].string == "failed" { ui.info("One WiFi name didn't work", c["error"].string) }
            else if let note = c["note"].text { ui.info("One WiFi name on", note) } else { app.show("One WiFi name on"); await WifiCopy.after(app, ui) }
            return
        }
        ui.info("One WiFi name", "The router is still checking. Open the WiFi page again in a minute to see if one name stayed on.")
    }
}

// MARK: - WiFi doctor

struct WifiDoctorView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        Loader(load: { try await $0.need("wifi_clients")["clients"].array }) { list in
            let weak = list.filter { ["weak", "bad"].contains($0["rating"].string) }.count
            List {
                if weak > 0 {
                    Section {
                        Note((weak == 1 ? "1 device has" : "\(weak) devices have") + " a weak signal. Move them or the router closer, use 5 GHz for nearby devices, or add an extender or mesh point. Thick walls and metal block WiFi.")
                    }
                }
                Section {
                    if list.isEmpty { Text("No WiFi devices connected").foregroundStyle(.secondary) }
                    ForEach(list.indices, id: \.self) { i in
                        let c = list[i]
                        DotRow(color(c["rating"].string), c["name"].text ?? c["mac"].string, text(c))
                    }
                }
                if app.can("wifi") { LinkRow("Find the best channel") { ChannelView() } }
            }
        }
        .navigationTitle("WiFi doctor")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func color(_ r: String) -> Color { r == "bad" ? .red : r == "weak" ? .orange : .green }
    private func text(_ c: J) -> String {
        "\(c["signal"].int) dBm · \(c["rating"].string) · \(bandName(c["band"].string)) channel \(c["channel"].int)\n"
            + String(format: "Link ↓ %.0f ↑ %.0f Mbps", c["tx_mbps"].double, c["rx_mbps"].double) + " · connected \(formatDuration(c["connected_s"].int))"
    }
}

struct ChannelView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var radios: [J]?
    @State private var busy = false

    var body: some View {
        List {
            if let radios {
                ForEach(radios.indices, id: \.self) { i in section(radios[i]) }
                Note("Shorter bars mean less interference. Only channels your router may use (no radar channels) are compared.")
            } else {
                Text("The router listens to the networks around it for a few seconds. WiFi can pause briefly while it scans.")
            }
            Button { Task { await scan() } } label: {
                HStack { Text(radios == nil ? "Scan nearby WiFi" : "Scan again"); Spacer(); if busy { ProgressView() } }
            }.disabled(busy)
        }
        .page("Best channel", ui)
        .task { if app.demo { await scan() } }
    }

    private func scan() async {
        busy = true
        do { radios = try await app.api.post("wifi_scan")["radios"].array } catch { app.show("Failed: " + error.localizedDescription) }
        busy = false
    }

    private func section(_ r: J) -> some View {
        let now = r["current"].int, best = r["best"].int, chans = r["channels"].array
        let top = max(chans.map { $0["score"].double }.max() ?? 0, 0.001)
        return Section(bandName(r["band"].string) + " · " + r["ssid"].string) {
            Text(r["better"].bool ? "Channel \(best) is quieter" : "Your channel is fine").font(.headline)
                .subtitle("Now on channel \(now) · \(plural(r["neighbours"].int, "network")) nearby")
            VStack(spacing: 4) {
                ForEach(chans.indices, id: \.self) { i in bar(chans[i], top, now, best) }
            }.padding(.vertical, 4)
            if r["better"].bool && app.can("wifi") {
                TapRow("Switch to channel \(best)") {
                    ui.ask("Switch to channel \(best)?", "WiFi on \(bandName(r["band"].string)) drops for a few seconds while it moves." + (r["band"].string == "5g" ? " Extenders and mesh points on this band reconnect by themselves." : ""), "Switch") {
                        app.act("Moved to channel \(best)") { try await app.api.change("radio_set", ["id": r["radio"].string, "channel": String(best)]) }
                    }
                }
            }
        }
    }

    private func bar(_ c: J, _ top: Double, _ now: Int, _ best: Int) -> some View {
        let ch = c["channel"].int, part = max(0, min(1, c["score"].double / top))
        return HStack(spacing: 8) {
            Text("\(ch)").font(.caption.monospacedDigit()).frame(width: 30, alignment: .trailing)
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 3).fill(ch == now ? Color.accentColor : ch == best ? Color.green : Color.gray.opacity(0.5)).frame(width: max(3, g.size.width * part))
            }.frame(height: 12)
            Text(ch == now ? "now" : ch == best ? "best" : "\(c["networks"].int) nearby").font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
        }
    }
}
