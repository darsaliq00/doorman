import SwiftUI

// Screen time: a child's daily internet time, app limits, filters and alerts,
// and the timeline of which site or app was used when. Doorman 4.5.0 on the router.

enum ScreenTime {
    /// 95 -> "1 h 35 min".
    static func text(_ m: Int) -> String {
        let h = m / 60, r = m % 60
        if h == 0 { return "\(r) min" }
        return r == 0 ? "\(h) h" : "\(h) h \(r) min"
    }

    /// "Internet 50 min of 3 h", and a line for each app.
    static func limits(_ p: J) -> String {
        func line(_ what: String, _ o: J, _ max: Int) -> String {
            what + ": " + (o["used"].exists ? text(o["used"].int) + " of " : "") + text(max)
        }
        var out: [String] = []
        let t = p["time"]
        if t["minutes"].int > 0 { out.append(line("Internet", p, t["minutes"].int)) }
        for a in t["apps"].array { out.append(line(a["title"].string, a, a["minutes"].int)) }
        return out.isEmpty ? "None" : out.joined(separator: "\n")
    }

    /// One child in the weekly report.
    static func week(_ c: J) -> String {
        let now = c["minutes"].int
        var out = [text(now) + " online"]
        if c["before"].exists {
            let d = now - c["before"].int
            out.append(d == 0 ? "same as the week before" : text(abs(d)) + (d > 0 ? " more" : " less") + " than the week before")
        }
        if c["busiest"].exists { out.append("busiest around " + Clock.show("\(c["busiest"].int):00")) }
        let apps = c["apps"].array.prefix(3).map { $0["name"].string + " " + text($0["minutes"].int) }
        if !apps.isEmpty { out.append(apps.joined(separator: ", ")) }
        return out.joined(separator: "; ")
    }
}

/// The part of a profile's page about time, filters and alerts.
struct ScreenTimeSection: View {
    @EnvironmentObject var app: AppState
    let profile: J
    let apps: J
    @State private var limits = false
    @State private var late = false

    private var id: String { profile["id"].string }
    private var name: String { profile["name"].string }
    private var time: J { profile["time"] }

    var body: some View {
        if time.exists {
            Section(header: Text("Screen time"), footer: Text("Times are estimates. Mobile data and VPN apps get around the limits and filters.")) {
                if app.can("sites") {
                    NavigationLink { UseTimeline(who: name, query: "id=" + id, target: ["id": id]) } label: {
                        Text("Timeline").subtitle(profile["timeline"].bool ? "Which site or app, when, and how much" : "Off")
                    }
                }
                Button { limits = true } label: { Text("Time limits").foregroundStyle(Color.primary).subtitle(ScreenTime.limits(profile)) }
                    .disabled(!app.can("limits"))
                    .sheet(isPresented: $limits) { NavigationStack { LimitsForm(now: time, apps: apps) { set("Saved", ["time": $0]) } } }
                filters.disabled(!app.can("limits"))
            }
        }
    }

    @ViewBuilder private var filters: some View {
        Toggle(isOn: Binding(get: { profile["safe"].bool }, set: { set($0 ? "Safe search is on" : "Safe search is off", ["safe": $0]) })) {
            Text("Safe search").subtitle("Google, Bing and YouTube leave out adult results")
        }
        Toggle(isOn: Binding(get: { profile["adult"].bool }, set: { set($0 ? "Adult sites are blocked" : "Adult sites aren't blocked", ["adult": $0]) })) {
            Text("Block adult sites").subtitle("Asks Cloudflare's family DNS (1.1.1.3) for the names. Ad blocking on the router doesn't work on these devices then")
        }
        Toggle(isOn: Binding(get: { time["watch"].bool }, set: { watch($0, time["from"].string, time["to"].string) })) {
            Text("Alerts for \(name)").subtitle("A new app, being online late, or a likely VPN. Adds \(name) to the weekly report")
        }
        if time["watch"].bool {
            Button { late = true } label: {
                HStack {
                    Text("Late hours").foregroundStyle(Color.primary)
                    Spacer()
                    Text(Clock.show(time["from"].string) + " to " + Clock.show(time["to"].string)).foregroundStyle(Color.secondary)
                }
            }
            .sheet(isPresented: $late) { NavigationStack { LateForm(from: time["from"].string, to: time["to"].string) { watch(true, $0, $1) } } }
        }
    }

    private func watch(_ on: Bool, _ from: String, _ to: String) {
        let value: [String: Any] = on ? ["on": true, "from": from, "to": to] : ["on": false]
        set(on ? "Alerts are on" : "Alerts are off", ["watch": value])
    }

