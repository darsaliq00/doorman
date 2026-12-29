import SwiftUI

// Router, Internet: the connection, backup internet, another WiFi as
// internet, access point mode, dynamic DNS.

private let undoNote = "If the app loses the router after the change, the router puts the old settings back by itself within 90 seconds."

func bandName(_ b: String) -> String { ["2g": "2.4 GHz", "5g": "5 GHz", "6g": "6 GHz"][b] ?? b }

// MARK: - Internet connection

extension AppState {
    /// Hang up the internet connection and dial again, without restarting the router.
    func askReconnect(_ ui: Popups) {
        ui.ask("Reconnect the internet?", "The router hangs up and dials again. Everyone is without internet for about half a minute; WiFi and the home network stay on. You may get a new internet address. It isn't counted as an outage.", "Reconnect") {
            self.act("Reconnecting. Back in about half a minute") { try await self.api.post("wan_reconnect") }
        }
    }
}

struct InternetView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("internet") }) { s in
            List {
                Section {
                    DotRow(s["online"].bool ? .green : .red, s["online"].bool ? "Online" : "No internet right now", how(s))
                    Note(detail(s))
                    if s["how"].string != "wifi" && s["wifi"]["on"].bool {
                        Note("Internet over WiFi (\"\(s["wifi"]["ssid"].string)\") is also set up and takes over when the cable has no internet.")
                    }
                }
                if s["can_reconnect"].bool && app.can("restart", "internet") {
                    Section { TapRow("Reconnect now", "Hangs up and dials again, about half a minute without internet. WiFi and the home network stay on") { app.askReconnect(ui) } }
                }
                if app.can("internet") { choices(s) }
            }
        }
        .page("Internet connection", ui)
    }

    private func how(_ s: J) -> String {
        switch s["how"].string {
        case "ap": return "Cable to the main router (access point)"
        case "wifi": return "WiFi from \"\(s["wifi"]["ssid"].string)\""
        default:
            let p = s["wan"]["proto"].string
            return "Cable from the modem or ISP: " + (p == "pppoe" ? "PPPoE" : p == "static" ? "fixed address" : "automatic (DHCP)")
        }
    }

    private func detail(_ s: J) -> String {
        let wan = s["wan"], wifi = s["wifi"]
        switch s["how"].string {
        case "ap": return "The main router gives devices their addresses and the internet."
        case "wifi": return wifi["up"].bool ? "Address \(wifi["address"].string) via \(wifi["gateway"].string)" : "Not connected to that network"
        default:
            if !wan["up"].bool { return "The WAN port isn't connected, or the ISP didn't answer" }
            return "Address \(wan["address"].string)" + (wan["via"].text.map { " via " + $0 } ?? "")
        }
    }

    private func choices(_ s: J) -> some View {
        let ap = s["how"].string == "ap"
        return Section("How does this router get its internet?") {
            TapRow("Cable from the modem or ISP", "Fibre or cable modem, or the ISP's line in the WAN port: automatic, PPPoE or a fixed address") {
                if ap {
                    ui.info("Back to router mode first", "This router is an access point now. " + (s["mode"]["by_hand"].bool ? "It was set up without Doorman, so change it in LuCI." : "Open \"Cable to the main router\" and switch it back to router mode, then pick the connection type here."))
                } else {
                    ui.open {
                        WanForm(title: "Cable from the modem", note: "From your ISP: on the bill, the welcome letter or in the old router's settings. " + undoNote, wan: s["wan"], dns: true) { set in
                            app.act("Internet connection saved") { try await app.api.change("wan_set", ["set": set]) }
                        }
                    }
                }
            }
            LinkRow("Cable to the main router", "This router becomes an access point of the main router") { AccessPointView() }
            LinkRow("Another WiFi network", "Join another router's WiFi or a phone's hotspot for internet") { UplinkView() }
        }
    }
}

/// How a cable connection logs in: automatic, PPPoE or a fixed address.
struct WanForm: View {
    let title: String
    let note: String
    let dns: Bool
    let button: String
    let keepPassword: Bool
    let save: ([String: Any]) -> Void
    @State private var proto: String
    @State private var user: String
    @State private var pass = ""
    @State private var ip: String
    @State private var mask: String
    @State private var gateway: String
    @State private var servers: String

