import SwiftUI

// Router, Home network: separate networks, interfaces and VLANs, addresses
// and DHCP, port forwarding.

private let undoShort = "If the router stops answering, the change is undone after 90 seconds."

// MARK: - Networks

struct NetworksView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api -> (J, J) in
            let r = try await api.need("networks")
            return (r, (try? await api.get("vlans")) ?? J(nil))
        }) { r, vlans in
            let nets = r["networks"].array
            List {
                Section(footer: Text("Keep smart-home gadgets, cameras or guests on a network of their own, and choose what each one may reach.")) {
                    ForEach(nets.indices, id: \.self) { i in
                        if app.can("internet") {
                            TapRow(name(nets[i]), text(nets[i], r)) { menu(nets[i], nets, r) }
                        } else {
                            Text(name(nets[i])).subtitle(text(nets[i], r))
                        }
                    }
                }
                if app.can("internet") { TapRow("Add network") { ui.open { NetworkForm(ports: ports(vlans), vpns: r["vpns"].array) { add($0) } } } }
            }
        }
        .page("Networks", ui)
    }

    private func ports(_ v: J) -> [String] { v["bridges"].array.first { $0["name"].string == "br-lan" }?["ports"].strings ?? [] }
    private func name(_ n: J) -> String { n["main"].bool ? "Main network (\(n["name"].string))" : n["name"].string }

    private func text(_ n: J, _ r: J) -> String {
        var names: [String] = []
        for s in n["ssids"].array where s["enabled"].bool && !names.contains(s["ssid"].string) { names.append(s["ssid"].string) }
        var first: [String] = []
        if let a = n["address"].text { first.append(a) }
        if n["vlan"].exists { first.append("VLAN \(n["vlan"].int)") }
        if !names.isEmpty { first.append("WiFi: " + names.joined(separator: ", ")) }
        let a = n["access"], reach = a["reach"].strings
        let second = [(a["internet"].bool ? "✓" : "✗") + " internet", (a["router"].bool ? "✓" : "✗") + " router",
                      reach.isEmpty ? "reaches no other network" : "reaches " + reach.joined(separator: ", ")]
        var t = first.joined(separator: " · ") + "\n" + second.joined(separator: " · ")
        if let v = vpn(n, r) { t += "\nEverything goes through the VPN " + v["name"].string + (v["on"].bool ? "" : ", which is off") }
        return t
    }

    private func vpn(_ n: J, _ r: J) -> J? {
        guard let id = n["vpn"].text else { return nil }
        return r["vpns"].array.first { $0["id"].string == id }
    }

    /// The normal internet, or one of the VPNs, for everything on a network.
    private func through(_ n: J, _ r: J) {
        let who = n["name"].string, all = r["vpns"].array
        if all.isEmpty { ui.info("Add a VPN first", "You need the WireGuard config of a VPN provider. Add it in Router, VPN, then come back here."); return }
        ui.choose("Internet for \(who)", [Option("Normal internet")] + all.map { Option("VPN: " + $0["name"].string, $0["on"].bool ? nil : "Off right now") }) { i in
            let v: J? = i == 0 ? nil : all[i - 1]
            if v == nil && n["vpn"].text == nil { return }
            let id: Any = v.map { $0["id"].string as Any } ?? NSNull()
            let go: () -> Void = {
                app.act(v.map { "\(who) goes through " + $0["name"].string } ?? "\(who) uses the normal internet") {
                    try await app.api.change("network_vpn", ["name": who, "vpn": id])
                }
            }
            if v == nil {
                ui.ask("Use the normal internet?", "Sites and your provider see the devices on \(who) again.", "Use it", go)
            } else if n["vpn_by_hand"].bool {
                ui.ask("Let Doorman do this?", "\(who) already goes through a VPN, with rules somebody made by hand. Doorman takes them out and makes its own, so nothing runs twice.", "Yes", go)
            } else { go() }
        }
    }

    private func menu(_ n: J, _ nets: [J], _ r: J) {
        let who = n["name"].string
        if n["main"].bool { access(n, nets); return }
        var list = [Option("What it can reach"), Option("Remove this network")]
        if r["vpns"].exists {
            let now = vpn(n, r).map { "VPN: " + $0["name"].string + (n["vpn_by_hand"].bool ? ", set up by hand" : "") }
            list.append(Option("Internet through", now ?? "Normal internet"))
        }
        ui.choose(who, list) { i in
            if i == 0 { access(n, nets); return }
            if i == 2 { through(n, r); return }
            ui.ask("Remove \(who)?", "Its WiFi network, addresses and rules go away; wired ports on it go back to the main network. " + undoShort, "Remove", danger: true) {
                app.act("\(who) removed") { try await app.api.change("network_delete", ["name": who]) }
            }
        }
    }

    private func access(_ n: J, _ nets: [J]) {
        let who = n["name"].string, a = n["access"], reach = a["reach"].strings
        let others = nets.filter { $0["zone"].string != n["zone"].string }
        let options = [Option("The internet"), Option("The router itself", "Its settings pages and this app")]
            + others.map { Option("Devices on " + ($0["main"].bool ? "the main network" : $0["name"].string)) }
        let on = [a["internet"].bool, a["router"].bool] + others.map { reach.contains($0["zone"].string) }
        ui.checks("Devices on \(who) may reach", options, on: on, note: undoShort) { v in
            let zones = others.indices.filter { v[$0 + 2] }.map { others[$0]["zone"].string }
            let set: [String: Any] = ["internet": v[0], "router": v[1], "reach": zones]
            app.act("Saved") { try await app.api.change("network_access", ["name": who, "set": set]) }
        }
    }

    private func add(_ set: [String: Any]) {
        app.act("Network \(set["name"] as? String ?? "") added") { try await app.api.change("network_add", ["set": set]) }
    }
}

