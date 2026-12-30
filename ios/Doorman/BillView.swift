import SwiftUI

/// Router, Split the internet bill: who pays how much, by the data each person's
/// devices used (router: bill.uc).
struct BillView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var before = false
    @State private var data: J?
    @State private var devices: [Device] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Section { DotRow(.orange, "Not here", error) } }
            if let d = data {
                if d["available"].bool { content(d) } else {
                    Text("Data isn't counted yet").subtitle(d["small"].bool ? "This router has too little memory for it (small-router mode)." : "Tap the data tile on Home to install nlbwmon, which counts it.")
                }
            } else if error == nil { ProgressView() }
        }
        .page("Split the internet bill", ui)
        .task(id: "\(app.reload) \(before)") {
            do {
                let l = (try? await app.api.get("list")) ?? J(nil)
                let d = try await app.api.need("bill", before ? "back=1" : "", since: "4.12.0")
                devices = l["devices"].array.map { Device(j: $0) }
                data = d
                error = nil
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    @ViewBuilder private func content(_ d: J) -> some View {
        let may = app.can("system"), all = d["people"].array, sum = d["cents"].int
        if all.isEmpty {
            Section(footer: Text("For flatmates and big families: say who has which devices, and see what everyone's part of the internet bill is. One part can be the same for all, the rest goes by data.")) {
                if may { TapRow("Add the first person") { add() } } else { Text("Not set up yet").foregroundStyle(.secondary) }
            }
        } else {
            Section(footer: Text(dates(d))) {
                Picker("Month", selection: $before) { Text("This month").tag(false); Text("Last month").tag(true) }.pickerStyle(.segmented)
                ForEach(all.indices, id: \.self) { i in
                    if may { TapRow(title(all[i], d), part(all[i], all)) { person(i) } } else { Text(title(all[i], d)).subtitle(part(all[i], all)) }
                }
                if sum > 0 { ShareLink(item: report(d)) { Text("Share") } }
            }
            others(d, may)
            if may {
                Section("The bill") {
                    TapRow("Amount per month", sum > 0 ? money(sum, d) : "Not set yet") { amount(d) }
                    TapRow("Same for everyone", "\(d["same"].int)% in equal parts, \(100 - d["same"].int)% by data") { same() }
                    TapRow("Month starts on day", "\(d["day"].int)") { start(d) }
                    TapRow("Add person") { add() }
                }
            }
        }
    }

    @ViewBuilder private func others(_ d: J, _ may: Bool) -> some View {
        let list = Array(d["others"].array.prefix(12))
        if !list.isEmpty {
            Section(header: Text("Nobody's devices"), footer: Text("What they used counts for nobody." + (may ? " Tap one to give it to a person." : ""))) {
                ForEach(list.indices, id: \.self) { i in
                    if may { TapRow(list[i]["name"].string, formatBytes(list[i]["used"].double)) { give(list[i]) } }
                    else { Text(list[i]["name"].string).subtitle(formatBytes(list[i]["used"].double)) }
                }
            }
        }
    }

    // MARK: Texts

    private func money(_ cents: Int, _ d: J) -> String {
        let n = "\(cents / 100)." + String(format: "%02d", cents % 100), c = d["currency"].string
        return c.isEmpty ? n : c.count == 1 ? c + n : n + " " + c
    }
    private func title(_ p: J, _ d: J) -> String { p["name"].string + (d["cents"].int > 0 ? ": " + money(p["cents"].int, d) : "") }
    private func part(_ p: J, _ all: [J]) -> String {
        let sum = all.reduce(0.0) { $0 + $1["used"].double }, used = p["used"].double
        return [formatBytes(used), sum > 0 ? "\(Int(used * 100 / sum))%" : "", plural(p["macs"].array.count, "device")].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private func day(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)?.formatted(date: .abbreviated, time: .omitted) ?? s
    }
    private func dates(_ d: J) -> String {
        var t = day(d["from"].string) + " to " + day(d["to"].string) + (before ? "." : ", so far.")
        if let s = d["since"].text, s > d["from"].string { t += " Data is counted since \(day(s)) only, so this month isn't complete." }
        return t
    }
    private func report(_ d: J) -> String {
        let people = d["people"].array.map { $0["name"].string + ": " + money($0["cents"].int, d) + " (" + formatBytes($0["used"].double) + ")" }
        return "Internet, " + day(d["from"].string) + " to " + day(d["to"].string) + ": " + money(d["cents"].int, d) + "\n" + people.joined(separator: "\n")
            + "\n\(d["same"].int)% in equal parts, the rest by data." + (before ? "" : " The month isn't over yet.")
    }

    // MARK: Changes

    private func save(_ set: [String: Any], _ done: String = "Saved") {
        app.act(done) { try await app.api.post("bill_set", ["set": set]) }
    }
    /// Name and devices of everyone, to change and send back whole.
    private func people() -> [(name: String, macs: [String])] { (data?["people"].array ?? []).map { ($0["name"].string, $0["macs"].strings) } }
    private func save(_ l: [(name: String, macs: [String])], _ done: String = "Saved") {
        save(["people": l.map { p -> [String: Any] in ["name": p.name, "macs": p.macs] }], done)
    }

    private func amount(_ d: J) {
        let c = d["cents"].int, own = d["currency"].text ?? Locale.current.currencySymbol ?? ""
        ui.form("The internet bill", [Field("Amount per month", c > 0 ? "\(c / 100)." + String(format: "%02d", c % 100) : "", .decimal, needed: true), Field("Currency", own)]) { v in
            save(["amount": v[0].trimmed, "currency": v[1].trimmed])
        }
    }
    private func same() {
        let steps = [0, 25, 50, 75, 100]
        ui.choose("How much is the same for everyone?", [Option("Nothing", "All of it by data"), Option("25%"), Option("50%"), Option("75%"), Option("All of it", "Everyone pays the same")]) { i in save(["same": steps[i]]) }
    }
    private func start(_ d: J) {
        ui.form("On which day does a month start?", [Field("Day, 1 to 28", "\(d["day"].int)", .number, needed: true)]) { v in save(["day": v[0].trimmed]) }
    }
    private func add() {
        ui.form("Add person", [Field("Name", needed: true)], button: "Next") { v in
            pick(v[0].trimmed, []) { macs in save(people().map { (name: $0.name, macs: without($0.macs, macs)) } + [(name: v[0].trimmed, macs: macs)], "Added") }
        }
    }
    private func person(_ i: Int) {
        let all = people()
        guard i < all.count else { return }
        let p = all[i]
        ui.choose(p.name, [Option("Devices"), Option("Rename"), Option("Remove")]) { w in
            switch w {
            case 0:
                pick(p.name, p.macs) { macs in
                    save(all.indices.map { n in n == i ? (name: p.name, macs: macs) : (name: all[n].name, macs: without(all[n].macs, macs)) })
                }
            case 1:
                ui.form("Rename", [Field("Name", p.name, needed: true)]) { v in
                    save(all.indices.map { n in n == i ? (name: v[0].trimmed, macs: p.macs) : all[n] })
                }
            default:
                ui.ask("Remove \(p.name)?", "The bill is shared by the others then.", "Remove", danger: true) { save(all.indices.filter { $0 != i }.map { all[$0] }, "Removed") }
            }
        }
    }
    /// A device moves to the person it was given to last.
    private func without(_ have: [String], _ gone: [String]) -> [String] { have.filter { !gone.contains($0) } }

    private func pick(_ name: String, _ now: [String], _ done: @escaping ([String]) -> Void) {
        let list = devices.filter { $0.state == "approved" || now.contains($0.mac) }.sorted { a, b in
            let x = now.contains(a.mac), y = now.contains(b.mac)
            return x == y ? a.label.lowercased() < b.label.lowercased() : x
        }
        if list.isEmpty { app.show("No devices yet"); return }
        let all = people()
        let options = list.map { d -> Option in Option(d.label, all.first { $0.macs.contains(d.mac) && $0.name != name }.map { "Now with " + $0.name }) }
        ui.checks("Which devices are \(name)'s?", options, on: list.map { now.contains($0.mac) }) { v in
            done(zip(list, v).filter { $0.1 }.map { $0.0.mac })
        }
    }
    private func give(_ o: J) {
        let all = people(), mac = o["mac"].string
        ui.choose("Whose is \(o["name"].string)?", all.map { Option($0.name) }) { i in
            save(all.indices.map { n in n == i ? (name: all[n].name, macs: all[n].macs + [mac]) : all[n] })
        }
    }
}