    init(title: String, note: String, wan: J, dns: Bool, button: String = "Save", save: @escaping ([String: Any]) -> Void) {
        self.title = title; self.note = note; self.dns = dns; self.button = button; self.save = save
        let p = wan["proto"].string
        keepPassword = p == "pppoe" && wan["has_password"].bool
        _proto = State(initialValue: p == "pppoe" || p == "static" ? p : "dhcp")
        _user = State(initialValue: wan["username"].string)
        _ip = State(initialValue: wan["ipaddr"].string)
        _mask = State(initialValue: wan["netmask"].text ?? "255.255.255.0")
        _gateway = State(initialValue: wan["gateway"].string)
        _servers = State(initialValue: wan["dns"].string)
    }

    private var ok: Bool {
        switch proto {
        case "pppoe": return !user.trimmed.isEmpty && (keepPassword || !pass.isEmpty)
        case "static": return !ip.trimmed.isEmpty && !mask.trimmed.isEmpty && !gateway.trimmed.isEmpty
        default: return true
        }
    }

    var body: some View {
        Form {
            Section(footer: Text(note)) {
                Picker("Type", selection: $proto) {
                    Text("Automatic (DHCP)").tag("dhcp")
                    Text("PPPoE").tag("pppoe")
                    Text("Fixed address").tag("static")
                }
                if proto == "pppoe" {
                    FieldRow(field: Field("User name"), text: $user)
                    FieldRow(field: Field(keepPassword ? "Password (empty = keep)" : "Password", "", .secret), text: $pass)
                }
                if proto == "static" {
                    FieldRow(field: Field("Address", "", .address), text: $ip)
                    FieldRow(field: Field("Netmask", "", .address), text: $mask)
                    FieldRow(field: Field("Gateway", "", .address), text: $gateway)
                    if dns { FieldRow(field: Field("DNS servers (optional)", "", .address), text: $servers) }
                }
            }
        }
        .formBar(title, ok: ok, button: button) { save(result); return true }
    }

    private var result: [String: Any] {
        switch proto {
        case "pppoe": return ["proto": proto, "username": user.trimmed, "password": pass]
        case "static":
            var o: [String: Any] = ["proto": proto, "ipaddr": ip.trimmed, "netmask": mask.trimmed, "gateway": gateway.trimmed]
            if dns { o["dns"] = servers.trimmed }
            return o
        default: return ["proto": proto]
        }
    }
}

// MARK: - Access point mode

struct AccessPointView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("mode") }) { s in
            let ap = s["mode"].string == "ap", byHand = s["by_hand"].bool
            List {
                Section(footer: Text(byHand ? "Set up without Doorman, for example in LuCI. To make it a router again, change it there too." : ap ? "Switching back restores the network, DHCP and firewall settings this router had before."
                    : "Access point mode: plug the main router into this router's WAN port (it becomes one more LAN port). Your WiFi stays the same; devices get their addresses from the main router. Doorman keeps working, device approval included, as long as the app can reach the router.")) {
                    Text(ap ? "Access point mode" : "Router mode").font(.headline).subtitle(text(s, ap))
                }
                if app.can("internet") && !byHand {
                    if ap { TapRow("Back to router mode") { toRouter() } } else {
                        TapRow("Switch to access point") {
                            ui.open { AccessPointForm(direct: app.current?.direct ?? false) { confirm($0, $1) } }
                        }
                    }
                }
            }
        }
        .page("Router or access point", ui)
    }

    private func text(_ s: J, _ ap: Bool) -> String {
        if !ap { return "This router has its own internet connection and gives devices their addresses." }
        let lan = s["lan"]
        return "Address " + (lan["ipaddr"].text ?? "from the main router") + (lan["gateway"].text.map { " · main router " + $0 } ?? "")
            + "\nThe main router gives devices their addresses and the internet."
    }

    private func confirm(_ set: [String: Any], _ ip: String?) {
        ui.ask("Switch to access point mode?", "1. Plug a cable from the main router into this router's WAN port first.\n2. This router stops handing out addresses; devices reconnect and get them from the main router.\n\nIf the app can't reach the router within 90 seconds, it switches back to router mode by itself.", "Switch") {
            app.switchMode(["mode": "ap", "set": set], newAddress: ip, done: "Access point mode is on")
        }
    }

    private func toRouter() {
        ui.ask("Back to router mode?", "The router gets back its own internet connection, address and DHCP settings from before. Move the main router's cable back if you need to. If the app can't reach the router within 90 seconds, nothing changes.", "Switch back") {
            app.switchMode(["mode": "router"], newAddress: nil, done: "Router mode is back")
        }
    }
}

