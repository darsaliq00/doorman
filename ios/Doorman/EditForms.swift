import SwiftUI

// Forms for what a device and a family profile share: schedule, speed limit,
// blocked sites; and a device's data limits.

/// Cancel and Save in a form's bar. `save` returns false to stay open.
struct FormBar: ViewModifier {
    @Environment(\.dismiss) var dismiss
    let title: String
    var ok = true
    var button = "Save"
    let save: () -> Bool
    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(button) { if save() { dismiss() } }.disabled(!ok) }
            }
    }
}
extension View {
    func formBar(_ title: String, ok: Bool = true, button: String = "Save", save: @escaping () -> Bool) -> some View {
        modifier(FormBar(title: title, ok: ok, button: button, save: save))
    }
}

/// Two times of the day and the days they count.
struct ScheduleFields: View {
    let first: String
    let second: String
    @Binding var value: Schedule

    var body: some View {
        DatePicker(first, selection: time(\.from), displayedComponents: .hourAndMinute)
        DatePicker(second, selection: time(\.to), displayedComponents: .hourAndMinute)
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { n in day(n) }
        }.padding(.vertical, 4)
    }

    private func time(_ key: WritableKeyPath<Schedule, String>) -> Binding<Date> {
        Binding(get: { Clock.date(value[keyPath: key]) }, set: { value[keyPath: key] = Clock.hm($0) })
    }

    private func day(_ n: Int) -> some View {
        let on = value.days.contains(String(n))
        return Button { toggle(n) } label: {
            Text(String(Schedule.names[n - 1].prefix(2)))
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Schedule.names[n - 1])
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// At least one day stays on.
    private func toggle(_ n: Int) {
        let now = (1...7).filter { value.days.contains(String($0)) != ($0 == n) }
        if !now.isEmpty { value.days = now.map(String.init).joined() }
    }
}

/// Bedtime: no internet between two times.
struct ScheduleForm: View {
    let who: String
    let now: Schedule?
    let save: (Schedule?) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var value: Schedule

    init(who: String, now: Schedule?, save: @escaping (Schedule?) -> Void) {
        self.who = who; self.now = now; self.save = save
        _value = State(initialValue: now ?? Schedule(from: "23:00", to: "07:00"))
    }

    var body: some View {
        Form {
            Section(footer: Text("\(who) has no internet between these times.")) {
                ScheduleFields(first: "Internet off from", second: "Internet back at", value: $value)
            }
            if now != nil {
                Section { Button("Remove schedule", role: .destructive) { save(nil); dismiss() } }
            }
        }
        .formBar("Bedtime", ok: value.from != value.to) { save(value); return true }
    }
}

/// Internet speed limit for one device, or shared by a family profile.
struct SpeedLimitForm: View {
    enum When: String { case always, rest, hour, three, times }

    let who: String
    let now: SpeedCap?
    let shared: Bool
    /// Gets what the router expects (nil removes the limit), and if it's on.
    let save: ([String: Any]?, Bool) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var on: Bool
    @State private var down: String
    @State private var up: String
    @State private var when: When
    @State private var times: Schedule

    init(who: String, now: SpeedCap?, shared: Bool = false, save: @escaping ([String: Any]?, Bool) -> Void) {
        self.who = who; self.now = now; self.shared = shared; self.save = save
        _on = State(initialValue: now?.on ?? true)
        _down = State(initialValue: (now?.down ?? 0) > 0 ? SpeedCap.mbps(now!.down) : "")
        _up = State(initialValue: (now?.up ?? 0) > 0 ? SpeedCap.mbps(now!.up) : "")
        _when = State(initialValue: now?.schedule != nil ? .times : (now?.until ?? 0) > 0 ? .rest : .always)
        _times = State(initialValue: now?.schedule ?? Schedule(from: "20:00", to: "23:00"))
    }

    private var numbers: (down: Int, up: Int)? {
        guard let d = SpeedCap.kbit(down), let u = SpeedCap.kbit(up), d > 0 || u > 0 else { return nil }
        return (d, u)
    }

