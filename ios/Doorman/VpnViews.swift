import SwiftUI
import UniformTypeIdentifiers

// Router, VPN: WireGuard profiles on the router, from a provider's .conf file,
// its QR code or pasted text. A device picks one on its page; everything else
// keeps the normal internet.

enum Vpn {
    static func state(_ p: J) -> String {
        if !p["on"].bool { return "Off" }
        if p["connected"].bool { return "Connected" }
        let last = p["last_handshake"].int
        return last > 0 ? "Not answering, last seen " + Clock.seen(last) : "Not connected yet"
    }
    static func color(_ p: J) -> Color { !p["on"].bool ? .gray : p["connected"].bool ? .green : .orange }
    static func devices(_ n: Int) -> String { n == 0 ? "no devices" : plural(n, "device") }
    /// "2 devices and all of iot"
    static func users(_ p: J) -> String {
        let n = p["networks"].strings
        if n.isEmpty { return devices(p["devices"].int) }
        let all = "all of " + n.joined(separator: " and ")
        return p["devices"].int == 0 ? all : devices(p["devices"].int) + " and " + all
    }
}

struct VpnView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var picking = false
    private let maxSize = 16_384

    var body: some View {
        Loader(load: { try await $0.need("vpn", since: "3.6.0") }) { s in
            let list = s["profiles"].array
            List {
                if s["mode"].string == "ap" {
                    Text("This router is an access point. The VPN has to run on the main router.")
                } else if !s["installed"].bool {
                    Section { Text("Send some devices' internet through a VPN, while the others keep the normal internet. It needs WireGuard on the router, and a WireGuard config from your VPN provider.") }
                    if app.can("software") {
                        TapRow("Install WireGuard") {
                            let names = s["packages"].strings
                            PkgQueue.shared.run(app, "pkg_install", names.isEmpty ? ["wireguard-tools"] : names, done: "WireGuard installed. Now add your config.")
                        }
                    }
                } else {
                    Section(footer: Text(list.isEmpty ? "Add the WireGuard config from your VPN provider, then pick which devices use it."
                        : "Pick which devices use a VPN on the VPN's page, or on a device's own page. For a whole WiFi: Networks, Internet through.")) {
                        if list.isEmpty { Text("No VPN yet").foregroundStyle(.secondary) }
                        ForEach(list.indices, id: \.self) { i in
                            NavigationLink { VpnProfileView(id: list[i]["id"].string) } label: {
                                DotRow(Vpn.color(list[i]), list[i]["name"].string, text(list[i]))
                            }
                        }
                    }
                    if app.can("internet") { TapRow("Add VPN") { add() } }
                }
            }
        }
        .page("VPN", ui)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { r in
            guard case .success(let u) = r else { return }
            let mine = u.startAccessingSecurityScopedResource()
            defer { if mine { u.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: u), !d.isEmpty, d.count <= maxSize, let t = String(data: d, encoding: .utf8) else {
                app.show("That isn't a WireGuard config."); return
            }
            name(u.deletingPathExtension().lastPathComponent, t)
        }
    }

    private func text(_ p: J) -> String {
        [Vpn.state(p), p["server"].string, Vpn.users(p), p["on"].bool ? "↓ \(formatBytes(p["down"].double)) ↑ \(formatBytes(p["up"].double))" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func add() {
        ui.choose("Add a WireGuard VPN", [Option("Pick the .conf file", "Downloaded from your VPN provider"), Option("Scan its QR code", "Shown on your provider's website"),
                                          Option("Paste the config", "Copied as text")]) { i in
            switch i {
            case 0: Task { try? await Task.sleep(nanoseconds: 700_000_000); picking = true }
            case 1: ui.open { ScanSheet(title: "WireGuard QR code") { name("", $0) } }
            default:
                ui.form("Paste the config", [Field("WireGuard config, from [Interface] to the end", "", .lines, needed: true)], button: "Next") { v in name("", v[0]) }
            }
        }
    }

    private func name(_ first: String, _ conf: String) {
        let low = conf.lowercased()
        guard low.contains("[interface]"), low.contains("[peer]") else {
            ui.info("Not a WireGuard config", "It needs an [Interface] and a [Peer] part. Download the WireGuard config from your VPN provider's website; OpenVPN files (.ovpn) don't work here.")
            return
        }
        ui.form("Name this VPN", [Field("Name", String(first.prefix(30)), needed: true)],
                note: "No device uses it until you pick one. If its devices lose the VPN, they have no internet instead of the normal one (kill switch; you can turn that off).\n\nThe first VPN restarts the router's network, so WiFi may drop for up to a minute. If the app loses the router after the change, the router undoes it by itself within 90 seconds.",
                button: "Add") { v in
            app.act("VPN added. Now pick its devices.") { try await app.api.change("vpn_add", ["set": ["name": v[0], "conf": conf]]) }
        }
    }
}

/// The camera in a sheet, for a QR code.
struct ScanSheet: View {
    let title: String
    let found: (String) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var done = false

    var body: some View {
        QRScanner { code in
            if done { return }
            done = true
            dismiss()
            found(code)
        }
        .ignoresSafeArea(edges: .bottom)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}

struct VpnProfileView: View {
    let id: String
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api -> (J, [Device]) in
            let s = try await api.need("vpn", since: "3.6.0")
            guard let p = s["profiles"].array.first(where: { $0["id"].string == id }) else { throw AppError("This VPN is gone.") }
            let l = (try? await api.get("list")) ?? J(nil)
            return (p, l["devices"].array.map { Device(j: $0) }.filter { $0.state == "approved" })
        }) { p, devices in
            let mine = devices.filter { $0.j["vpn"].string == id }
            List {
                Section {
                    DotRow(Vpn.color(p), Vpn.state(p), p["server"].string)
                    LabeledContent("Data since it started", value: "↓ \(formatBytes(p["down"].double)) ↑ \(formatBytes(p["up"].double))")
                    if let dns = p["dns"].text {
                        Text("DNS server").subtitle("\(dns). Its devices use this one, so ad blocking on the router (AdGuard Home) doesn't apply to them.")
                    }
                    if !p["full"].bool { Note("This VPN only carries some addresses (its AllowedIPs). Everything else uses the normal internet.") }
                }
                if !p["networks"].strings.isEmpty {
                    Section(header: Text("Networks on this VPN"), footer: Text("Everything on them goes through it. Change that in Router, Networks.")) {
                        ForEach(p["networks"].strings, id: \.self) { Text($0) }
                    }
                }
                Section("Devices on this VPN") {
                    if mine.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(mine) { d in DotRow(d.online ? .green : .gray, d.label, d.ip.isEmpty ? d.mac : d.ip) }
                    if app.can("internet") { TapRow("Choose devices") { pick(p, devices) } }
                }
                if app.can("internet") { settings(p) }
            }
            .navigationTitle(p["name"].string)
        }
        .navigationBarTitleDisplayMode(.inline)
        .popups(ui)
    }

    @ViewBuilder private func settings(_ p: J) -> some View {
        let n = p["devices"].int, name = p["name"].string, nets = p["networks"].strings
        Section {
            SwitchRow("On", on: p["on"].bool) { on in
                if !on && (n > 0 || !nets.isEmpty) {
                    var what: [String] = []
                    if n > 0 { what.append("\(Vpn.devices(n).capitalizedFirst) on this VPN will use the normal internet until you turn it on again.") }
                    if !nets.isEmpty {
                        what.append("The network \(nets.joined(separator: " and ")) " + (p["kill_switch"].bool ? "will have no internet until then, because the kill switch is on." : "will use the normal internet too."))
                    }
                    ui.ask("Turn \(name) off?", what.joined(separator: "\n\n"), "Turn off", danger: true) { set("VPN off", ["on": false]) }
                } else { set(on ? "VPN on" : "VPN off", ["on": on]) }
            }
            if p["full"].bool {
                SwitchRow("Kill switch", p["kill_switch"].bool ? "If the VPN drops, its devices have no internet, so nothing goes out past the VPN"
                    : "If the VPN goes down, its devices may use the normal internet", on: p["kill_switch"].bool) { on in
                    if on { set("Kill switch on", ["kill_switch": true]); return }
                    ui.ask("Turn the kill switch off?", "If the VPN goes down, its devices may use your normal internet, and sites and your ISP can see them.", "Turn off", danger: true) { set("Kill switch off", ["kill_switch": false]) }
                }
            }
            TapRow("Rename") { ui.form("Rename VPN", [Field("Name", name, needed: true)]) { v in set("Renamed", ["name": v[0]]) } }
            TapRow("Remove", danger: true) {
                if let first = nets.first {
                    ui.info("A network uses this VPN", "Everything on \(nets.joined(separator: " and ")) goes through it. Pick something else for that first: Router, Networks, \(first), Internet through.")
                    return
                }
                ui.ask("Remove \(name)?", "Its config is deleted from the router" + (n > 0 ? ", and \(Vpn.devices(n)) will use the normal internet." : "."), "Remove", danger: true) {
                    app.act("VPN removed") { try await app.api.change("vpn_delete", ["id": id]) }
                    dismiss()
                }
            }
        }
    }

    private func set(_ done: String, _ set: [String: Any]) {
        app.act(done) { try await app.api.change("vpn_set", ["id": id, "set": set]) }
    }

    private func pick(_ p: J, _ all: [Device]) {
        let list = all.sorted { a, b in
            if a.online != b.online { return a.online }
            return a.label.lowercased() < b.label.lowercased()
        }
        if list.isEmpty { ui.info("No devices yet", "Approve a device first."); return }
        // Address and state too: one phone can be in the list twice, with an old and a new MAC address.
        let options = list.map { d -> Option in
            let other = d.j["vpn"].string
            var parts = [d.online ? "Online" : "Offline", d.ip.isEmpty ? d.mac : d.ip]
            if !other.isEmpty && other != id { parts.append("now on another VPN") }
            return Option(d.label, parts.joined(separator: " · "))
        }
        let before = list.map { $0.j["vpn"].string == id }
        ui.checks("Devices on \(p["name"].string)", options, on: before) { now in
            let changed = list.indices.filter { now[$0] != before[$0] }
            if changed.isEmpty { return }
            app.act("Saved") {
                for i in changed {
                    let v: Any = now[i] ? id : NSNull()
                    try await app.api.post("device_set", ["mac": list[i].mac, "vpn": v])
                }
            }
        }
    }
}