struct NetworkForm: View {
    let ports: [String]
    let vpns: [J]
    let save: ([String: Any]) -> Void
    @State private var vpn = ""
    @State private var name = ""
    @State private var preset = "internet"
    @State private var ssid = ""
    @State private var key = ""
    @State private var picked: Set<String> = []

    var body: some View {
        Form {
            Section { FieldRow(field: Field("Name", hint: "iot, cameras, kids"), text: $name) }
            Section("What may devices on it reach?") {
                Picker("Reach", selection: $preset) {
                    Text("Internet only").subtitle("Smart-home gadgets, guests").tag("internet")
                    Text("Nothing").subtitle("Cameras that shouldn't phone home").tag("isolated")
                    Text("Internet and the main network").subtitle("Both ways: a trusted network").tag("trusted")
                }.pickerStyle(.inline).labelsHidden()
            }
            if !vpns.isEmpty && preset == "internet" {
                Section(footer: Text("With a VPN, everything on this network goes through it.")) {
                    Picker("Internet through", selection: $vpn) {
                        Text("Normal internet").tag("")
                        ForEach(vpns.indices, id: \.self) { i in Text(vpns[i]["name"].string).tag(vpns[i]["id"].string) }
                    }
                }
            }
            Section(header: Text("WiFi for it (optional)"), footer: Text("Its own name and password, on all radios.")) {
                FieldRow(field: Field("WiFi name (empty = no WiFi)"), text: $ssid)
                if !ssid.trimmed.isEmpty { FieldRow(field: Field("WiFi password (8 to 63 characters)", "", .secret), text: $key) }
            }
            if !ports.isEmpty {
                Section(header: Text("Wired ports for it (optional)"), footer: Text("These ports leave the main network. " + undoShort)) {
                    ForEach(ports, id: \.self) { p in
                        Toggle(p, isOn: Binding(get: { picked.contains(p) }, set: { if $0 { picked.insert(p) } else { picked.remove(p) } }))
                    }
                }
            }
        }
        .formBar("Add network", ok: !name.trimmed.isEmpty && (ssid.trimmed.isEmpty || (8...63).contains(key.utf8.count)), button: "Add") {
            var set: [String: Any] = ["name": name.trimmed.lowercased(), "preset": preset]
            if !ssid.trimmed.isEmpty { set["ssid"] = ssid.trimmed; set["key"] = key }
            if !vpn.isEmpty && preset == "internet" { set["vpn"] = vpn }
            let sel = ports.filter { picked.contains($0) }
            if !sel.isEmpty { set["ports"] = sel.map { p -> [String: Any] in ["port": p, "tagged": false] } }
            save(set)
            return true
        }
    }
}

// MARK: - Interfaces

