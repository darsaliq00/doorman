import SwiftUI

/// Devices, Family: a child's devices as one group, paused, scheduled and limited together.
struct FamilyView: View {
    @EnvironmentObject var app: AppState
    @State private var adding = false

    struct Snap {
        let family: J
        let devices: [Device]
        let offloading: Bool
        var profiles: [Profile] { family["profiles"].array.map(Profile.init) }
        func name(_ mac: String) -> String { devices.first { $0.mac == mac }?.label ?? mac }

        static func load(_ api: Api) async throws -> Snap {
            async let f = api.need("family", since: "4.1.0")
            async let l = api.get("list")
            let list = try await l
            return Snap(family: try await f, devices: list["devices"].array.map(Device.init), offloading: list["offloading"].bool)
        }
    }

    var body: some View {
        Loader(load: Snap.load) { s in
            List {
                requests(s)
                Section(footer: Text(s.profiles.isEmpty
                    ? "A profile groups one child's devices, so you can pause or schedule them together, block sites on them, and give extra time." : "")) {
                    ForEach(s.profiles) { p in
                        NavigationLink { ProfileView(id: p.id) } label: { ProfileRow(profile: p, names: p.macs.map(s.name)) }
                    }
                    if app.can("limits") { Button("Add profile") { adding = true } }
                }
                asking(s)
            }
            .sheet(isPresented: $adding) {
                NavigationStack {
                    MembersForm(title: "New profile", devices: s.devices, id: "", name: "", chosen: []) { name, macs in
                        app.act("\(name) added") { try await app.api.post("family_add", ["name": name, "macs": macs]) }
                    }
                }
            }
        }
        .navigationTitle("Family")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func requests(_ s: Snap) -> some View {
        let list = s.family["requests"].array
        if !list.isEmpty {
            Section("Asking for more time") {
                ForEach(list, id: \.["mac"].string) { r in
                    let mac = r["mac"].string
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(s.name(mac)) asks for \(r["minutes"].int == 60 ? "1 hour" : "\(r["minutes"].int) minutes") more")
                            .subtitle("Since " + Clock.time(r["time"].int))
                        if app.can("limits") {
                            HStack {
                                Button("Allow") { answer(mac, true) }.buttonStyle(.borderedProminent)
                                Button("No") { answer(mac, false) }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
        }
    }

    private func asking(_ s: Snap) -> some View {
        Section(footer: Text("Phones show the page by themselves when they join the WiFi. Most sites use https, which can't be replaced by this page: there the page just doesn't load. Opening neverssl.com always shows it.")) {
            Toggle(isOn: Binding(get: { s.family["ask"].bool }, set: { on in
                app.act(on ? "Children can ask for more time" : "Asking is off") { try await app.api.post("ask_set", ["on": on]) }
            })) {
                Text("Ask for more time").subtitle("A paused device that opens a web page sees a button to ask you. The request shows here.")
            }.disabled(!app.can("limits"))
        }
    }

    private func answer(_ mac: String, _ ok: Bool) {
        app.act(ok ? "Allowed" : "Refused") { try await app.api.post("ask_answer", ["mac": mac, "ok": ok]) }
    }
}

struct ProfileRow: View {
    let profile: Profile
    let names: [String]
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.2.fill").foregroundStyle(profile.pausedNow ? Color.orange : Color.green).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                Text(profile.stateText + " · " + profile.devicesText).font(.footnote).foregroundStyle(.secondary)
                if !names.isEmpty { Text(names.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

/// One profile, and everything that can be done with its devices together.
struct ProfileView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let id: String

    enum Edit: String, Identifiable { case schedule, speed, blocks, members; var id: String { rawValue } }
    @State private var edit: Edit?
    @State private var remove = false
    @State private var homework = false
    @State private var offload = false

    var body: some View {
        Loader(load: FamilyView.Snap.load) { s in
            if let p = s.profiles.first(where: { $0.id == id }) { page(p, s) } else {
                Text("This profile was removed.").foregroundStyle(.secondary)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func page(_ p: Profile, _ s: FamilyView.Snap) -> some View {
        List {
            Section {
                Text(p.stateText).font(.headline).foregroundStyle(p.pausedNow ? Color.orange : Color.green)
                    .subtitle(p.macs.isEmpty ? "No devices yet" : p.macs.map(s.name).joined(separator: ", "))
                if app.can("limits") { buttons(p) }
            }
            if p.canHomework {
                Section(footer: Text("Blocks games, videos and social media for a while. School sites stay on.")) {
                    Button { homework = true } label: {
                        HStack {
                            Text("Homework mode").foregroundStyle(Color.primary)
                            Spacer()
                            Text(p.homeworkUntil > 0 ? "Until " + Clock.time(p.homeworkUntil) : "Off").foregroundStyle(Color.secondary)
                        }
                    }
                    if p.homeworkUntil > 0 { Button("End homework mode") { set("Homework mode has ended", ["homework": ["minutes": 0]]) } }
                    SwitchRow("Allow YouTube during homework", "For lessons on YouTube", on: p.homeworkYoutube) { on in
                        set("Saved", ["homework": ["youtube": on]])
                    }
                }.disabled(!app.can("limits"))
            }
            Section("Together") {
                row("Bedtime", p.schedule.map { "Off " + $0.text } ?? "None", .schedule)
                if p.canLimitSpeed { row("Speed limit", p.speed.map { $0.text + ", shared by its devices" } ?? "None", .speed) }
                row("Blocked sites", p.blocks.text(s.family["apps"]), .blocks)
                row("Name and devices", p.devicesText, .members)
            }.disabled(!app.can("limits"))
            ScreenTimeSection(profile: p.j, apps: s.family["apps"])
            Section("Its devices") {
                ForEach(p.macs, id: \.self) { mac in
                    NavigationLink { DeviceDetail(mac: mac) } label: { Text(s.name(mac)) }
                }
            }
            if app.can("limits") {
                Section { Button("Remove profile", role: .destructive) { remove = true } }
            }
        }
        .navigationTitle(p.name)
        .sheet(item: $edit) { e in NavigationStack { form(e, p, s) } }
        .confirmationDialog("Homework for \(p.name)", isPresented: $homework, titleVisibility: .visible) {
            Button("1 hour") { study(60) }
            Button("2 hours") { study(120) }
            Button("3 hours") { study(180) }
            Button("Until midnight") {
                let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
                study(24 * 60 - (now.hour ?? 0) * 60 - (now.minute ?? 0))
            }
        }
        .confirmationDialog("Remove \(p.name)?", isPresented: $remove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                app.act("Removed") { try await app.api.post("family_del", ["id": id]) }
                dismiss()
            }
        } message: { Text("Its devices get their internet back, unless they are paused by themselves.") }
        .alert("Turn flow offloading off?", isPresented: $offload) {
            Button("Turn off") { app.act("Flow offloading is off") { try await app.api.change("offload_off", [:]) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This router uses flow offloading: running connections skip the firewall, so the speed limit won't hold them back.\n\nWithout it the router's processor does more work. On a fast line the top speed can drop for everyone.")
        }
    }

    @ViewBuilder private func buttons(_ p: Profile) -> some View {
        HStack {
            if p.paused {
                Button("Resume") { set("\(p.name) can use the internet", ["paused": false]) }.buttonStyle(.borderedProminent)
            } else {
                Button("Pause") { set("\(p.name) is paused", ["paused": true]) }.buttonStyle(.bordered)
            }
            if p.pausedNow {
                Button("+30 min") { bonus(30) }.buttonStyle(.bordered)
                Button("+1 hour") { bonus(60) }.buttonStyle(.bordered)
            } else if p.bonusUntil == 0 && !p.usedApps.isEmpty {
                Button("+30 min for all") { bonus(30) }.buttonStyle(.bordered)
            } else if p.bonusUntil > 0 {
                Button("End extra time") { bonus(0) }.buttonStyle(.bordered)
            }
        }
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

    @ViewBuilder private func form(_ e: Edit, _ p: Profile, _ s: FamilyView.Snap) -> some View {
        switch e {
        case .schedule:
            ScheduleForm(who: p.name, now: p.schedule) { t in
                set(t == nil ? "Schedule removed" : "Schedule saved", ["schedule": orNull(t?.json)])
            }
        case .speed:
            SpeedLimitForm(who: p.name, now: p.speed, shared: true) { l, on in
                set(l == nil ? "Speed limit removed" : on ? "Speed limit set" : "Speed limit is off", ["speed": orNull(l)])
                // The form has to close before the question can show.
                if on && s.offloading { Task { try? await Task.sleep(nanoseconds: 800_000_000); offload = true } }
            }
        case .blocks:
            BlocksForm(who: p.name, now: p.blocks, apps: s.family["apps"]) { set("Saved", ["blocks": $0.json]) }
        case .members:
            MembersForm(title: "Name and devices", devices: s.devices, id: p.id, name: p.name, chosen: Set(p.macs)) { name, macs in
                set("Saved", ["name": name, "macs": macs])
            }
        }
    }

    private func set(_ done: String, _ what: [String: Any]) {
        app.act(done) { try await app.api.post("family_set", ["id": id, "set": what]) }
    }
    private func study(_ minutes: Int) { set("Homework mode is on", ["homework": ["minutes": minutes]]) }
    private func bonus(_ minutes: Int) {
        app.act(minutes == 0 ? "Extra time ended" : "\(minutes == 60 ? "1 hour" : "\(minutes) minutes") more, then the pause returns") {
            try await app.api.post("bonus", ["id": id, "minutes": minutes])
        }
    }
}

/// A profile's name and which devices belong to it.
struct MembersForm: View {
    let title: String
    let devices: [Device]
    let id: String
    let save: (String, [String]) -> Void
    @State private var name: String
    @State private var chosen: Set<String>
    /// The order stays as it was when the form opened.
    private let first: Set<String>

    init(title: String, devices: [Device], id: String, name: String, chosen: Set<String>, save: @escaping (String, [String]) -> Void) {
        self.title = title; self.devices = devices; self.id = id; self.save = save; first = chosen
        _name = State(initialValue: name); _chosen = State(initialValue: chosen)
    }

    private func toggle(_ mac: String) {
        if chosen.remove(mac) == nil { chosen.insert(mac) }
    }

    private var list: [Device] {
        devices.filter { $0.state != "blocked" }.sorted { rank($0) < rank($1) }
    }
    /// Its own devices first, then the ones online.
    private func rank(_ d: Device) -> (Int, Int, String) {
        (first.contains(d.mac) ? 0 : 1, d.online ? 0 : 1, d.label.lowercased())
    }

    var body: some View {
        Form {
            Section("Name") { TextField("For example Sara", text: $name) }
            Section("Devices") {
                ForEach(list) { d in
                    Button { toggle(d.mac) } label: {
                        HStack {
                            Text(d.label).foregroundStyle(Color.primary)
                                .subtitle(!d.profile.isEmpty && d.profile != id ? "Now with " + d.profileName : d.online ? "Online" : "Offline")
                            Spacer()
                            Image(systemName: chosen.contains(d.mac) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(chosen.contains(d.mac) ? Color.accentColor : Color.secondary)
                        }
                    }
                    .accessibilityAddTraits(chosen.contains(d.mac) ? .isSelected : [])
                }
            }
        }
        .formBar(title, ok: !name.trimmingCharacters(in: .whitespaces).isEmpty) {
            save(name.trimmingCharacters(in: .whitespaces), devices.map(\.mac).filter(chosen.contains)); return true
        }
    }
}
