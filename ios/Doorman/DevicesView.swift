import SwiftUI

struct DevicesView: View {
    @EnvironmentObject var app: AppState
    @State private var filter = "All"
    @State private var macFilter = false
    @State private var protect = false

    struct Snap { let enforce: Bool; let wifiBlock: Bool; let devices: [Device]; let speed: J }

    var body: some View {
        if app.isSwitch {
            NotOnSwitch(title: "Devices are on the main router", text: "A switch only passes their traffic on. Switch to your main router under Router, Routers and Tailscale: this switch is on its network map.").navigationTitle("Devices")
        } else { devices }
    }

    private var devices: some View {
        Loader(load: { api in
            async let l = api.get("list")
            async let s = api.get("speed")
            let list = try await l
            return Snap(enforce: list["enforce"].bool, wifiBlock: list["wifi_block"].bool,
                        devices: list["devices"].array.map(Device.init), speed: (try? await s)?["bps"] ?? J(nil))
        }) { d in
            List {
                Section {
                    Toggle(isOn: Binding(get: { d.enforce }, set: { on in
                        // Devices that joined while it was off would lose their internet: ask about them first.
                        if on && d.devices.contains(where: { $0.state == "pending" }) { protect = true; return }
                        app.act(on ? "Protection on" : "Protection off") { try await app.api.post("enforce", ["on": on]) }
                    })) {
                        Text("Protection").subtitle(d.enforce ? "New devices get no internet until you approve them" : "Off: every device gets internet")
                    }.disabled(!app.can("devices"))
                    Button { macFilter = true } label: {
                        Label("MAC filter", systemImage: "list.bullet.rectangle")
                            .subtitle("Allowed \(d.devices.filter { $0.state == "approved" }.count) · blocked \(d.devices.filter { $0.state == "blocked" }.count) · add devices by MAC")
                    }
                    NavigationLink { FamilyView() } label: {
                        Label("Family", systemImage: "figure.2.and.child.holdinghands")
                    }
                    NavigationLink { DataView() } label: { Label("Data use", systemImage: "chart.bar") }
                    Picker("Show", selection: $filter) {
                        ForEach(["All", "Online", "Waiting", "Blocked"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                }
                let shown = d.devices.filter {
                    switch filter {
                    case "Online": return $0.online
                    case "Waiting": return $0.state == "pending"
                    case "Blocked": return $0.state == "blocked" || $0.pausedNow
                    default: return true
                    }
                }.sorted { ($0.online ? 0 : 1, $0.label.lowercased()) < ($1.online ? 0 : 1, $1.label.lowercased()) }
                group(d.enforce ? "Waiting for approval" : "New, not approved yet", shown.filter { $0.state == "pending" }, d.speed, d.devices)
                group("Paused", shown.filter { $0.state == "approved" && $0.pausedNow }, d.speed)
                group("Approved", shown.filter { $0.state == "approved" && !$0.pausedNow }, d.speed)
                group("Blocked", shown.filter { $0.state == "blocked" }, d.speed)
            }
            .confirmationDialog(newText(d.devices), isPresented: $protect, titleVisibility: .visible) {
                Button("Approve all") { turnOn(approve: d.devices.filter { $0.state == "pending" }) }
                Button("Hold them back") { turnOn(approve: []) }
            } message: { Text("With protection on they lose their internet until you approve them.") }
            .sheet(isPresented: $macFilter) { NavigationStack { MacFilterView(devices: d.devices, wifiBlock: d.wifiBlock, enforce: d.enforce) } }
        }
        .navigationTitle("Devices")
    }

    private func newText(_ all: [Device]) -> String {
        let n = all.filter { $0.state == "pending" }.count
        return n == 1 ? "1 device isn't approved yet" : "\(n) devices aren't approved yet"
    }
    private func turnOn(approve list: [Device]) {
        app.act("Protection on") {
            for d in list { try await app.api.post("approve", ["mac": d.mac]) }
            try await app.api.post("enforce", ["on": true])
        }
    }

    private func name(_ mac: String, _ all: [Device]) -> String? {
        mac.isEmpty ? nil : all.first { $0.mac == mac }?.label
    }

    @ViewBuilder private func group(_ title: String, _ list: [Device], _ speed: J, _ all: [Device] = []) -> some View {
        if !list.isEmpty {
            Section("\(title) · \(list.count)") {
                ForEach(list) { dev in
                    NavigationLink { DeviceDetail(mac: dev.mac) } label: { DeviceRow(dev: dev, rate: speed[dev.mac], before: name(dev.sameAs, all)) }
                        .swipeActions(edge: .trailing) {
                            if app.can("devices") {
                                if dev.state != "blocked" {
                                    Button("Block") { app.act("Blocked") { try await app.api.post("block", ["mac": dev.mac]) } }.tint(.red)
                                }
                                if dev.state != "approved" {
                                    Button("Approve") { app.act("Approved") { try await app.api.post("approve", ["mac": dev.mac]) } }.tint(.green)
                                }
                            }
                        }
                }
            }
        }
    }
}

struct DeviceRow: View {
    let dev: Device
    let rate: J
    /// What a new device probably was before it changed its MAC.
    var before: String?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: DeviceTypes.of(dev).kind.icon).font(.title3).foregroundStyle(.secondary).frame(width: 30)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(dev.online ? Color.green : Color.gray).frame(width: 9, height: 9).offset(x: 2, y: 3)
                }
                .accessibilityLabel(DeviceTypes.of(dev).kind.title + (dev.online ? ", online" : ", offline"))
            VStack(alignment: .leading, spacing: 2) {
                Text(DeviceTypes.label(dev))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
                if let before { Text("Maybe \(before) with a new MAC").font(.footnote).foregroundStyle(.orange) }
            }
        }
    }
    private var detail: String {
        var parts: [String] = []
        if !dev.ip.isEmpty { parts.append(dev.ip) }
        if rate["down"].double > 2000 || rate["up"].double > 2000 {
            parts.append("↓ \(formatBits(rate["down"].double)) ↑ \(formatBits(rate["up"].double))")
        } else if dev.online { parts.append("Online") }
        else if dev.lastSeen > 0 { parts.append(Clock.seen(dev.lastSeen)) }
        else { parts.append(dev.mac) }
        if dev.allowUntil > 0 { parts.append("until " + DeviceDetail.until(dev.allowUntil)) }
        if dev.only && dev.state == "approved" { parts.append("Internet only") }
        if let s = dev.speed, s.on { parts.append("Max " + s.text) }
        if !dev.profileName.isEmpty { parts.append(dev.profileName) }
        if !dev.vpnName.isEmpty { parts.append("VPN: " + dev.vpnName) }
        return parts.joined(separator: " · ")
    }
}