struct AccessPointForm: View {
    let direct: Bool
    let save: ([String: Any], String?) -> Void
    @State private var fixed = true
    @State private var ip = "192.168.0.2"
    @State private var gateway = "192.168.0.1"
    @State private var mask = "255.255.255.0"

    var body: some View {
        Form {
            Section(footer: Text(direct ? "This app talks to the router directly on your home network, so the router needs a fixed address to be found again."
                : "With the app's built-in Tailscale, either works.")) {
                Picker("Address", selection: $fixed) {
                    Text("Fixed (recommended)").tag(true)
                    if !direct { Text("From the main router").tag(false) }
                }
            }
            if fixed {
                Section(footer: Text("Pick an address the main router doesn't hand out to other devices (outside its DHCP range).")) {
                    FieldRow(field: Field("This router's new address, in the main router's network", "", .address), text: $ip)
                    FieldRow(field: Field("Main router's address", "", .address), text: $gateway)
                    FieldRow(field: Field("Netmask", "", .address), text: $mask)
                }
            }
        }
        .formBar("Access point mode", ok: !fixed || !(ip.trimmed.isEmpty || gateway.trimmed.isEmpty || mask.trimmed.isEmpty), button: "Next") {
            if fixed { save(["addr": "static", "ipaddr": ip.trimmed, "gateway": gateway.trimmed, "netmask": mask.trimmed], ip.trimmed) }
            else { save(["addr": "dhcp"], nil) }
            return true
        }
    }
}

extension AppState {
    /// Post the switch, follow the router's new address when talking to it directly, then
    /// confirm. If that fails the router undoes the switch, so the saved address goes back too.
    func switchMode(_ body: [String: Any], newAddress: String?, done: String) {
        guard let before = current else { return }
        act {
            let r = try await self.api.post("mode_set", body)
            if before.direct, let ip = newAddress ?? r["ipaddr"].text, var u = URLComponents(string: before.url) {
                u.host = ip
                var now = before
                now.url = u.string ?? before.url
                self.save(now)
            }
            if r["confirm_within"].exists {
                self.show("Switching… the router may be away for up to a minute")
                try await Task.sleep(nanoseconds: 8_000_000_000)
                var ok = false
                for _ in 0..<14 {
                    do { _ = try await self.api.get("info"); try await self.api.post("confirm"); ok = true; break }
                    catch { try await Task.sleep(nanoseconds: 5_000_000_000) }
                }
                if !ok {
                    self.save(before)
                    throw AppError("The app couldn't reach the router, so the router undoes the switch by itself within 90 seconds")
                }
            }
            self.show(done)
        }
    }
}

// MARK: - Internet over WiFi

struct UplinkView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("uplink") }) { s in
            let on = s["on"].bool
            List {
                Section(footer: Text(on ? "A wired internet connection, when plugged in, is preferred."
                    : "One radio joins that network, and your WiFi on the same radio moves to its channel.")) {
                    if on {
                        DotRow(s["up"].bool ? .green : .orange, s["ssid"].string, s["up"].bool ? "Connected: address \(s["address"].string), via \(s["gateway"].string)"
                            : uplinkProblem(s))
                    } else {
                        Text("Use another WiFi network for this router's internet, for example where there's no cable to the main router, or a phone's hotspot. Your own WiFi, devices and settings stay as they are.")
                    }
                }
                if app.can("internet") {
                    LinkRow(on ? "Choose another network" : "Find networks") { UplinkScanView() }
                    if on {
                        TapRow("Turn off", danger: true) {
                            ui.ask("Turn off internet over WiFi?", "The router stops using \"\(s["ssid"].string)\" for internet; your WiFi goes back to its own channel.", "Turn off", danger: true) {
                                app.act("Internet over WiFi is off") { try await app.api.change("uplink_set", ["on": false]) }
                            }
                        }
                    }
                }
            }
        }
        .page("Internet over WiFi", ui)
    }
}

/// Why the router isn't on the network, and what happens next.
func uplinkProblem(_ s: J) -> String {
    switch s["parked"].string {
    case "same": return "Not used: that network has the same addresses as your home network, so the router can't tell them apart. Change the home network's address, then join again."
    case "channel": return "Not used: your own WiFi can't run on the channel of that network. Set the other network to another channel or to 2.4 GHz, then join again."
    case "range": return "Not connected: the network is out of reach, or the password is wrong. The router tries again when it needs it; your own WiFi stays on meanwhile."
    default: return "Not connected right now: wrong password, or the network is out of reach"
    }
}