struct InterfacesView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("ifaces") }) { r in
            let ifaces = r["interfaces"].array, devices = r["devices"].array
            List {
                Section("Interfaces") {
                    ForEach(ifaces.indices, id: \.self) { i in
                        let f = ifaces[i]
                        tappable(app.can("internet") && !f["loopback"].bool, f["up"].bool, f["name"].string + (f["current"].bool ? " (this app)" : ""), text(f)) { menu(f, r) }
                    }
                    if app.can("internet") { TapRow("Add interface") { add(r) } }
                }
                Section("Devices") {
                    ForEach(devices.indices, id: \.self) { i in
                        tappable(app.can("internet"), devices[i]["up"].bool, devices[i]["name"].string, deviceText(devices[i])) { deviceMenu(devices[i], devices) }
                    }
                }
                if r["vlans"].exists { vlans(r["vlans"], r) }
            }
        }
        .page("Interfaces", ui)
    }

    @ViewBuilder private func tappable(_ can: Bool, _ up: Bool, _ title: String, _ sub: String, _ run: @escaping () -> Void) -> some View {
        if can {
            Button(action: run) { DotRow(up ? .green : .gray, title, sub).foregroundStyle(Color.primary).multilineTextAlignment(.leading) }
        } else { DotRow(up ? .green : .gray, title, sub) }
    }

    private func text(_ i: J) -> String {
        let state = i["disabled"].bool ? "disabled" : i["up"].bool ? "up " + formatDuration(i["uptime"].int)
            : i["error"].text.map { "error: " + $0 } ?? "down"
        let parts = [i["proto"].string.uppercased(), state, i["ipv4"].strings.joined(separator: ", "), i["l3_device"].string,
                     i["zone"].text.map { "zone " + $0 } ?? ""]
        var s = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        let t = i["traffic"]
        if t.exists { s += "\n↓ \(formatBytes(t["rx"].double)) ↑ \(formatBytes(t["tx"].double))" }
        return s
    }

    private func deviceText(_ d: J) -> String {
        let speed = d["carrier"].bool ? d["speed"].string : ""
        let s = [d["type"].string, "MTU \(d["mtu"].int)", d["mac"].string, speed].filter { !$0.isEmpty }.joined(separator: " · ")
        let ports = d["ports"].strings
        return s + (ports.isEmpty ? "" : "\nPorts: " + ports.joined(separator: ", "))
    }

    // --- One interface

    private func menu(_ i: J, _ r: J) {
        let name = i["name"].string, current = i["current"].bool
        var items: [(Option, () -> Void)] = []
        if i["up"].bool {
            items.append((Option("Restart"), { act(name, "restart", "\(name) restarted") }))
            if !current {
                items.append((Option("Stop"), {
                    ui.ask("Stop \(name)?", "Devices and connections that use it go offline until you start it again.", "Stop", danger: true) { act(name, "down", "\(name) stopped") }
                }))
            }
        } else { items.append((Option("Start"), { act(name, "up", "\(name) started") })) }
        items.append((Option("Edit settings"), { edit(i) }))
        items.append((Option("Protocol", protoLabel(i["proto"].string)), { proto(i, r) }))
        items.append((Option("Firewall zone", i["zone"].text ?? "None"), { zone(i, r) }))
        if !current {
            items.append((Option("Delete"), {
                ui.ask("Delete \(name)?", "The interface and its DHCP settings are removed. " + undoShort, "Delete", danger: true) {
                    app.act("\(name) deleted") { try await app.api.change("iface_delete", ["name": name]) }
                }
            }))
        }
        ui.choose(name + (current ? " (the app uses this one)" : ""), items.map { $0.0 }) { items[$0].1() }
    }

    private func act(_ name: String, _ what: String, _ done: String) {
        app.act(done) { try await app.api.post("iface_action", ["name": name, "action": what]) }
    }
    private func save(_ name: String, _ set: [String: Any]) {
        app.act("Saved") { try await app.api.change("iface_edit", ["name": name, "set": set]) }
    }
    private func protoLabel(_ p: String) -> String {
        ["static": "Static address", "dhcp": "DHCP client", "dhcpv6": "DHCPv6 client", "pppoe": "PPPoE", "none": "Unmanaged"][p] ?? p
    }

    private func edit(_ i: J) {
        let name = i["name"].string, c = i["config"], dns = c["dns"].strings.joined(separator: " "), dev = i["device"].string
        switch i["proto"].string {
        case "static":
            ui.form("Edit \(name)", [Field("Address", c["ipaddr"].string, .address, needed: true), Field("Netmask", c["netmask"].string, .address),
                                     Field("Gateway (optional)", c["gateway"].string, .address), Field("DNS servers (optional)", dns, .address), Field("Device", dev)],
                    note: i["current"].bool ? "The app connects through this interface. If it can't reach the router after the change, the router undoes it after 90 seconds." : nil) { v in
                save(name, ["ipaddr": v[0], "netmask": v[1], "gateway": v[2], "dns": v[3], "device": v[4]])
            }
        case "pppoe":
            ui.form("Edit \(name)", [Field("User name", c["username"].string), Field("Password (empty = keep)", "", .secret),
                                     Field("DNS servers (empty = from the ISP)", dns, .address), Field("Device", dev)]) { v in
                save(name, ["username": v[0], "password": v[1], "dns": v[2], "device": v[3]])
            }
        default:
            ui.form("Edit \(name)", [Field("DNS servers (empty = automatic)", dns, .address), Field("Device", dev)]) { v in
                save(name, ["dns": v[0], "device": v[1]])
            }
        }
    }

    private func proto(_ i: J, _ r: J) {
        let name = i["name"].string, all = r["protos"].strings, now = i["proto"].string
        ui.choose("Protocol for \(name)", all.map { Option(protoLabel($0)) }, now: all.firstIndex(of: now)) { n in
            let p = all[n]
            if p == now { return }
            if p == "static" {
                ui.form("Static address for \(name)", [Field("Address", "", .address, needed: true), Field("Netmask", "255.255.255.0", .address, needed: true), Field("Gateway (optional)", "", .address)]) { v in
                    save(name, ["proto": p, "ipaddr": v[0], "netmask": v[1], "gateway": v[2]])
                }
            } else if p == "pppoe" {
                ui.form("PPPoE login for \(name)", [Field("User name", needed: true), Field("Password", "", .secret, needed: true)]) { v in
                    save(name, ["proto": p, "username": v[0], "password": v[1]])
                }
            } else { save(name, ["proto": p]) }
        }
    }

    private func zone(_ i: J, _ r: J) {
        let zones = [""] + r["zones"].strings
        ui.choose("Firewall zone for \(i["name"].string)", zones.map { Option($0.isEmpty ? "None" : $0) }, now: zones.firstIndex(of: i["zone"].string)) { n in
            save(i["name"].string, ["zone": zones[n]])
        }
    }

    private func add(_ r: J) {
        ui.form("Add interface", [Field("Name (letters, digits, _)", needed: true), Field("Device", hint: "br-lan, lan4, wan.100", needed: true),
                                  Field("Static address (empty = DHCP client)", "", .address), Field("Firewall zone (\(r["zones"].strings.joined(separator: ", ")))")], button: "Add") { v in
            var set: [String: Any] = ["device": v[1], "zone": v[3], "proto": v[2].isEmpty ? "dhcp" : "static"]
            if !v[2].isEmpty { set["ipaddr"] = v[2] }
            let body: [String: Any] = ["name": v[0], "set": set]
            app.act("\(v[0]) added") { try await app.api.change("iface_add", body) }
        }
    }

    // --- One device

    private func deviceMenu(_ d: J, _ all: [J]) {
        let name = d["name"].string, c = d["configured"]
        func numbers() {
            ui.form("Edit \(name)", [Field("MTU (empty = default)", c["mtu"].string, .number), Field("MAC address (empty = default)", c["macaddr"].string)]) { v in
                app.act("Saved") { try await app.api.change("device_edit", ["name": name, "set": ["mtu": v[0], "macaddr": v[1]]]) }
            }
        }
        guard d["type"].string == "bridge" && c.exists else { numbers(); return }
        ui.choose(name, [Option("MTU and MAC address"), Option("Bridge ports")]) { i in
            if i == 0 { numbers(); return }
            // Physical ports and VLANs; WiFi joins bridges by itself and isn't listed.
            let cur = c["ports"].strings
            var names = all.filter { ["dsa", "ethernet", "vlan", "8021q"].contains($0["type"].string) && $0["name"].string != name }.map { $0["name"].string }
            for p in cur where !names.contains(p) { names.append(p) }
            let list = names
            ui.checks("Ports in \(name)", list.map { Option($0) }, on: list.map { cur.contains($0) }, note: undoShort) { v in
                let sel = list.indices.filter { v[$0] }.map { list[$0] }
                app.act("Saved") { try await app.api.change("device_edit", ["name": name, "set": ["ports": sel]]) }
            }
        }
    }

    // --- VLANs

    @ViewBuilder private func vlans(_ v: J, _ r: J) -> some View {
        let bv = v["bridge"].array, tv = v["tagged"].array
        Section("VLANs") {
            if bv.isEmpty && tv.isEmpty {
                Note("No VLANs. A VLAN splits ports into separate networks (cameras, smart-home, work), or carries several networks on one cable to a switch or access point.")
            }
            ForEach(bv.indices, id: \.self) { i in vlanRow(bv[i], "VLAN \(bv[i]["vid"].int) on \(bv[i]["bridge"].string)", portsText(bv[i]), v) }
            ForEach(tv.indices, id: \.self) { i in vlanRow(tv[i], tv[i]["device"].string, "VLAN \(tv[i]["vid"].int) tagged on \(tv[i]["port"].string)", v) }
            if app.can("internet") {
                TapRow("Add VLAN", "On the LAN ports, or tagged on one port (e.g. an ISP VLAN on wan)") { addVlan(v, r) }
            }
        }
    }

    private func portsText(_ x: J) -> String {
        let p = x["ports"].array
        return p.isEmpty ? "No ports" : p.map { $0["port"].string + ($0["tagged"].bool ? " (tagged)" : "") }.joined(separator: ", ")
    }

    @ViewBuilder private func vlanRow(_ x: J, _ title: String, _ text: String, _ v: J) -> some View {
        let used = x["interfaces"].strings
        let sub = text + (used.isEmpty ? "\nNo interface uses it yet" : "\nUsed by " + used.joined(separator: ", "))
        if app.can("internet") { TapRow(title, sub) { vlanMenu(x, title, v) } } else { Text(title).subtitle(sub) }
    }

    private func vlanMenu(_ x: J, _ title: String, _ v: J) {
        let id = x["id"].string
        func remove() {
            ui.ask("Delete \(title)?", "Interfaces on it stop working until you give them another device. Its ports go back to VLAN 1. " + undoShort, "Delete", danger: true) {
                app.act("VLAN deleted") { try await app.api.change("vlan_delete", ["id": id]) }
            }
        }
        guard x["bridge"].exists else { ui.choose(title, [Option("Delete")]) { _ in remove() }; return }
        ui.choose(title, [Option("Ports"), Option("Delete")]) { i in
            if i == 1 { remove(); return }
            let members = v["bridges"].array.first { $0["name"].string == x["bridge"].string }?["ports"].strings ?? []
            var now: [String: Int] = [:]
            for p in x["ports"].array { now[p["port"].string] = p["tagged"].bool ? 2 : 1 }
            let start = now
            ui.open {
                VlanPorts(title: "Ports in \(title)", members: members, state: start) { ports in
                    app.act("Saved") { try await app.api.change("vlan_edit", ["id": id, "set": ["ports": ports]]) }
                }
            }
        }
    }

    private func addVlan(_ v: J, _ r: J) {
        let bridges = v["bridges"].array.filter { !$0["ports"].array.isEmpty }, ports = v["ports"].strings
        ui.choose("Add VLAN", bridges.map { Option("On \($0["name"].string)", "Splits its ports") } + [Option("Tagged on one port")]) { n in
            if n < bridges.count {
                let b = bridges[n], name = b["name"].string
                vlanForm(r, "VLAN on \(name)", dhcp: false) { vid, more in
                    ui.open {
                        VlanPorts(title: "Ports in VLAN \(vid)", members: b["ports"].strings, state: [:]) { sel in
                            send(["kind": "bridge", "bridge": name, "vid": vid, "ports": sel], more, vid)
                        }
                    }
                }
            } else {
                ui.choose("Which port?", ports.map { Option($0) }) { k in
                    vlanForm(r, "Tagged VLAN on \(ports[k])", dhcp: true) { vid, more in
                        send(["kind": "tagged", "port": ports[k], "vid": vid], more, vid)
                    }
                }
            }
        }
    }

    private func vlanForm(_ r: J, _ title: String, dhcp: Bool, _ next: @escaping (Int, [String: Any]) -> Void) {
        ui.form(title, [Field("VLAN id (1 to 4094)", "", .number, needed: true), Field("New interface name (empty = none yet)"),
                        Field(dhcp ? "Static address (empty = DHCP client)" : "Router address on it", "", .address, hint: dhcp ? "" : "192.168.10.1"),
                        Field("Firewall zone (\(r["zones"].strings.joined(separator: ", ")))")],
                note: "VLAN 1 is made for the ports' current network the first time, so nothing already connected changes.", button: "Next") { v in
            guard let vid = Int(v[0]), (1...4094).contains(vid) else { app.show("The VLAN id must be 1 to 4094"); return }
            var set: [String: Any] = [:]
            if !v[2].isEmpty { set["proto"] = "static"; set["ipaddr"] = v[2] } else if dhcp { set["proto"] = "dhcp" }
            if !v[3].isEmpty { set["zone"] = v[3] }
            next(vid, v[1].isEmpty ? [:] : ["iface": v[1], "set": set])
        }
    }

    private func send(_ f: [String: Any], _ more: [String: Any], _ vid: Int) {
        let body: [String: Any] = ["set": f.merging(more) { a, _ in a }]
        app.act("VLAN \(vid) added") { try await app.api.change("vlan_add", body) }
    }
}