/// Allowed and blocked lists by MAC, adding devices before they connect, and
/// keeping blocked devices off the WiFi.
struct MacFilterView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let devices: [Device]
    let wifiBlock: Bool
    let enforce: Bool
    @State private var adding = false
    @State private var bulk = false
    @State private var mac = ""
    @State private var name = ""
    @State private var list = ""

    var body: some View {
        List {
            Section {
                Text("Allowed devices get internet. Blocked ones get none, and no access to your other devices. " +
                     (enforce ? "New devices wait for your approval." : "Protection is off, so devices on neither list get internet too."))
                    .font(.footnote).foregroundStyle(.secondary)
                if app.can("devices") {
                    Toggle(isOn: Binding(get: { wifiBlock }, set: { on in
                        app.act(on ? "Blocked devices can't join the WiFi" : "Off") { try await app.api.post("wifi_block", ["on": on]) }
                    })) { Text("Keep blocked devices off the WiFi").subtitle("They can't even join (unblocking takes up to 2 minutes)") }
                }
            }
            section("Allowed", "approved")
            section("Blocked", "blocked")
            if devices.contains(where: { $0.state == "pending" }) { section(enforce ? "Waiting for approval" : "New, not approved yet", "pending") }
        }
        .navigationTitle("MAC filter")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            if app.can("devices") {
                ToolbarItem(placement: .primaryAction) {
                    Menu { Button("Add one MAC") { adding = true }; Button("Add a list") { bulk = true } } label: { Image(systemName: "plus") }
                }
            }
        }
        .alert("Add by MAC address", isPresented: $adding) {
            TextField("aa:bb:cc:dd:ee:ff", text: $mac).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Name (optional)", text: $name)
            Button("Allow") { add("approved") }
            Button("Block", role: .destructive) { add("blocked") }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The MAC is on the device's label or in its WiFi settings.") }
        .sheet(isPresented: $bulk) {
            NavigationStack {
                Form {
                    Section(footer: Text("One device per line: its MAC, then a name if you like.")) {
                        TextEditor(text: $list).frame(minHeight: 180).font(.body.monospaced())
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Button("Allow all") { addList("approved") }
                    Button("Block all", role: .destructive) { addList("blocked") }
                }
                .navigationTitle("Add a list")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { bulk = false } } }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ state: String) -> some View {
        let l = devices.filter { $0.state == state }.sorted { $0.label.lowercased() < $1.label.lowercased() }
        Section("\(title) · \(l.count)") {
            if l.isEmpty { Text("None").foregroundStyle(.secondary) }
            ForEach(l) { d in
                Text(d.label).subtitle(d.mac + (d.privateMac ? " · private MAC" : "") + (d.online ? " · online" : ""))
                    .swipeActions {
                        if app.can("devices") {
                            Button("Remove", role: .destructive) { app.act("Removed") { try await app.api.post("forget", ["mac": d.mac]) } }
                            if state != "blocked" { Button("Block") { app.act("Blocked") { try await app.api.post("block", ["mac": d.mac]) } }.tint(.orange) }
                            if state != "approved" { Button("Allow") { app.act("Allowed") { try await app.api.post("approve", ["mac": d.mac]) } }.tint(.green) }
                        }
                    }
            }
        }
    }

    private func add(_ state: String) {
        let m = mac, n = name
        if MacTools.isPrivate(m) { app.show("Note: that's a private MAC; the device may change it") }
        app.act(state == "blocked" ? "Blocked" : "Allowed") { try await app.api.post("mac_add", ["mac": m, "name": n, "state": state]) }
        mac = ""; name = ""; dismiss()
    }
    private func addList(_ state: String) {
        let t = list
        bulk = false
        app.act {
            let r = try await app.api.post("mac_bulk", ["text": t, "state": state])
            let skipped = r["skipped"].array.count
            app.show("\(r["added"].int) \(state == "blocked" ? "blocked" : "allowed")" + (skipped > 0 ? ", \(skipped) lines skipped" : ""))
        }
        list = ""; dismiss()
    }
}