/// Networks the router hears; joining one closes the page.
struct UplinkScanView: View {
    /// Join it as the backup connection, instead of only as an uplink.
    var backup = false
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var ui = Popups()
    @State private var nets: [J]?
    @State private var problem: String?

    var body: some View {
        List {
            if let nets {
                Section(footer: Text(nets.isEmpty ? "Move the router closer to the other network, or turn the hotspot on, and search again." : "")) {
                    if nets.isEmpty { Text("No WiFi networks found") }
                    ForEach(nets.indices, id: \.self) { i in
                        TapRow(nets[i]["ssid"].string, detail(nets[i])) { pick(nets[i]) }
                    }
                }
                Button("Search again") { Task { await scan() } }
            } else if let problem {
                Text(problem).foregroundStyle(.red)
                Button("Search again") { Task { await scan() } }
            } else {
                HStack(spacing: 12) { ProgressView(); Text("Looking for WiFi networks…") }
            }
        }
        .page("Join which network?", ui)
        .task { if nets == nil { await scan() } }
    }

    private func scan() async {
        nets = nil; problem = nil
        do { nets = try await app.api.post("uplink_scan")["networks"].array } catch { problem = error.localizedDescription }
    }

    private func detail(_ n: J) -> String {
        let enc = n["encryption"].string
        return bandName(n["band"].string) + " · \(n["signal"].int) dBm · " + (enc == "none" ? "open" : enc.isEmpty ? "not supported" : "with password")
    }

    private func pick(_ n: J) {
        let enc = n["encryption"].string, name = n["ssid"].string
        if enc.isEmpty { ui.info("Can't join this one", "That network uses a kind of security Doorman can't join (enterprise or WEP)."); return }
        var set: [String: Any] = ["radio": n["radio"].string, "ssid": name, "bssid": n["bssid"].string, "channel": n["channel"].int, "encryption": enc, "backup": backup]
        func join() {
            let body: [String: Any] = ["on": true, "set": set]
            ui.ask("Join \"\(name)\"?", (backup ? "It becomes the backup connection." : "The router uses it for internet.") + " Your WiFi on the same radio moves to channel \(n["channel"].int). WiFi can drop for up to a minute, also on this phone: keep the app open. If it can't reach the router again, the router undoes this after 90 seconds.", "Join") {
                let api = app.api, backup = self.backup
                app.act("Joined \"\(name)\"") {
                    let r = try await api.change("uplink_set", body)
                    if backup {
                        // From 4.7.0 the router did it in the same step.
                        if !r["backup"].bool {
                            let use: [String: Any] = ["on": true, "wifi": true]
                            try await api.change("failover_set", ["set": use])
                        }
                        // Before 4.4.1 the router kept the cable.
                        if try await api.get("failover")["backup"]["kind"].string != "wifi" {
                            throw AppError("The router kept the cable. Update Doorman on the router first.")
                        }
                    }
                    var s = J(nil)
                    for _ in 0..<12 {
                        if let now = try? await api.get("uplink") { s = now }
                        if s["up"].bool || !s["parked"].string.isEmpty { break }
                        try await Task.sleep(nanoseconds: 4_000_000_000)
                    }
                    if !s["up"].bool { throw AppError("\"\(name)\" is saved. " + uplinkProblem(s)) }
                }
                dismiss()
            }
        }
        if enc == "none" { join(); return }
        ui.form("Password", [Field("WiFi password for \(name)", "", .secret, needed: true)], button: "Next") { v in
            set["key"] = v[0]
            join()
        }
    }
}

// MARK: - Backup internet

