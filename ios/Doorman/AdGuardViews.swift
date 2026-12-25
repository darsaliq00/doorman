import SwiftUI

/// Ads and trackers blocked for every device at home, by AdGuard Home on the router.
struct AdGuardView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("adguard") }, content: { g in
            List { content(g) }
        })
        .page("Ad blocking", ui)
    }

    /// One line for the Router tab.
    static func summary(_ g: J) -> String {
        if !g["installed"].bool { return "Not installed" }
        if g["needs_setup"].bool { return "Not set up yet" }
        if !g["running"].bool { return "Not running" }
        if !g["connected"].bool || g["login"].bool { return "Log in to see it" }
        if g["error"].exists { return "Can't read AdGuard Home" }
        if !g["wired"].bool { return "Not blocking anything yet" }
        if g["paused_ms"].double > 0 { return "Paused" }
        if !g["protection"].bool { return "Off" }
        let q = g["queries"].double
        return q > 0 ? String(format: "On · %.0f%% blocked in 24 hours", g["blocked"].double * 100 / q) : "On"
    }

    @ViewBuilder private func content(_ g: J) -> some View {
        if !g["installed"].bool {
            Section(footer: Text("AdGuard Home blocks ads and trackers for every device at home, using the router as the DNS server.")) {
                if app.can("software") {
                    TapRow("Install AdGuard Home", "Then pick a login, and Doorman sets up the rest") {
                        ui.ask("Install AdGuard Home?", "Installs the adguardhome package on the router (about 10 MB).", "Install") {
                            PkgQueue.shared.run(app, "pkg_install", ["adguardhome"], done: "AdGuard Home installed")
                        }
                    }
                } else { Text("Not installed") }
            }
        } else if g["needs_setup"].bool {
            Section(footer: Text("AdGuard Home is installed but not set up yet. Doorman can do its setup for you: pick a login, and the router's DNS is sent through it.")) {
                if app.can("adblock") { TapRow("Set up") { setup() } } else { Text("Not set up yet") }
            }
        } else if !g["running"].bool {
            Text("AdGuard Home is not running").subtitle("Start it in LuCI: System, Startup, adguardhome")
        } else if !g["connected"].bool || g["login"].bool {
            Section(footer: Text(g["login"].bool ? "AdGuard Home didn't accept the saved login. Connect again." : "Connect once with your AdGuard Home login. It's kept on the router only.")) {
                if app.can("adblock") { TapRow("Connect") { login() } } else { Text("Not connected") }
            }
        } else if let e = g["error"].text {
            Text("Can't read AdGuard Home").subtitle(e)
        } else { status(g) }
    }

    @ViewBuilder private func status(_ g: J) -> some View {
        let on = g["protection"].bool, paused = g["paused_ms"].int, q = g["queries"].int, b = g["blocked"].int
        if !g["wired"].bool {
            Section {
                DotRow(.orange, "Not blocking anything yet", "The router's DNS doesn't go through AdGuard Home (port \(g["dns_port"].int)).")
                if app.can("adblock") { TapRow("Send DNS through it") { app.act("DNS now goes through AdGuard Home") { try await app.api.post("adguard_dns", ["on": true]) } } }
            }
        }
        Section {
            SwitchRow("Block ads and trackers", on ? "On" : paused > 0 ? "Paused, back on in \(paused / 60000 + 1) min" : "Off", on: on) { v in
                app.act(v ? "Ad blocking on" : "Ad blocking off") { try await app.api.post("adguard_set", ["enabled": v]) }
            }.disabled(!app.can("adblock"))
            if app.can("adblock") && on {
                TapRow("Pause for 10 minutes") { pause(10) }
                TapRow("Pause for 1 hour") { pause(60) }
            }
        }
        Section("Last 24 hours") {
            LabeledContent("Lookups", value: q.formatted())
            LabeledContent("Blocked", value: b.formatted() + (q > 0 ? String(format: " (%.1f%%)", Double(b) * 100 / Double(q)) : ""))
            LinkRow("Recent lookups", app.can("adblock") ? "See what was blocked; block or allow a site" : "See what was blocked") { LookupsView() }
        }
        counts("Most blocked", g["top_blocked"].array, 5)
        counts("Busiest devices", g["top_clients"].array, 3)
        Section("Lists") {
            let lists = g["filters"].array
            ForEach(lists.indices, id: \.self) { i in
                let f = lists[i]
                SwitchRow(f["name"].text ?? f["url"].string, f["rules"].int.formatted() + " rules", on: f["enabled"].bool) { v in
                    app.act("Saved") { try await app.api.post("adguard_filter", ["url": f["url"].string, "enabled": v]) }
                }.disabled(!app.can("adblock"))
            }
            if app.can("adblock") {
                SlowRow("Update lists") { try await app.api.post("adguard_refresh"); app.show("Lists updated"); app.reload += 1 }
                LinkRow("Open AdGuard Home", "Its own page, with every setting") { RouterWebView(page: .adguard) }
            }
        }
    }

    @ViewBuilder private func counts(_ title: String, _ list: [J], _ n: Int) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list.prefix(n).indices, id: \.self) { i in LabeledContent(list[i]["name"].string, value: list[i]["count"].int.formatted()) }
            }
        }
    }

    private func pause(_ minutes: Int) {
        app.act("Paused for \(minutes) min") { try await app.api.post("adguard_set", ["enabled": false, "minutes": minutes]) }
    }

    /// First-time setup done by the router: a new login, the DNS port, and the router's DNS sent through it.
    private func setup() {
        ui.form("Set up AdGuard Home", [Field("Username", "admin", needed: true), Field("Password (8 or more characters)", "", .secret, needed: true)],
                note: "This becomes AdGuard Home's login. It's stored on the router, not on this phone. Afterwards every device at home gets ads blocked through the router's DNS.", button: "Set up") { v in
            if v[1].count < 8 { app.show("The password needs at least 8 characters"); return }
            app.act("AdGuard Home is set up") { try await app.api.post("adguard_setup", ["user": v[0], "pass": v[1]]) }
        }
    }

    private func login() {
        ui.form("AdGuard Home login", [Field("Username", needed: true), Field("Password", "", .secret, needed: true)],
                note: "The login you made in AdGuard Home's setup. It's stored on the router, not on this phone.", button: "Connect") { v in
            app.act("Connected") { try await app.api.post("adguard_login", ["user": v[0], "pass": v[1]]) }
        }
    }
}

struct LookupsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("adguard_log", "n=150")["entries"].array }) { list in
            List {
                if list.isEmpty { Note("No lookups yet.") }
                ForEach(list.indices, id: \.self) { i in row(list[i]) }
            }
        }
        .page("Recent lookups", ui)
    }

    private func row(_ e: J) -> some View {
        let d = e["domain"].string, blocked = e["blocked"].bool
        return HStack {
            Text(d).subtitle((blocked ? "Blocked" : "Allowed") + " · " + e["client"].string)
            Spacer()
            if app.can("adblock") {
                Button(blocked ? "Allow" : "Block") {
                    ui.ask(blocked ? "Allow \(d)?" : "Block \(d)?", blocked ? "Every device can reach \(d) again." : "No device at home can reach \(d).", blocked ? "Allow" : "Block") {
                        app.act(blocked ? "Allowed" : "Blocked") { try await app.api.post("adguard_rule", ["domain": d, "action": blocked ? "allow" : "block"]) }
                    }
                }.buttonStyle(.bordered)
            }
        }
    }
}
