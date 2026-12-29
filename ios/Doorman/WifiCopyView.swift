import SwiftUI

/// The same WiFi on every router at home (router: wificopy.uc). The app reads
/// the names and passwords from the main router and hands them to the access
/// points picked here, again after every change. An access point that is
/// switched off gets them the next time the app opens the WiFi page.
@MainActor
enum WifiCopy {
    static let title = "Copy WiFi to access points"
    private static let store = "wifi_copy"
    private static var caughtUp: Set<String> = []

    private static var all: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: store) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: store) }
    }

    /// The routers that follow the WiFi of `main`. Ones that were removed from the app don't count.
    static func followers(_ app: AppState, _ main: String) -> [Router] {
        let ids = all[main] ?? []
        return app.routers.filter { ids.contains($0.id) && $0.id != main }
    }

    static func setFollowers(_ main: String, _ ids: Set<String>) {
        // One WiFi each: a router follows one main router, and a main router follows nobody.
        var a = all.mapValues { $0.filter { !ids.contains($0) } }
        for id in ids { a[id] = nil }
        a[main] = Array(ids)
        all = a
    }

    struct Result {
        let router: Router
        var error: String?
        var skipped: [String] = []
    }

    /// Hand the main router's WiFi to one access point and wait until it is up there.
    static func copy(_ profile: J, from: String, to r: Router, quiet: Bool = false) async -> Result {
        let api = Api(router: r, demo: false)
        let body: [String: Any] = ["networks": profile["networks"].v ?? [Any](), "people": profile["people"].v ?? NSNull(),
                                   "stamp": profile["stamp"].string, "from": from]
        do {
            let a = try await api.post("wifi_adopt", body, quiet: quiet)
            let skipped = a["skipped"].array.map { band($0["band"].string) + ": " + $0["why"].string }
            if a["checking"].bool {
                // The access point looks by itself whether its WiFi came back, for up to 45 seconds.
                for _ in 0..<25 {
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    let s = (try? await api.get("wifi"))?["copied"]["state"].string ?? ""
                    if s == "ok" { return Result(router: r, skipped: skipped) }
                    if s == "failed" { return Result(router: r, error: "its WiFi didn't come back, so it kept the old names and passwords", skipped: skipped) }
                }
                return Result(router: r, error: "it didn't say whether it worked: open this page again in a minute", skipped: skipped)
            }
            return Result(router: r, skipped: skipped)
        } catch {
            let why = error.localizedDescription
            return Result(router: r, error: why.contains("unknown action") ? "its Doorman is older than 4.8.0: update it first" : why)
        }
    }

    /// After a change of the WiFi on the router shown now: copy it to its access points, and say how it went.
    static func after(_ app: AppState, _ ui: Popups) async {
        guard !app.demo, let main = app.current else { return }
        let to = followers(app, main.id)
        if to.isEmpty { return }
        guard let p = try? await Api(router: main, demo: false).get("wifi_profile"), !p["error"].exists else { return }
        app.show("Copying the WiFi to " + to.map(\.name).joined(separator: ", ") + "…")
        var bad: [Result] = []
        for r in to {
            let x = await copy(p, from: main.name, to: r)
            if x.error != nil { bad.append(x) }
        }
        if bad.isEmpty { app.show("Copied to " + to.map(\.name).joined(separator: ", ")); return }
        let text = bad.map { $0.router.name + ": " + ($0.error ?? "") }.joined(separator: "\n\n") + "\n\nTry again in WiFi, \(title)."
        // A QR code may be open: that one comes first.
        if ui.sheet == nil { ui.info("Not copied everywhere", text) } else { app.show("Not copied everywhere: see WiFi, \(title)") }
    }

    /// Once per app start: access points that missed a change because they were off.
    static func catchUp(_ app: AppState, stamp: String) {
        guard !app.demo, !stamp.isEmpty, let main = app.current, caughtUp.insert(main.id).inserted else { return }
        let to = followers(app, main.id)
        if to.isEmpty { return }
        Task {
            var old: [Router] = []
            for r in to {
                guard let w = try? await Api(router: r, demo: false).get("wifi"), w.has("stamp") else { continue }
                // Never copied: it was off when it was picked. One that undid its last copy waits for a person.
                let c = w["copied"]
                if !c.exists || (c["stamp"].string != stamp && c["state"].string == "ok") { old.append(r) }
            }
            if old.isEmpty { return }
            guard let p = try? await Api(router: main, demo: false).get("wifi_profile"), !p["error"].exists else { return }
            var done: [String] = []
            for r in old {
                let x = await copy(p, from: main.name, to: r, quiet: true)
                if x.error == nil { done.append(r.name) }
            }
            if !done.isEmpty { app.show("The WiFi change is now on " + done.joined(separator: ", ") + " too") }
        }
    }

    nonisolated static func band(_ b: String) -> String { ["2g": "2.4 GHz", "5g": "5 GHz", "6g": "6 GHz"][b] ?? b }
}