/// Each port: not in the VLAN, untagged (its own traffic is this VLAN) or
/// tagged (carries it to a VLAN-aware switch).
struct VlanPorts: View {
    let title: String
    let members: [String]
    @State var state: [String: Int]
    let save: ([[String: Any]]) -> Void

    var body: some View {
        Form {
            Section(footer: Text("Untagged: a device plugged into it is on this VLAN (a port is untagged in one VLAN only, so it leaves its other one). Tagged: the port carries this VLAN to a switch or access point that understands VLANs.")) {
                ForEach(members, id: \.self) { p in
                    Picker(p, selection: Binding(get: { state[p] ?? 0 }, set: { state[p] = $0 })) {
                        Text("Not in this VLAN").tag(0)
                        Text("Untagged").tag(1)
                        Text("Tagged").tag(2)
                    }
                }
            }
        }
        .formBar(title) {
            save(members.compactMap { p -> [String: Any]? in
                let s = state[p] ?? 0
                return s == 0 ? nil : ["port": p, "tagged": s == 2]
            })
            return true
        }
    }
}

// MARK: - Addresses and DHCP

struct LanView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("lan") }) { r in
            let d = r["dhcp"], fixed = r["fixed"].array
            List {
                Section("This router") {
                    edit("Address", r["ipaddr"].string + " · " + r["netmask"].string) { address(r) }
                }
                Section(header: Text("DHCP"), footer: Text("DHCP gives each device its address. Turn it off only when another device in your network does that.")) {
                    if app.can("internet") {
                        SwitchRow("Give out addresses", on: d["enabled"].bool) { on in
                            if on { app.act("DHCP on") { try await app.api.change("dhcp_server", ["on": true]) }; return }
                            ui.ask("Turn DHCP off?", "Devices that join get no address from this router any more. Do this only when another device in your network gives them out. " + undoShort, "Turn off", danger: true) {
                                app.act("DHCP off") { try await app.api.change("dhcp_server", ["on": false]) }
                            }
                        }
                    } else { Text("Give out addresses").subtitle(d["enabled"].bool ? "On" : "Off") }
                    if d["enabled"].bool { edit("Address range", range(r)) { pool(d) } }
                }
                Section(header: Text("Fixed addresses"), footer: Text("Give a device a fixed address on its page in the Devices tab.")) {
                    if fixed.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(fixed.indices, id: \.self) { i in
                        edit(fixed[i]["name"].text ?? fixed[i]["mac"].string, fixed[i]["ip"].string + " · " + fixed[i]["mac"].string) { free(fixed[i]) }
                    }
                }
            }
        }
        .page("Addresses and DHCP", ui)
    }

    @ViewBuilder private func edit(_ title: String, _ sub: String, _ run: @escaping () -> Void) -> some View {
        if app.can("internet") { TapRow(title, sub, run: run) } else { Text(title).subtitle(sub) }
    }

    private func range(_ r: J) -> String {
        let d = r["dhcp"], start = d["start"].int, last = start + d["limit"].int - 1
        let net = r["ipaddr"].string.split(separator: ".").prefix(3).joined(separator: ".")
        let span = r["netmask"].string == "255.255.255.0" ? "\(net).\(start) to \(net).\(last)" : "Number \(start) to \(last)"
        return span + ", kept for " + d["leasetime"].string
    }

    private func address(_ r: J) {
        ui.form("Router address", [Field("Address", r["ipaddr"].string, .address, needed: true)],
                note: "Devices keep their old address until they reconnect. If you open the app with this address, change it in the app too: Settings, then the router. " + undoShort) { v in
            if v[0] == r["ipaddr"].string { return }
            let ip = v[0], old = r["ipaddr"].string
            app.act("Router address changed") { try await app.moveAddress(from: old, to: ip) }
        }
    }

    private func pool(_ d: J) {
        ui.form("Address range", [Field("First number", d["start"].string, .number, needed: true), Field("How many addresses", d["limit"].string, .number, needed: true),
                                  Field("Kept for", d["leasetime"].string, hint: "12h", needed: true)]) { v in
            guard let start = Int(v[0]), let limit = Int(v[1]) else { app.show("Enter numbers"); return }
            app.act("Saved") { try await app.api.change("lan_set", ["start": start, "limit": limit, "leasetime": v[2]]) }
        }
    }

    private func free(_ f: J) {
        ui.ask("Remove this fixed address?", "\(f["name"].text ?? f["mac"].string) may get another address next time it connects.", "Remove", danger: true) {
            app.act("Removed") { try await app.api.post("fixed_del", ["id": f["id"].string]) }
        }
    }
}