struct FailoverView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    private let undo = "The internet drops for a few seconds while this is set up. " + undoNote

    var body: some View {
        Loader(load: { try await $0.need("failover", since: "3.7.0") }) { s in
            List {
                if !s["supported"].bool {
                    Text("This router has no internet (WAN) connection of its own, so there is nothing to back up.")
                } else {
                    status(s)
                    if app.can("internet") { actions(s) }
                }
            }
        }
        .page("Backup internet", ui)
    }

    @ViewBuilder private func status(_ s: J) -> some View {
        if s["on"].bool {
            Section(footer: Text("If the main connection stops answering, the router switches to the backup within a minute, and back once the main one works again. Calls and games drop for a moment at each switch.")) {
                line("Main connection", s["main"], s["active"].string == "main")
                line("Backup: " + name(s["backup"]), s["backup"], s["active"].string == "backup")
            }
        } else {
            Section {
                Note("Add a second way online: another cable, a USB modem, a phone with USB tethering, or a WiFi network. The router switches to it by itself when the main connection has no internet.")
            }
        }
    }

    private func line(_ title: String, _ o: J, _ used: Bool) -> some View {
        let good = o["up"].bool && o["ok"].bool
        let parked = o["parked"].string
        let text = !o.exists ? "Not set up" : parked == "same" ? "Not used: same addresses as your home network"
            : parked == "channel" ? "Not used: your own WiFi can't run on its channel"
            : parked == "range" ? "Out of reach. The router looks for it when the main connection fails" : !o["up"].bool ? "Not connected" : !o["ok"].bool ? "Connected, but no internet" : "Working · " + o["address"].string
        return DotRow(good ? .green : .orange, title, text + (used ? " · in use" : ""))
    }

    private func name(_ b: J) -> String {
        !b.exists ? "none" : b["kind"].string == "wifi" ? "WiFi \"\(b["device"].string)\"" : "port " + b["device"].string
    }

    @ViewBuilder private func actions(_ s: J) -> some View {
        let on = s["on"].bool, b = s["backup"], wifi = b["kind"].string == "wifi"
        if wifi && !on {
            TapRow("Use the WiFi uplink", "\"\(b["device"].string)\" becomes the backup") {
                ui.ask("Use \"\(b["device"].string)\" as backup?", undo, "Turn on") { save(["on": true]) }
            }
        }
        TapRow(on ? "Change the backup" : "Cable or USB", "A second cable, USB modem or phone") { pick(s) }
        LinkRow("Search WiFi networks", wifi ? "Use another WiFi network instead of \"\(b["device"].string)\"" : "Join another router's WiFi or a phone's hotspot as the backup") {
            UplinkScanView(backup: true)
        }
        let ssid = b["device"].string
        if on {
            TapRow("Turn off backup internet", wifi ? "The router leaves \"\(ssid)\"" : "Only the main connection is used", danger: true) {
                ui.ask("Turn off backup internet?", wifi ? leaving(s, ssid) : "A port used for it goes back to your home network. The internet drops for a few seconds.", "Turn off", danger: true) {
                    if wifi { leave("Backup internet is off", true) } else { save(["on": false]) }
                }
            }
        } else if wifi && !ssid.isEmpty {
            // Before 4.8.3 the router stayed on it.
            TapRow("Leave \"\(ssid)\"", "The router is still set up for this WiFi network", danger: true) {
                ui.ask("Leave \"\(ssid)\"?", leaving(s, ssid), "Leave", danger: true) { leave("The router left \"\(ssid)\"", false) }
            }
        }
    }

    private func leaving(_ s: J, _ ssid: String) -> String {
        (s["main"]["up"].bool ? "" : "The main connection is down, so there will be no internet.\n\n")
            + "The router leaves \"\(ssid)\" and forgets its password. Your WiFi goes back to its own channel and can drop for up to a minute, also on this iPhone."
    }

    private func leave(_ done: String, _ off: Bool) {
        app.act(done) {
            if off {
                let set: [String: Any] = ["on": false]
                try await app.api.change("failover_set", ["set": set])
            }
            // From 4.8.3 the router did both in one step.
            var on = true
            if off { on = try await app.api.get("uplink")["on"].bool }
            if on { try await app.api.change("uplink_set", ["on": false]) }
        }
    }

    private func pick(_ s: J) {
        let all = s["candidates"].array
        let list = all.filter { $0["kind"].string == "usb" } + all.filter { $0["kind"].string != "usb" }
        if list.isEmpty {
            ui.info("No free port", (s["vlan"].bool ? "Your LAN ports are set up with VLANs, so Doorman doesn't take one. " : "This router has no spare port. ")
                + "A USB modem or phone shows up here once the router supports it. For a phone, install kmod-usb-net-rndis from the Store and turn on USB tethering.")
            return
        }
        let options = list.map { o -> Option in
            let usb = o["kind"].string == "usb"
            return Option((usb ? "USB: " : "Port ") + o["device"].string,
                          (o["link"].bool ? "Something is plugged in" : "Nothing plugged in") + (usb ? "" : ". It stops being a home network port"))
        }
        ui.choose("Where is the second connection?", options) { i in
            let dev = list[i]["device"].string
            if list[i]["kind"].string != "usb" && list[i]["link"].bool {
                ui.ask("Is this the second internet cable?", "Something is plugged into \(dev). If it's a computer, a TV or an access point, it loses its connection.", "Yes, internet cable") { type(dev) }
            } else { type(dev) }
        }
    }

    private func type(_ dev: String) {
        ui.open {
            WanForm(title: "Backup on \(dev)", note: "Automatic fits most modems, USB sticks and phones. " + undo, wan: J(nil), dns: false, button: "Turn on") { set in
                save(set.merging(["on": true, "device": dev]) { a, _ in a })
            }
        }
    }

    private func save(_ set: [String: Any]) {
        app.act((set["on"] as? Bool ?? false) ? "Backup internet is on" : "Backup internet is off") {
            try await app.api.change("failover_set", ["set": set])
        }
    }
}