/// WiFi, Copy WiFi to access points: which routers follow this one, and whether they are up to date.
struct WifiCopyView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var states: [String: Answer] = [:]

    /// What an access point says about its last copy, or why it can't be asked.
    struct Answer { let copied: J; let why: String? }

    var body: some View {
        Loader(load: { try await $0.need("wifi_profile", since: "4.8.0") }) { p in
            if let main = app.current { page(p, main) }
        }
        .page(WifiCopy.title, ui)
        .task(id: app.reload) { await look() }
    }

    private func look() async {
        guard !app.demo, let main = app.current else { return }
        for r in WifiCopy.followers(app, main.id) {
            do {
                let w = try await Api(router: r, demo: false).get("wifi")
                if w.has("stamp") { states[r.id] = Answer(copied: w["copied"], why: nil) }
                else { states[r.id] = Answer(copied: J(nil), why: w.has("copied") ? "You may not change the WiFi there" : "Needs Doorman 4.8.0 there: update that router") }
            } catch { states[r.id] = Answer(copied: J(nil), why: "Can't be reached now") }
        }
    }

    private func page(_ p: J, _ main: Router) -> some View {
        let others = app.routers.filter { $0.id != main.id }, on = WifiCopy.followers(app, main.id), people = p["people"].array.count
        return List {
            Section(footer: Text("Your access points get the same WiFi names and passwords as \(main.name), now and after every change you make here. Phones then move between them by themselves. Guest WiFi isn't copied.")) {
                ForEach(p["networks"].array.indices, id: \.self) { i in
                    let n = p["networks"].array[i]
                    Text(n["ssid"].string).subtitle(WifiCopy.band(n["band"].string))
                }
                if people > 0 { Text("Passwords per person").subtitle("\(people), copied too") }
            }
            if others.isEmpty {
                Section(footer: Text("Install Doorman on your access point and add it with its QR code. Then pick it here.")) {
                    LinkRow("Add a router") { AddRouterView(first: false) }
                }
            } else {
                Section(header: Text("Access points"), footer: Text("This phone does the copying. If an access point is off at the time, it gets the change the next time you open the WiFi page here.")) {
                    ForEach(others) { r in
                        let follows = on.contains { $0.id == r.id }
                        SwitchRow(r.name, follows ? text(r, p) : "Has its own WiFi names and passwords", on: follows) { want in
                            if want { ask(main, r, on) } else {
                                WifiCopy.setFollowers(main.id, Set(on.map(\.id)).subtracting([r.id]))
                                app.show("\(r.name) keeps its WiFi, but no longer follows changes")
                                app.reload += 1
                            }
                        }
                    }
                    if !on.isEmpty { TapRow("Copy now") { run(main, on) } }
                }
            }
        }
    }

    private func text(_ r: Router, _ p: J) -> String {
        guard let s = states[r.id] else { return "Checking…" }
        if let why = s.why { return why }
        let c = s.copied
        if !c.exists { return "Not copied yet" }
        if c["state"].string == "checking" { return "Its WiFi is restarting…" }
        if c["state"].string == "failed" { return "The last copy didn't work and was undone" }
        if c["changed"].bool { return "Someone changed the WiFi there since" }
        if c["stamp"].string != p["stamp"].string { return "Has older settings" }
        return "Up to date, copied " + Clock.ago(c["at"].int)
            + c["skipped"].array.map { "\nNot copied for \(WifiCopy.band($0["band"].string)): \($0["why"].string)" }.joined()
    }

    private func ask(_ main: Router, _ r: Router, _ on: [Router]) {
        ui.ask("Copy the WiFi to \(r.name)?", "\(r.name) gets the names and passwords of \(main.name), and its own are gone. Its WiFi restarts for a few seconds, and devices that only know its old WiFi have to join again. It undoes this by itself if its WiFi doesn't come back.\n\nDon't do this if \(r.name) gets its internet over WiFi from another router with a different name.", "Copy") {
            WifiCopy.setFollowers(main.id, Set(on.map(\.id) + [r.id]))
            run(main, [r])
        }
    }

    private func run(_ main: Router, _ to: [Router]) {
        app.show("Copying… (up to a minute)")
        app.act {
            let p = try await Api(router: main, demo: false).get("wifi_profile")
            var lines: [String] = [], failed = false
            for r in to {
                let x = await WifiCopy.copy(p, from: main.name, to: r)
                if let e = x.error { failed = true; lines.append(r.name + ": " + e) }
                else if !x.skipped.isEmpty { lines.append(r.name + ": " + x.skipped.joined(separator: "; ")) }
            }
            if lines.isEmpty { app.show("Copied") } else { ui.info(failed ? "Not copied everywhere" : "Copied, with a note", lines.joined(separator: "\n\n")) }
        }
    }
}