extension AppState {
    /// Change the router's address. An app that uses that very address follows it,
    /// and goes back when the router undoes the change.
    func moveAddress(from old: String, to ip: String) async throws {
        guard let before = current, before.direct, var u = URLComponents(string: before.url), u.host == old else {
            try await api.change("lan_set", ["ipaddr": ip])
            return
        }
        let r = try await api.post("lan_set", ["ipaddr": ip])
        u.host = ip
        var now = before
        now.url = u.string ?? before.url
        save(now)
        guard r["confirm_within"].exists else { return }
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            if (try? await api.get("info")) != nil, (try? await api.post("confirm")) != nil { return }
        }
        save(before)
        throw AppError("The app couldn't reach the router at \(ip), so the router undoes the change by itself within 90 seconds")
    }
}

// MARK: - Port forwarding

struct ForwardsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("lan") }) { r in
            let list = r["forwards"].array
            List {
                Section(footer: Text("A port forward lets anyone on the internet reach a device at home on that port. Open only what you need.")) {
                    if list.isEmpty { Text("No port forwards").foregroundStyle(.secondary) }
                    ForEach(list.indices, id: \.self) { i in row(list[i]) }
                }
                if app.can("internet") { TapRow("Add port forward") { ui.open { ForwardForm(old: J(nil)) { set in
                    if !r["open_for"].bool { app.act("Port forward added") { try await app.api.post("forward_add", set) }; return }
                    howLong { h in
                        app.act(h > 0 ? "Open for \(plural(h, "hour"))" : "Port forward added") { try await app.api.post("forward_add", set.merging(["hours": h]) { a, _ in a }) }
                    }
                } } } }
            }
        }
        .page("Port forwarding", ui)
    }

    private func text(_ f: J) -> String {
        let inside = f["port"].text.map { ":" + $0 } ?? ""
        return "\(f["proto"].string.uppercased().replacingOccurrences(of: " ", with: "+")) \(f["ext_port"].string) to \(f["ip"].string)\(inside)" +
            (f["until"].int > 0 ? "\nCloses by itself at \(Clock.stamp(f["until"].int))" : "")
    }

    private func howLong(_ pick: @escaping (Int) -> Void) {
        let all = [1, 4, 24, 0]
        ui.choose("Open for how long?", all.map { $0 == 0 ? Option("Always", "Until you close it") : Option(plural($0, "hour"), "Closes by itself, the rule stays in the list") }) { pick(all[$0]) }
    }

    private func openFor(_ f: J) {
        let id = f["id"].string
        howLong { h in app.act(h > 0 ? "Open for \(plural(h, "hour"))" : "Open") { try await app.api.post("forward_set", ["id": id, "hours": h]) } }
    }

    @ViewBuilder private func row(_ f: J) -> some View {
        let id = f["id"].string
        if app.can("internet") {
            HStack {
                Button { menu(f) } label: { Text(f["name"].text ?? "Port forward").foregroundStyle(Color.primary).subtitle(text(f)) }.buttonStyle(.borderless)
                Spacer()
                Toggle("", isOn: Binding(get: { f["enabled"].bool }, set: { on in
                    if on && f["until"].exists { openFor(f); return }
                    app.act(on ? "Port forward on" : "Port forward off") { try await app.api.post("forward_set", ["id": id, "enabled": on]) }
                })).labelsHidden()
            }
        } else { Text(f["name"].text ?? "Port forward").subtitle(text(f) + (f["enabled"].bool ? "" : " · off")) }
    }

    private func menu(_ f: J) {
        let id = f["id"].string
        ui.choose(f["name"].text ?? "Port forward", [Option("Edit"), Option("Delete")] + (f["until"].exists && f["enabled"].bool ? [Option("Open for how long", f["until"].int > 0 ? "Until " + Clock.stamp(f["until"].int) : "Always")] : [])) { i in
            if i == 2 { openFor(f); return }
            if i == 0 {
                ui.open {
                    ForwardForm(old: f) { set in
                        app.act("Saved") { try await app.api.post("forward_set", set.merging(["id": id]) { a, _ in a }) }
                    }
                }
            } else {
                ui.ask("Delete this port forward?", text(f), "Delete", danger: true) {
                    app.act("Port forward deleted") { try await app.api.post("forward_del", ["id": id]) }
                }
            }
        }
    }
}