    private func set(_ done: String, _ what: [String: Any]) {
        app.act(done) { try await app.api.post("family_set", ["id": id, "set": what]) }
    }
}

struct LateForm: View {
    let save: (String, String) -> Void
    @State private var from: Date
    @State private var to: Date

    init(from: String, to: String, save: @escaping (String, String) -> Void) {
        self.save = save
        _from = State(initialValue: Clock.date(from)); _to = State(initialValue: Clock.date(to))
    }

    var body: some View {
        Form {
            Section(footer: Text("You get an alert when a device is used for 5 minutes in this time, once a night.")) {
                DatePicker("From", selection: $from, displayedComponents: .hourAndMinute)
                DatePicker("Until", selection: $to, displayedComponents: .hourAndMinute)
            }
        }
        .formBar("Late hours") { save(Clock.hm(from), Clock.hm(to)); return true }
    }
}

/// Internet a day for all devices together, and for single apps and sites. 0 is no limit.
struct LimitsForm: View {
    struct Row: Identifiable { let id: String; let title: String }

    let save: ([String: Any]) -> Void
    @State private var total: Int
    @State private var minutes: [String: Int]
    @State private var rows: [Row]
    @State private var text = ""
    @State private var wrong = false

    init(now: J, apps: J, save: @escaping ([String: Any]) -> Void) {
        self.save = save
        var list = apps.dict.map { Row(id: $0.key, title: $0.value.string) }.sorted { $0.title < $1.title }
        var set: [String: Int] = [:]
        for a in now["apps"].array {
            let what = a["what"].string
            set[what] = a["minutes"].int
            if !list.contains(where: { $0.id == what }) { list.append(Row(id: what, title: a["title"].string)) }
        }
        _total = State(initialValue: now["minutes"].int)
        _minutes = State(initialValue: set)
        _rows = State(initialValue: list)
    }

    var body: some View {
        Form {
            Section(header: Text("Internet"), footer: Text("All devices together. Used up means paused until midnight.")) {
                TimeRow(title: "A day", minutes: $total)
            }
            Section(header: Text("Apps and sites"), footer: Text(wrong ? "That's not a site. Type a name like netflix.com."
                : "Used up means blocked until midnight. Extra time lifts all limits.").foregroundColor(wrong ? .red : .secondary)) {
                ForEach(rows) { r in
                    TimeRow(title: r.title, minutes: Binding(get: { minutes[r.id] ?? 0 }, set: { minutes[r.id] = $0 }))
                }
                HStack {
                    TextField("netflix.com", text: $text).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { _ = add() }
                    Button("Add") { _ = add() }.disabled(text.isEmpty)
                }
            }
            Section(footer: Text("Only minutes with real traffic count, so this is an estimate. Looking up names can stop for a second when you save.")) {}
        }
        .formBar("Time limits") {
            guard text.isEmpty || add() else { return false }
            let list: [[String: Any]] = minutes.filter { $0.value > 0 }.map { ["what": $0.key, "minutes": $0.value] }
            save(["minutes": total, "apps": list])
            return true
        }
    }

    private func add() -> Bool {
        guard let s = Blocks.site(text) else { wrong = true; return false }
        if !rows.contains(where: { $0.id == s }) { rows.append(Row(id: s, title: s)) }
        if (minutes[s] ?? 0) == 0 { minutes[s] = 60 }
        text = ""; wrong = false
        return true
    }
}

/// A time for a day, in steps of a quarter of an hour.
private struct TimeRow: View {
    let title: String
    @Binding var minutes: Int
    private static let steps = [0, 15, 30, 45, 60, 75, 90, 105, 120, 150, 180, 210, 240, 300, 360, 480, 600, 720]

    var body: some View {
        Picker(title, selection: $minutes) {
            // A time set in another app can lie between the steps.
            ForEach(Array(Set(Self.steps + [minutes])).sorted(), id: \.self) { m in
                Text(m == 0 ? "No limit" : ScreenTime.text(m)).tag(m)
            }
        }
    }
}

/// When a device, or all devices of a profile, used which site or app.
struct UseTimeline: View {
    @EnvironmentObject var app: AppState
    let who: String
    /// "mac=…" or "id=…", and the same for a change.
    let query: String
    let target: [String: Any]
    @State private var day = ""
    @State private var only = ""
    @State private var shown = 60
    @State private var ask = false
    @State private var off = false

    struct Snap { let line: J; let names: [String: String] }