    var body: some View {
        Form {
            if now != nil { Section { Toggle("Limit on", isOn: $on) } }
            Section(header: Text("Speed"), footer: Text("Internet only: copying files between devices at home stays fast. Leave a field empty for no limit that way."
                + (shared ? " All devices of \(who) share it." : ""))) {
                HStack(spacing: 8) {
                    ForEach([1, 2, 5, 10], id: \.self) { n in
                        Button { down = String(n); up = String(n) } label: {
                            Text("\(n) Mbps").font(.footnote).lineLimit(1).fixedSize().frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
                field("Download in Mbps", $down)
                field("Upload in Mbps", $up)
            }
            Section("When") {
                Picker("When", selection: $when) {
                    Text("Always").tag(When.always)
                    if let u = now?.until, u > 0 { Text("Until " + Clock.time(u)).tag(When.rest) }
                    Text("For 1 hour").tag(When.hour)
                    Text("For 3 hours").tag(When.three)
                    Text("At set times").tag(When.times)
                }
                if when == .times { ScheduleFields(first: "Slow from", second: "Full speed from", value: $times) }
            }
            if now != nil {
                Section { Button("Remove limit", role: .destructive) { save(nil, false); dismiss() } }
            }
        }
        .formBar("Speed limit", ok: numbers != nil && (when != .times || times.from != times.to)) {
            guard let n = numbers else { return false }
            save(["down": n.down, "up": n.up, "on": on, "minutes": on ? minutes : 0,
                  "schedule": when == .times ? times.json as Any : NSNull()], on)
            return true
        }
    }

    private var minutes: Int {
        switch when {
        case .hour: return 60
        case .three: return 180
        case .rest:
            let left: Int = (now?.until ?? 0) - Int(Date().timeIntervalSince1970)
            return max(1, (left + 59) / 60)
        case .always, .times: return 0
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("No limit", text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 110)
        }
    }
}

/// How much data a device may use in a month or a day.
struct DataLimitForm: View {
    let who: String
    let daily: Bool
    let now: DataCap?
    let used: Double?
    let save: (DataCap?) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var amount: String
    @State private var pause: Bool

    init(who: String, daily: Bool, now: DataCap?, used: Double?, save: @escaping (DataCap?) -> Void) {
        self.who = who; self.daily = daily; self.now = now; self.used = used; self.save = save
        _amount = State(initialValue: now.map { daily ? String($0.mb) : DataCap.gb($0.mb) } ?? "")
        _pause = State(initialValue: now?.pause ?? false)
    }

    private var mb: Int? {
        guard let v = Double(amount.replacingOccurrences(of: ",", with: ".")), v.isFinite, v > 0, v < 1_000_000 else { return nil }
        // An amount that wasn't touched keeps its exact number of MB.
        if !daily, let now, amount == DataCap.gb(now.mb) { return now.mb }
        return max(1, Int(daily ? v : v * 1024))
    }

    var body: some View {
        Form {
            Section(footer: Text((used.map { "Used \(daily ? "today" : "this month"): \(formatBytes($0)). " } ?? "")
                + (daily ? "Starts again every midnight. 1024 MB is 1 GB." : "Counts from the start of each month."))) {
                HStack {
                    Text(daily ? "MB a day" : "GB a month")
                    Spacer()
                    TextField("No limit", text: $amount).keyboardType(daily ? .numberPad : .decimalPad)
                        .multilineTextAlignment(.trailing).frame(maxWidth: 110)
                }
            }
            Section(footer: Text("Alerts come at 80% and at 100%. The iPhone app doesn't show alerts yet; the Android app does.")) {
                Toggle(daily ? "Pause its internet until midnight" : "Pause its internet until the new month", isOn: $pause)
            }
            if now != nil {
                Section { Button("Remove limit", role: .destructive) { save(nil); dismiss() } }
            }
        }
        .formBar(daily ? "Daily data limit" : "Monthly data limit", ok: mb != nil) {
            guard let mb else { return false }
            save(DataCap(mb: mb, pause: pause)); return true
        }
    }
}

/// Apps and sites that can't be opened.
struct BlocksForm: View {
    let who: String
    /// The apps the router can block: id -> name.
    let apps: J
    let save: (Blocks) -> Void
    @State private var on: Set<String>
    @State private var sites: [String]
    @State private var text = ""
    @State private var wrong = false

    init(who: String, now: Blocks, apps: J, save: @escaping (Blocks) -> Void) {
        self.who = who; self.apps = apps; self.save = save
        _on = State(initialValue: Set(now.apps)); _sites = State(initialValue: now.sites)
    }

    private var list: [(id: String, name: String)] {
        apps.dict.map { (id: $0.key, name: $0.value.string) }.sorted { $0.name < $1.name }
    }

    var body: some View {
        Form {
            Section("Apps") {
                ForEach(list, id: \.id) { a in
                    Toggle(isOn: Binding(get: { on.contains(a.id) }, set: { turn(a.id, $0) })) {
                        Text(a.name).subtitle(a.id == "games" ? "Roblox, Fortnite, Steam, Minecraft, consoles and more" : nil)
                    }
                }
            }
            Section(header: Text("Sites"), footer: Text(wrong ? "That's not a site. Type a name like reddit.com." : "Everything under this name is blocked too.")
                .foregroundColor(wrong ? .red : .secondary)) {
                ForEach(sites, id: \.self) { Text($0) }.onDelete { sites.remove(atOffsets: $0) }
                HStack {
                    TextField("example.com", text: $text).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { _ = add() }
                    Button("Add") { _ = add() }.disabled(text.isEmpty)
                }
            }
            Section(footer: Text("It takes a few minutes until open apps notice. Mobile data, a VPN app or the browser's own secure DNS still get around it.")) {}
        }
        .formBar("Blocked sites") {
            // A site that was typed but not added yet counts too.
            guard text.isEmpty || add() else { return false }
            save(Blocks(apps: on.sorted(), sites: sites)); return true
        }
    }

    private func turn(_ id: String, _ want: Bool) {
        if want { on.insert(id) } else { on.remove(id) }
    }

    private func add() -> Bool {
        guard let s = Blocks.site(text) else { wrong = true; return false }
        if !sites.contains(s) { sites.append(s) }
        text = ""; wrong = false
        return true
    }
}

/// One of a few choices; saves as soon as one is tapped.
struct ChoiceForm: View {
    struct Choice: Identifiable { let id: String; let title: String; var detail: String? }
    let title: String
    let now: String
    let footer: String
    let load: (Api) async throws -> [Choice]
    let pick: (Choice) -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        Loader(load: load) { list in
            List {
                Section(footer: Text(footer)) {
                    ForEach(list) { c in
                        Button { pick(c); dismiss() } label: {
                            HStack {
                                Text(c.title).foregroundStyle(Color.primary).subtitle(c.detail)
                                Spacer()
                                if c.id == now { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}