struct ForwardForm: View {
    let old: J
    let save: ([String: Any]) -> Void
    @EnvironmentObject var app: AppState
    @State private var name: String
    @State private var outside: String
    @State private var ip: String
    @State private var inside: String
    @State private var proto: String
    @State private var devices: [Device] = []

    init(old: J, save: @escaping ([String: Any]) -> Void) {
        self.old = old; self.save = save
        _name = State(initialValue: old["name"].string)
        _outside = State(initialValue: old["ext_port"].string)
        _ip = State(initialValue: old["ip"].string)
        _inside = State(initialValue: old["port"].string)
        _proto = State(initialValue: old["proto"].text ?? "tcp")
    }

    var body: some View {
        Form {
            Section(footer: Text("Give the device a fixed address too, or the port forward can end up at another device.")) {
                FieldRow(field: Field("Name", hint: "Game server"), text: $name)
                FieldRow(field: Field("Port on the internet side", hint: "25565, or 6000-6010"), text: $outside)
                FieldRow(field: Field("Device's address", "", .address), text: $ip)
                if !devices.isEmpty {
                    Menu("Pick a device") {
                        ForEach(devices) { d in Button("\(d.label) (\(d.ip))") { ip = d.ip } }
                    }
                }
                FieldRow(field: Field("Port on the device (empty = the same)"), text: $inside)
                Picker("Type", selection: $proto) {
                    Text("TCP").tag("tcp")
                    Text("UDP").tag("udp")
                    Text("TCP and UDP").tag("tcp udp")
                }
            }
        }
        .formBar(old.exists ? "Edit port forward" : "Add port forward", ok: !name.trimmed.isEmpty && !outside.trimmed.isEmpty && !ip.trimmed.isEmpty) {
            let same = inside.trimmed.isEmpty ? outside.trimmed : inside.trimmed
            save(["name": name.trimmed, "ext_port": outside.trimmed, "ip": ip.trimmed, "port": same, "proto": proto])
            return true
        }
        .task {
            if let r = try? await app.api.get("list") {
                devices = r["devices"].array.map { Device(j: $0) }.filter { !$0.ip.isEmpty }.sorted { $0.label.lowercased() < $1.label.lowercased() }
            }
        }
    }
}