// MARK: - Dynamic DNS

struct DdnsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api in
            // "error" is also the last problem of a working setup.
            let s = try await api.get("ddns")
            if !s["providers"].exists { throw AppError("Update Doorman on the router first: this needs version 4.1.0 or newer.") }
            return s
        }) { s in
            let shared = s["shared"].text, ip = s["wan_ip"].string
            List {
                Section { line(shared, ip) }
                if s["on"].bool {
                    Section("Now") {
                        DotRow(s["error"].text == nil ? .green : .orange, s["host"].string,
                               title(s, s["provider"].string) + "\n" + (s["error"].text.map { "Problem: " + $0 } ?? "Points to \(s["ip"].string) since \(Clock.stamp(s["time"].int))"))
                    }
                } else {
                    Section { Note("Dynamic DNS keeps a name like myhome.duckdns.org pointing at your home when the address changes. You need a free account at one of the services. The name alone opens nothing: that takes a port forward or a VPN server.") }
                }
                if app.can("internet") {
                    if shared == nil && !ip.isEmpty { TapRow(s["on"].bool ? "Change" : "Set up") { pick(s) } }
                    if s["on"].bool {
                        TapRow("Turn off", danger: true) { app.act("Dynamic DNS is off") { try await app.api.post("ddns_set", ["set": ["on": false]]) } }
                    }
                }
            }
        }
        .page("Dynamic DNS", ui)
    }

    @ViewBuilder private func line(_ shared: String?, _ ip: String) -> some View {
        if shared == "cgnat" {
            DotRow(.red, "It can't work on this line", "Your provider shares one internet address between many homes (CGNAT): yours is \(ip). A name can't lead to your home then. Ask the provider for a public address, or use Tailscale, which works anyway.")
        } else if shared != nil {
            DotRow(.red, "Another router is in between", "This router's address is \(ip), a private one. Set dynamic DNS up on the router or modem in front, or put that one in bridge mode.")
        } else if ip.isEmpty {
            DotRow(.orange, "No internet address", "The router is offline right now.")
        } else {
            DotRow(.green, "This line has its own address", "\(ip), so a name can lead to it.")
        }
    }

    private func title(_ s: J, _ id: String) -> String { s["providers"].array.first { $0["id"].string == id }?["title"].string ?? id }

    private func pick(_ s: J) {
        let list = s["providers"].array
        ui.choose("Which service?", list.map { Option($0["title"].string) }, now: list.firstIndex { $0["id"].string == s["provider"].string }) { form(s, list[$0]) }
    }

    private func form(_ s: J, _ p: J) {
        let id = p["id"].string, same = s["provider"].string == id, needs = p["needs"].strings
        let keep = same && s["has_secret"].bool ? " (empty = keep)" : ""
        let fields = needs.map { k -> Field in
            switch k {
            case "host": return Field(id == "duckdns" ? "Name, for example myhome.duckdns.org" : "Name", same ? s["host"].string : "", .address, needed: true)
            case "user": return Field("User name", same ? s["user"].string : "", needed: true)
            case "token": return Field("Token" + keep, "", .secret, needed: keep.isEmpty)
            case "pass": return Field("Password" + keep, "", .secret, needed: keep.isEmpty)
            default: return Field("Update link, with {ip} for the address" + keep, "", .address, needed: keep.isEmpty)
            }
        }
        ui.form(p["title"].string, fields, note: "The router tries it right away. The login is kept on the router only.") { v in
            var set: [String: Any] = ["on": true, "provider": id]
            for (k, x) in zip(needs, v) { set[k] = x }
            let body: [String: Any] = ["set": set]
            app.act("Dynamic DNS is on") { try await app.api.post("ddns_set", body) }
        }
    }
}
