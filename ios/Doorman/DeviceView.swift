import SwiftUI

/// One device: what it uses, and everything that can be done with it.
struct DeviceDetail: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let mac: String

    struct Snap {
        let device: Device?
        let all: [Device]
        let enforce: Bool
        /// The router offloads connections, which then skip the speed limits.
        let offloading: Bool
        /// Minutes until a device counts as gone; 0 when the router is older than 4.8.5.
        let presenceAfter: Int
        /// False: devices on the same WiFi still reach those with internet only.
        let onlyReady: Bool
        let history: J
        let online: [J]
        let family: J
        let month: Double?
        let today: Double?
    }
    enum Edit: String, Identifiable { case name, speed, day, month, schedule, blocks, profile, vpn, same, kind; var id: String { rawValue } }

    @StateObject private var ui = Popups()
    @State private var daily = false
    @State private var speed = J(nil)
    @State private var edit: Edit?
    @State private var forget = false
    @State private var presence = false
    @State private var offload = false

    var body: some View {
        Loader(load: { api in
            let m = mac
            async let l = api.get("list")
            async let h = api.get("history", "mac=" + m)
            async let o = api.get("online", "mac=" + m)
            async let f = api.get("family")
            async let u = api.get("usage")
            async let t = api.get("today")
            let list = try await l
            let used = ((try? await u) ?? J(nil))["bytes"][m]
            let day = ((try? await t) ?? J(nil))["devices"][m]
            let all = list["devices"].array.map(Device.init)
            return Snap(device: all.first { $0.mac == m }, all: all,
                        enforce: list["enforce"].bool, offloading: list["offloading"].bool, presenceAfter: list["presence_after"].int,
                        onlyReady: !list["only_ready"].exists || list["only_ready"].bool,
                        history: (try? await h) ?? J(nil), online: ((try? await o) ?? J(nil))["days"].array,
                        family: (try? await f) ?? J(nil),
                        month: used.exists ? used["down"].double + used["up"].double : nil,
                        today: day.exists ? day.double : nil)
        }) { s in
            if let d = s.device { page(d, s) } else {
                Text("This device isn't on the list any more.").foregroundStyle(.secondary)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .popups(ui)
        .task {
            while !Task.isCancelled {
                if let r = try? await app.api.get("speed") { speed = r }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func page(_ d: Device, _ s: Snap) -> some View {
        List {
            header(d, s)
            settings(d, s)
            UsageSection(history: s.history, daily: $daily)
            HoursSection(days: s.online)
            SitesSection(sites: s.history["sites"])
        }
        .navigationTitle(DeviceTypes.label(d))
        .sheet(item: $edit) { e in NavigationStack { form(e, d, s) } }
        .confirmationDialog("Forget \(d.label)?", isPresented: $forget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { send("Forgotten", "forget"); dismiss() }
        } message: { Text("If it connects again it counts as a new device.") }
        .alert("Tell you when \(d.label) comes home or leaves?", isPresented: $presence) {
            Button("Turn on") { set("Alerts on", "presence", true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The people who use it should know about this.") }
        .alert("Turn flow offloading off?", isPresented: $offload) {
            Button("Turn off") { app.act("Flow offloading is off") { try await app.api.change("offload_off", [:]) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This router uses flow offloading: running connections skip the firewall, so the speed limit won't hold them back.\n\nWithout it the router's processor does more work. On a fast line the top speed can drop for everyone.")
        }
    }

    // MARK: Top

    @ViewBuilder private func header(_ d: Device, _ s: Snap) -> some View {
        let r = speed["bps"][mac]
        let facts = [d.mac + (d.privateMac ? " (private)" : ""), d.ip, d.hostname == d.label ? "" : d.hostname].filter { !$0.isEmpty }
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(d.stateText(s.enforce)).font(.headline).foregroundStyle(color(d, s.enforce))
                    Spacer()
                    Text(d.online ? "Online" : d.lastSeen > 0 ? Clock.seen(d.lastSeen) : "Offline")
                        .foregroundStyle(d.online ? Color.green : Color.secondary)
                }
                if d.online {
                    Text("↓ \(formatBits(r["down"].double))   ↑ \(formatBits(r["up"].double))").font(.title3.monospacedDigit())
                }
                if DeviceTypes.of(d).kind != .other {
                    Label(DeviceTypes.of(d).text, systemImage: DeviceTypes.of(d).kind.icon).font(.footnote).foregroundStyle(.secondary)
                }
                Text(facts.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                if d.bonusUntil > 0 {
                    Text("Extra time until \(Clock.time(d.bonusUntil)), then the pause returns.").font(.footnote).foregroundStyle(.orange)
                }
                if d.allowUntil > 0 && d.state == "approved" {
                    Text("Approved until \(DeviceDetail.until(d.allowUntil)), then it waits again.").font(.footnote).foregroundStyle(.orange)
                }
            }.padding(.vertical, 4)
            buttons(d)
            if app.can("devices") && d.canOnly && d.state == "pending" { Button("Internet only: try it first") { app.tryOnly(d, ui) } }
            if app.can("devices") && d.allowUntil > 0 && d.state == "approved" { Button("Keep approved") { send("Approved for good", "approve") } }
            if app.can("devices"), !d.sameAs.isEmpty, let old = s.all.first(where: { $0.mac == d.sameAs }) {
                Button("Is it \(old.label) with a new MAC?") { edit = .same }
            }
        }
    }

    private func color(_ d: Device, _ enforce: Bool) -> Color {
        if d.state == "blocked" { return .red }
        return d.pausedNow || (d.state == "pending" && enforce) ? .orange : .green
    }

    @ViewBuilder private func buttons(_ d: Device) -> some View {
        let approve = app.can("devices"), limit = app.can("limits")
        if approve || (limit && d.state == "approved") {
            HStack {
                if d.state != "approved" {
                    Button("Approve") { send("Approved", "approve") }.buttonStyle(.borderedProminent)
                } else if limit && d.paused {
                    Button("Resume internet") { set("Internet resumed", "paused", false) }.buttonStyle(.borderedProminent)
                } else if limit {
                    Button("Pause internet") { set("Internet paused", "paused", true) }.buttonStyle(.bordered)
                }
                if approve && d.state != "blocked" {
                    Button("Block") { send("Blocked", "block") }.buttonStyle(.bordered).tint(.red)
                }
            }
        }
        if limit && d.hasFamily && d.bonusUntil > 0 {
            Button("End extra time") { bonus(0) }
        } else if limit && d.hasFamily && d.state == "approved" && d.pausedNow {
            HStack {
                Button("+30 min") { bonus(30) }.buttonStyle(.bordered)
                Button("+1 hour") { bonus(60) }.buttonStyle(.bordered)
            }
        }
    }

    // MARK: Settings

    @ViewBuilder private func settings(_ d: Device, _ s: Snap) -> some View {
        if d.state == "approved" && app.can("limits") {
            Section("Limits") {
                if d.canLimitSpeed { row("Speed limit", d.speed?.text ?? "None", .speed) }
                row("Daily data limit", limitText(d.dayCap, s.today), .day)
                row("Monthly data limit", limitText(d.monthCap, s.month), .month)
            }
            Section("Family") {
                if d.hasFamily { row("Family profile", d.profileName.isEmpty ? "None" : d.profileName, .profile) }
                row("Bedtime", d.schedule.map { "Off " + $0.text } ?? "None", .schedule)
                if d.hasFamily { row("Blocked sites", d.blocks.text(s.family["apps"]), .blocks) }
            }
        }
        if d.state == "approved", let on = d.timeline, app.can("sites") {
            Section {
                NavigationLink { UseTimeline(who: d.label, query: "mac=" + d.mac, target: ["mac": d.mac]) } label: {
                    Text("Timeline").subtitle(on ? "Which site or app, when, and how much" : "Off")
                }
            }
        }
        if app.can("internet", "devices") { networkSection(d, s) }
        if app.can("devices") { deviceSection(d, s) }
    }

    @ViewBuilder private func networkSection(_ d: Device, _ s: Snap) -> some View {
        Section("Network") {
            if d.online && !d.ip.isEmpty && app.can("internet") { LinkRow("Open its page", "The settings page of a printer, camera or storage box, also from away", icon: "globe") { DevicePagesView(mac: mac, label: d.label) } }
            if d.online && app.rights.owner { LinkRow("Find it", "Warmer or colder, while you walk with this phone", icon: "location.magnifyingglass") { FindView(mac: mac, label: d.label) } }
            if d.state == "approved" && d.canOnly && app.can("devices") {
                SwitchRow("Internet only", d.only ? "Kept away from your other devices" : "Off: it reaches your other devices", on: d.only) { on in
                    if on { app.askOnly(d, ui) } else { app.liftOnly(d, ui) }
                }
                if d.only && !s.onlyReady { TapRow("Not on the same WiFi yet", "Devices on this WiFi still reach it. Tap to fix it.") { app.onlyWifi(ui) } }
            }
            if d.state == "approved" && app.can("internet") { row("Internet through", d.vpnName.isEmpty ? "Normal connection" : "VPN: " + d.vpnName, .vpn) }
            if !d.ip.isEmpty && app.can("internet") {
                Button("Always give it \(d.ip)") {
                    app.act("Fixed address saved") { try await app.api.post("fixed_add", ["mac": d.mac, "ip": d.ip, "name": d.label]) }
                }
            }
            if app.can("devices") { Button("Wake up (Wake-on-LAN)") { send("Wake signal sent", "wake") } }
        }
    }

    static func until(_ t: Int) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE HH:mm")
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }

    private func deviceSection(_ d: Device, _ s: Snap) -> some View {
        Section {
            row("Name", d.label, .name)
            if d.canKind { row("Kind of device", DeviceTypes.of(d).text, .kind) }
            if let m = d.model { LabeledContent("Model", value: m) }
            if d.state == "approved", let on = d.presence {
                Toggle(isOn: Binding(get: { on }, set: { if $0 { presence = true } else { set("Alerts off", "presence", false) } })) {
                    Text("Home or away alerts").subtitle("They come if alerts are on in Router, Alerts")
                }
                if on && s.presenceAfter > 0 {
                    Picker(selection: Binding(get: { s.presenceAfter }, set: { m in app.act("Saved") { try await app.api.post("presence_set", ["minutes": m]) } })) {
                        ForEach([3, 5, 10, 15], id: \.self) { Text("\($0) min").tag($0) }
                    } label: { Text("Counts as away after").subtitle("For every device with these alerts. Pick more if a sleeping phone is reported as gone") }
                }
            }
            if d.canMove && !SameDeviceForm.choices(d, s.all).isEmpty {
                Button { edit = .same } label: { Text("It had another MAC before").subtitle("Take over the settings and data use of an old entry") }
            }
            Button("Forget this device", role: .destructive) { forget = true }
        } header: { Text("Device") } footer: {
            if d.privateMac { Text("This device made up its MAC address. If it changes it, Doorman sees a new device.\n\n" + SameDeviceForm.keep) }
        }
    }

    private func limitText(_ cap: DataCap?, _ used: Double?) -> String {
        guard let cap else { return used.map { formatBytes($0) + " used, no limit" } ?? "None" }
        return (used.map { formatBytes($0) + " of " } ?? "") + cap.text + (cap.pause ? ", then paused" : "")
    }

    private func row(_ title: String, _ value: String, _ e: Edit) -> some View {
        Button { edit = e } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text(value).foregroundStyle(Color.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.secondary.opacity(0.6))
            }
        }
    }

    @ViewBuilder private func form(_ e: Edit, _ d: Device, _ s: Snap) -> some View {
        switch e {
        case .same: SameDeviceForm(dev: d, all: s.all)
        case .kind:
            let g = DeviceTypes.of(d)
            ChoiceForm(title: "Kind of device", now: d.kind ?? "", footer: g.why.isEmpty ? "For its icon in lists and on the map." : "\(g.text). \(g.why).", load: { (_: Api) async throws -> [ChoiceForm.Choice] in
                [ChoiceForm.Choice(id: "", title: "Work it out")] + DeviceTypes.Kind.allCases.map { ChoiceForm.Choice(id: $0.rawValue, title: $0.title) }
            }, pick: { c in set("Saved", "kind", c.id.isEmpty ? NSNull() : c.id as Any) })
        case .name:
            NameForm(title: "Rename device", now: d.name) { n in
                app.act("Renamed") { try await app.api.post("rename", ["mac": mac, "name": n]) }
            }
        case .speed:
            SpeedLimitForm(who: d.label, now: d.speed) { l, on in
                set(l == nil ? "Speed limit removed" : on ? "Speed limit set" : "Speed limit is off", "speed", orNull(l))
                // The form has to close before the question can show.
                if on && s.offloading { Task { try? await Task.sleep(nanoseconds: 800_000_000); offload = true } }
            }
        case .day:
            DataLimitForm(who: d.label, daily: true, now: d.dayCap, used: s.today) { c in
                set(c == nil ? "Daily limit removed" : "Daily limit set", "day_limit", orNull(c?.json))
            }
        case .month:
            DataLimitForm(who: d.label, daily: false, now: d.monthCap, used: s.month) { c in
                set(c == nil ? "Limit removed" : "Limit set", "limit", orNull(c?.json))
            }
        case .schedule:
            ScheduleForm(who: d.label, now: d.schedule) { t in
                set(t == nil ? "Schedule removed" : "Schedule saved", "schedule", orNull(t?.json))
            }
        case .blocks:
            BlocksForm(who: d.label, now: d.blocks, apps: s.family["apps"]) { set("Saved", "blocks", $0.json) }
        case .profile:
            ChoiceForm(title: "Family profile", now: d.profile, footer: "Make profiles in Devices, Family. A device can be in one profile.", load: { api in
                let list = try await api.need("family", since: "4.1.0")["profiles"].array.map { ChoiceForm.Choice(id: $0["id"].string, title: $0["name"].string) }
                return list + [ChoiceForm.Choice(id: "", title: "None")]
            }, pick: { c in set("Saved", "profile", c.id.isEmpty ? NSNull() : c.id as Any) })
        case .vpn:
            ChoiceForm(title: "Internet through", now: d.vpn, footer: "Add VPN profiles under Router, VPN.", load: { api in
                let list = try await api.need("vpn", since: "3.6.0")["profiles"].array.map {
                    ChoiceForm.Choice(id: $0["id"].string, title: "VPN: " + $0["name"].string,
                                      detail: !$0["on"].bool ? "Off" : $0["connected"].bool ? "Connected" : "On, not connected right now")
                }
                return [ChoiceForm.Choice(id: "", title: "Normal connection")] + list
            }, pick: { c in
                set(c.id.isEmpty ? "\(d.label) uses the normal internet" : "\(d.label) uses the VPN", "vpn", c.id.isEmpty ? NSNull() : c.id as Any)
            })
        }
    }

    // MARK: Changes

    private func send(_ done: String, _ action: String) {
        app.act(done) { try await app.api.post(action, ["mac": mac]) }
    }
    private func set(_ done: String, _ key: String, _ value: Any) {
        app.act(done) { try await app.api.post("device_set", ["mac": mac, key: value]) }
    }
    private func bonus(_ minutes: Int) {
        app.act(minutes == 0 ? "Extra time ended" : "\(minutes == 60 ? "1 hour" : "\(minutes) minutes") more, then the pause returns") {
            try await app.api.post("bonus", ["mac": mac, "minutes": minutes])
        }
    }
}

/// One line of text to change.
struct NameForm: View {
    let title: String
    let save: (String) -> Void
    @State private var text: String

    init(title: String, now: String, save: @escaping (String) -> Void) {
        self.title = title; self.save = save
        _text = State(initialValue: now)
    }

    var body: some View {
        Form { TextField("Name", text: $text) }
            .formBar(title) { save(text.trimmingCharacters(in: .whitespaces)); return true }
    }
}
