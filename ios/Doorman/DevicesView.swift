import SwiftUI

struct DevicesView: View {
    @EnvironmentObject var app: AppState
    @State private var filter = "All"
    @State private var macFilter = false

    struct Snap { let enforce: Bool; let wifiBlock: Bool; let devices: [Device]; let speed: J }

    var body: some View {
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
                        app.act(on ? "Protection on" : "Protection off") { try await app.api.post("enforce", ["on": on]) }
                    })) {
                        Text("Protection").subtitle(d.enforce ? "New devices get no internet until you approve them" : "Off: every device gets internet")
                    }.disabled(app.role == "viewer")
                    Button { macFilter = true } label: {
                        Label("MAC filter", systemImage: "list.bullet.rectangle")
                            .subtitle("Allowed \(d.devices.filter { $0.state == "approved" }.count) · blocked \(d.devices.filter { $0.state == "blocked" }.count) · add devices by MAC")
                    }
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
                group(d.enforce ? "Waiting for approval" : "New, not approved yet", shown.filter { $0.state == "pending" }, d.speed, d.enforce)
                group("Paused", shown.filter { $0.state == "approved" && $0.pausedNow }, d.speed, d.enforce)
                group("Approved", shown.filter { $0.state == "approved" && !$0.pausedNow }, d.speed, d.enforce)
                group("Blocked", shown.filter { $0.state == "blocked" }, d.speed, d.enforce)
            }
            .sheet(isPresented: $macFilter) { NavigationStack { MacFilterView(devices: d.devices, wifiBlock: d.wifiBlock, enforce: d.enforce) } }
        }
        .navigationTitle("Devices")
    }

    @ViewBuilder private func group(_ title: String, _ list: [Device], _ speed: J, _ enforce: Bool) -> some View {
        if !list.isEmpty {
            Section("\(title) · \(list.count)") {
                ForEach(list) { dev in
                    NavigationLink { DeviceDetail(dev: dev, enforce: enforce) } label: { DeviceRow(dev: dev, rate: speed[dev.mac]) }
                        .swipeActions(edge: .trailing) {
                            if app.role != "viewer" {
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
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(dev.online ? Color.green : Color.gray.opacity(0.4)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(dev.label)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    private var detail: String {
        var parts: [String] = []
        if !dev.ip.isEmpty { parts.append(dev.ip) }
        if rate["down"].double > 2000 || rate["up"].double > 2000 {
            parts.append("↓ \(formatBits(rate["down"].double)) ↑ \(formatBits(rate["up"].double))")
        } else if dev.online { parts.append("Online") }
        else if dev.lastSeen > 0 { parts.append("Seen " + RelativeDateTimeFormatter().localizedString(for: Date(timeIntervalSince1970: Double(dev.lastSeen)), relativeTo: Date())) }
        else { parts.append(dev.mac) }
        return parts.joined(separator: " · ")
    }
}

struct DeviceDetail: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let dev: Device
    let enforce: Bool
    @State private var name = ""
    @State private var forget = false

    var body: some View {
        Form {
            Section {
                LabeledContent("MAC", value: dev.mac + (dev.privateMac ? " (private)" : ""))
                if !dev.ip.isEmpty { LabeledContent("Address", value: dev.ip) }
                if !dev.hostname.isEmpty { LabeledContent("Calls itself", value: dev.hostname) }
                LabeledContent("Status", value: dev.state == "pending" ? (enforce ? "Waiting for approval" : "New, not approved yet") : dev.state.capitalized)
            }
            if app.role != "viewer" {
                Section("Name") {
                    TextField("Name", text: $name)
                    Button("Save name") { app.act("Renamed") { try await app.api.post("rename", ["mac": dev.mac, "name": name]) } }
                        .disabled(name == dev.name)
                }
                Section {
                    if dev.state != "approved" { Button("Approve") { app.act("Approved") { try await app.api.post("approve", ["mac": dev.mac]) } } }
                    if dev.state != "blocked" { Button("Block", role: .destructive) { app.act("Blocked") { try await app.api.post("block", ["mac": dev.mac]) } } }
                    if dev.state == "approved" {
                        Toggle("Pause internet", isOn: Binding(get: { dev.paused }, set: { on in
                            app.act(on ? "Paused" : "Resumed") { try await app.api.post("device_set", ["mac": dev.mac, "paused": on]) }
                        }))
                    }
                    Button("Wake up (Wake-on-LAN)") { app.act("Wake-up sent") { try await app.api.post("wake", ["mac": dev.mac]) } }
                }
                Section {
                    Button("Forget this device", role: .destructive) { forget = true }
                }
            }
        }
        .navigationTitle(dev.label)
        .onAppear { name = dev.name }
        .confirmationDialog("Forget \(dev.label)?", isPresented: $forget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { app.act("Forgotten") { try await app.api.post("forget", ["mac": dev.mac]) }; dismiss() }
        } message: { Text("If it connects again it counts as a new device.") }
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
                if app.role != "viewer" {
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
            if app.role != "viewer" {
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
                        if app.role != "viewer" {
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