    var body: some View {
        let q = query + (day.isEmpty ? "" : "&day=" + day)
        Loader(load: { (api: Api) async throws -> Snap in
            async let t = api.need("timeline", q, since: "4.5.0")
            async let l = api.get("list")
            var names: [String: String] = [:]
            for d in (try await l)["devices"].array.map(Device.init) { names[d.mac] = d.label }
            return Snap(line: try await t, names: names)
        }) { s in page(s) }
        .id(day)
        .navigationTitle("Timeline")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func page(_ s: Snap) -> some View {
        let t = s.line
        let all = t["items"].array
        let items = only.isEmpty ? all : all.filter { $0["site"].string == only }
        return List {
            if t["on"].bool || !t["days"].array.isEmpty {
                pickers(t, all)
                entries(items, s.names, today: t["day"].string == t["today"].string)
            }
            state(t)
        }
    }

    private func pickers(_ t: J, _ all: [J]) -> some View {
        let today = t["today"].string
        let days = [today] + t["days"].strings.filter { $0 != today }
        let sites = Array(Set(all.map { $0["site"].string })).sorted()
        return Section {
            Picker("Day", selection: Binding(get: { t["day"].string }, set: { only = ""; shown = 60; day = $0 })) {
                ForEach(days, id: \.self) { Text(label($0, today)).tag($0) }
            }
            Picker("Site or app", selection: $only) {
                Text("All").tag("")
                ForEach(sites, id: \.self) { Text($0).tag($0) }
            }
        }
    }

    private func entries(_ items: [J], _ names: [String: String], today: Bool) -> some View {
        let sum = items.reduce(0.0) { $0 + $1["down"].double + $1["up"].double }
        return Section(header: Text(items.isEmpty ? who : who + ", " + formatBytes(sum))) {
            if items.isEmpty {
                Text(today ? "Nothing yet. An entry appears about a minute after a site or app is used." : "Nothing on this day.").foregroundStyle(.secondary)
            }
            ForEach(Array(items.prefix(shown).enumerated()), id: \.offset) { _, i in entry(i, names) }
            if items.count > shown { Button("Show more") { shown += 60 } }
        }
    }

    private func entry(_ i: J, _ names: [String: String]) -> some View {
        let a = i["start"].int, b = i["end"].int, mac = i["mac"].string
        let when = Clock.time(a) + " to " + Clock.time(b) + ", " + ScreenTime.text((b - a) / 60)
        return HStack {
            Text(i["site"].string).subtitle(target["id"] == nil ? when : when + "\n" + (names[mac] ?? mac))
            Spacer()
            Text(formatBytes(i["down"].double + i["up"].double)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func state(_ t: J) -> some View {
        Section(footer: Text(t["on"].bool
            ? "Times are approximate. Apps also load things by themselves, so an entry doesn't prove that somebody was using the device. \"Other\" is traffic the router can't name, for example with private DNS or a VPN. Kept for 7 days, and gone after the router restarts."
            : "See which site or app \(who) used, when, and how much data. Off until you turn it on.")) {
            if t["small"].bool && !t["on"].bool {
                Text("This router has too little memory for it (small-router mode).").foregroundStyle(.secondary)
            } else if !t["all"].bool {
                Button("Turn on") { ask = true }
                    .alert("Turn on the timeline for \(who)?", isPresented: $ask) {
                        Button("Turn on") { set(true) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The router notes the name of each site or app, from when to when, and how much data. Not the pages, videos, searches or messages.\n\nOnly the owner sees it, and people the owner allows to. It stays on the router for 7 days and is gone after a restart.\n\nTell the person who uses the device. For another adult, ask first: in many places you have to.")
                    }
            }
            if t["on"].bool {
                Button("Turn off and delete", role: .destructive) { off = true }
                    .alert("Turn off the timeline?", isPresented: $off) {
                        Button("Turn off and delete", role: .destructive) { set(false) }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("The router stops noting when \(who) uses sites, and deletes what it has.") }
            }
        }
    }

    private func set(_ on: Bool) {
        var body = target
        body["on"] = on
        only = ""
        app.act(on ? "Timeline is on" : "Timeline is off") { [body] in try await app.api.post("timeline_set", body) }
    }

    private func label(_ day: String, _ today: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day), let t = f.date(from: today) else { return day }
        let n = Calendar.current.dateComponents([.day], from: d, to: t).day ?? 0
        return n == 0 ? "Today" : n == 1 ? "Yesterday" : d.formatted(.dateTime.weekday(.wide).day().month())
    }
}
