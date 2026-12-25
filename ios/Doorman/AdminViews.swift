import SwiftUI
import UniformTypeIdentifiers

// Router, This router: firmware, backups, people, and Doorman itself.

// MARK: - Automatic backup

/// The router's settings, saved on this phone every week (when the app is
/// opened) and before each firmware upgrade. The files hold WiFi passwords,
/// so they stay in the app until the user saves one somewhere else.
enum AutoBackup {
    private static let keep = 8
    private static let week: TimeInterval = 7 * 86400
    private static let retry: TimeInterval = 6 * 3600

    static func on(_ router: String) -> Bool { UserDefaults.standard.bool(forKey: "backup_" + router) }
    static func set(_ router: String, _ on: Bool) { UserDefaults.standard.set(on, forKey: "backup_" + router) }

    private static func dir(_ router: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("backups/" + router.filter { $0.isLetter || $0.isNumber }, isDirectory: true)
    }

    /// Newest first: the names start with the date.
    static func files(_ router: String) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir(router), includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasSuffix(".tar.gz") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()

    static func date(_ f: URL) -> Date? { stamp.date(from: String(f.lastPathComponent.prefix(19))) }
    static func name(_ f: URL) -> String { date(f)?.formatted(date: .abbreviated, time: .shortened) ?? f.lastPathComponent }
    static func why(_ f: URL) -> String {
        f.lastPathComponent.contains("_upgrade") ? "Before a firmware upgrade" : f.lastPathComponent.contains("_now") ? "Saved by hand" : "Weekly"
    }

    /// Take one now. Throws when the router can't.
    static func save(_ api: Api, _ router: String, why: String) async throws {
        let r = try await api.post("backup")
        guard let bytes = Data(base64Encoded: r["b64"].string, options: .ignoreUnknownCharacters), !bytes.isEmpty else { throw AppError("The router sent an empty backup") }
        var d = dir(router)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // The passwords in it stay on this phone, out of iCloud.
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        try bytes.write(to: d.appendingPathComponent(stamp.string(from: Date()) + "_" + why + ".tar.gz"), options: [.atomic, .completeFileProtection])
        for old in files(router).dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
    }

    /// When the app opens.
    static func ifDue(_ api: Api, _ router: String) async {
        guard on(router), !api.demo else { return }
        let now = Date(), tried = UserDefaults.standard.double(forKey: "backup_tried_" + router)
        if let last = files(router).first.flatMap(date), now.timeIntervalSince(last) < week { return }
        if now.timeIntervalSince1970 - tried < retry { return }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "backup_tried_" + router)
        try? await save(api, router, why: "weekly")
    }

    static func forget(_ router: String) {
        try? FileManager.default.removeItem(at: dir(router))
        for k in ["backup_", "backup_tried_"] { UserDefaults.standard.removeObject(forKey: k + router) }
    }
}

// MARK: - Firmware and backup

struct FirmwareView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var found: J?
    @State private var checking = false
    @State private var upgrading = false
    @State private var auto = false
    @State private var saved: [URL] = []
    @State private var picking = false

    private var router: String { app.current?.id ?? "" }

    var body: some View {
        List {
            firmware
            Section(header: Text("Backup"), footer: Text("A backup holds all router settings, WiFi passwords too. Automatic ones are taken when you open the app, and stay on this phone.")) {
                if app.canChange {
                    SwitchRow("Automatic backup", "Every week and before each firmware upgrade", on: auto) { on in setAuto(on) }
                    if !saved.isEmpty {
                        LinkRow("Restore a saved backup", "\(saved.count) on this phone, newest \(AutoBackup.name(saved[0]))") { BackupsView() }
                    }
                    SlowRow("Save settings to a file", "All router settings in one file") {
                        let r = try await app.api.post("backup")
                        guard let d = Data(base64Encoded: r["b64"].string, options: .ignoreUnknownCharacters) else { throw AppError("The router sent an empty backup") }
                        app.shareText(r["name"].text ?? "router-backup.tar.gz", d, ui)
                    }
                    TapRow("Restore settings from a file", "The router restarts afterwards") { picking = true }
                } else { Note("Only the owner or an admin can save and restore settings.") }
            }
        }
        .page("Firmware and backup", ui)
        .onAppear { auto = AutoBackup.on(router); saved = AutoBackup.files(router) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.gzip, .data]) { r in
            if case .success(let u) = r { restore(u) }
        }
    }

    private func setAuto(_ on: Bool) {
        AutoBackup.set(router, on)
        auto = on
        guard on && saved.isEmpty else { return }
        let api = app.api, id = router
        app.act("Automatic backup is on") {
            try await AutoBackup.save(api, id, why: "now")
            saved = AutoBackup.files(id)
        }
    }

    private func restore(_ u: URL) {
        let open = u.startAccessingSecurityScopedResource()
        defer { if open { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u), !d.isEmpty else { app.show("That file can't be read"); return }
        app.restore(d, ui, "Every router setting is replaced by the file's, then the router restarts.")
    }

    // MARK: Firmware

    @ViewBuilder private var firmware: some View {
        Section("Firmware") {
            if let f = found {
                if f["available"].bool { state(f) } else {
                    Text("Upgrade tool missing").subtitle("owut checks for new firmware and installs it.")
                    if app.canChange { SlowRow("Install owut") { try await app.api.post("install", ["package": "owut"]); await check() } }
                }
            }
            Button { Task { await check() } } label: {
                HStack {
                    Text(found == nil ? "Check for new firmware" : "Check again").subtitle(found == nil ? "Upgrades keep your settings and packages (owut)" : nil)
                    Spacer()
                    if checking { ProgressView() }
                }
            }.disabled(checking)
            SlowRow("Upgrade log") { let r = try await app.api.need("firmware_log"); ui.output("Upgrade log", r["log"].text ?? "No upgrade has run yet.") }
        }
    }

    @ViewBuilder private func state(_ f: J) -> some View {
        let outside = f["outside"].array
        let back = outside.filter { $0["reinstall"].bool }.map { $0["name"].string }
        let lost = outside.filter { !$0["reinstall"].bool }.map { $0["name"].string }
        let kept = f["kept"].strings
        DotRow(f["up_to_date"].bool ? .green : .orange, f["up_to_date"].bool ? "Up to date" : "Update available",
               "Installed \(f["current"].string)" + (f["latest"].text.map { ", latest \($0)" } ?? ""))
        if !kept.isEmpty {
            Text("Built into the new firmware").subtitle((f["kept_count"].int > 0 ? "\(f["kept_count"].int) packages you installed, such as " : "")
                + kept.prefix(20).joined(separator: ", ") + ". They come from OpenWrt, so they are kept.")
        }
        if !back.isEmpty { Text("Put back after the upgrade").subtitle(back.joined(separator: ", ") + ". Installed again from GitHub when the new firmware first starts.") }
        if !lost.isEmpty { Text("Not kept by the upgrade").subtitle(lost.joined(separator: ", ") + ". No known source: install these again yourself afterwards.") }
        if let b = f["blocked"].text { DotRow(.red, "The upgrade check found a problem", b) }
        if let l = f["last_reinstall"].text {
            Text("After the last upgrade").subtitle(l.split(separator: "\n").filter { $0.contains(": ") || $0.hasPrefix("==") }.suffix(8).joined(separator: "\n"))
        }
        if f["last_upgrade"]["state"].string == "failed" {
            DotRow(.red, "The last upgrade failed", "The router still runs its old firmware.\n" + f["last_upgrade"]["reason"].string)
        }
        if !f["up_to_date"].bool && app.canChange {
            Button { ask(back, lost) } label: { HStack { Text("Upgrade now").bold(); Spacer(); if upgrading { ProgressView() } } }.disabled(upgrading)
        }
    }

    private func check() async {
        checking = true
        do { found = try await app.api.need("firmware") } catch { app.show("Failed: " + error.localizedDescription) }
        checking = false
    }

    private func ask(_ back: [String], _ lost: [String]) {
        var text = "The router builds and installs the new version, keeping settings and packages, then restarts. This takes several minutes. Don't unplug it."
        if !back.isEmpty { text += "\n\nPut back automatically after the restart: \(back.joined(separator: ", "))." }
        if !lost.isEmpty { text += "\n\nNot kept: \(lost.joined(separator: ", "))." }
        ui.ask("Upgrade firmware?", text, "Upgrade") { Task { await prepare() } }
    }

    /// Save the settings first, and ask when that didn't work.
    private func prepare() async {
        guard AutoBackup.on(router) else { await upgrade(); return }
        app.show("Saving the settings first…")
        do {
            try await AutoBackup.save(app.api, router, why: "upgrade")
            saved = AutoBackup.files(router)
            await upgrade()
        } catch {
            ui.ask("Upgrade without a backup?", "The settings couldn't be saved on this phone: \(error.localizedDescription)", "Upgrade anyway", danger: true) { Task { await upgrade() } }
        }
    }

    /// Starts the upgrade and stays with it, so one that fails doesn't look like one that is still going.
    private func upgrade() async {
        upgrading = true
        defer { upgrading = false }
        do { try await app.api.post("firmware_upgrade") } catch { app.show("Failed: " + error.localizedDescription); return }
        app.show("Upgrade started. The new firmware is being built, this takes several minutes.")
        let api = app.api
        for _ in 0..<540 {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let j = try? await api.get("firmware_log") else { continue }
            switch j["state"].string {
            case "running": continue
            case "failed": ui.info("The upgrade failed", "The router still runs its old firmware.\n\n" + j["reason"].string)
            case "unchanged": app.show("No newer firmware was found, nothing was changed.")
            case "installing": ui.info("Installing the new firmware", "The router restarts by itself. Don't unplug it.")
            default: break
            }
            return
        }
    }
}

extension AppState {
    func restore(_ d: Data, _ ui: Popups, _ text: String) {
        ui.ask("Restore these settings?", text + " Changes made since then are lost.", "Restore", danger: true) {
            self.act("Restoring, the router restarts") { try await self.api.post("restore", ["b64": d.base64EncodedString()]) }
        }
    }
}

/// The backups kept in the app.
struct BackupsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var files: [URL] = []

    var body: some View {
        List {
            if files.isEmpty { Note("No saved backups.") }
            ForEach(files, id: \.self) { f in
                Section(header: Text(AutoBackup.name(f)), footer: Text(AutoBackup.why(f))) {
                    TapRow("Restore settings", "The router restarts afterwards") {
                        if let d = try? Data(contentsOf: f) { app.restore(d, ui, "Every router setting is replaced by this backup's, then the router restarts.") }
                    }
                    TapRow("Save to a file", "It contains your WiFi passwords") {
                        Lock.shared.verify("Save the backup") {
                            if let d = try? Data(contentsOf: f) { app.shareText("router-backup-\(f.lastPathComponent.prefix(10)).tar.gz", d, ui) }
                        }
                    }
                    TapRow("Delete", danger: true) {
                        ui.ask("Delete this backup?", "It is removed from this phone.", "Delete", danger: true) { try? FileManager.default.removeItem(at: f); load() }
                    }
                }
            }
        }
        .page("Saved backups", ui)
        .onAppear { load() }
    }
    private func load() { files = AutoBackup.files(app.current?.id ?? "") }
}

// MARK: - People

struct PeopleView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("users")["users"].array }) { users in
            List {
                Section(footer: Text("Everyone also needs a way to reach the router over Tailscale: invite them to your tailnet, or share just the router with them from the Tailscale admin page (Share node).")) {
                    ForEach(users.indices, id: \.self) { i in row(users[i]) }
                }
                TapRow("Invite someone") { invite() }
            }
        }
        .page("People", ui)
    }

    @ViewBuilder private func row(_ u: J) -> some View {
        let id = u["id"].string, name = u["name"].string
        HStack {
            Text(id == "owner" ? "You (owner)" : name).subtitle(PeopleView.role(u["role"].string))
            Spacer()
            if id != "owner" {
                Button("Remove", role: .destructive) {
                    ui.ask("Remove \(name)?", "Their Doorman app stops working with this router at once.", "Remove", danger: true) {
                        app.act("Removed") { try await app.api.post("user_del", ["id": id]) }
                    }
                }.buttonStyle(.bordered)
            }
        }
    }

    static func role(_ r: String) -> String {
        switch r {
        case "owner": return "Everything, including people"
        case "admin": return "Admin: everything except managing people"
        default: return "Viewer: can look, can't change anything"
        }
    }

    private func invite() {
        ui.choose("Invite as", [Option("Viewer", "Can look, can't change anything"), Option("Admin", "Can change settings")]) { pick in
            ui.form("Their name", [Field("Name", needed: true)], button: "Invite") { v in
                Task {
                    do {
                        let r = try await app.api.post("user_add", ["name": v[0], "role": pick == 1 ? "admin" : "viewer"])
                        ui.open { QRView(title: "Invite " + r["name"].string, payload: r["pair_url"].string,
                                         note: "In their Doorman app: Routers, Add a router, Scan the router's QR code.\nThis code is their own key to your router: only show it to them.") }
                    } catch { app.show("Failed: " + error.localizedDescription) }
                    app.reload += 1
                }
            }
        }
    }
}

// MARK: - Doorman on the router

/// Doorman's web app on the router (package doorman-web), at http://doorman.lan.
struct OnRouterView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openURL) var openURL
    @StateObject private var ui = Popups()
    @State private var picking = false
    static let web = "http://doorman.lan"
    private let how = "Open doorman.lan on any computer or phone at home and sign in with the router password, or with a Doorman key for people you invited."

    var body: some View {
        List {
            Section(header: Text("Doorman in the browser"), footer: Text(how + " It works only at home, on the router's own network.")) {
                SlowRow("Doorman web", "Install it on the router, or open it") { try await browser() }
            }
            if app.isOwner {
                Section {
                    TapRow("Install router package from file", "Update Doorman on the router by hand with a .apk or .ipk") { picking = true }
                }
                Section {
                    LinkRow("Remove Doorman from this router", "Every device gets normal internet again") { RemoveView() }
                }
            }
        }
        .page("Doorman on the router", ui)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { r in
            if case .success(let u) = r { upload(u) }
        }
    }

    private func browser() async throws {
        let p = try await app.api.get("pkg_info", "name=doorman-web")
        if let e = p["error"].text {
            // Doorman 4.0.0 and older don't know the package.
            throw AppError(e == "no such package" || e == "unknown action" ? "Update Doorman on the router to 4.0.1 or newer first" : e)
        }
        if p["installed"].bool {
            ui.ask("Doorman in the browser", how, "Open it here") { openURL(URL(string: OnRouterView.web)!) }
        } else if !app.canChange {
            ui.info("Doorman in the browser", "It isn't on this router yet. The owner or an admin can install it.")
        } else {
            ui.ask("Install Doorman web?", "Puts Doorman's web app on the router, from its GitHub releases.\n\n" + how, "Install") {
                PkgQueue.shared.run(app, "pkg_install", ["doorman-web"], done: "Installed: open doorman.lan")
            }
        }
    }

    private func upload(_ u: URL) {
        let open = u.startAccessingSecurityScopedResource()
        defer { if open { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u), !d.isEmpty, d.count <= 3_000_000 else { app.show("That file can't be used (empty or over 3 MB)"); return }
        let name = u.lastPathComponent
        ui.ask("Install \(name) on the router?", "Use this to update Doorman by hand with a package from github.com/darsaliq00/doorman/releases: doorman-X.Y.Z-r1.apk for OpenWrt 25 and newer, doorman_X.Y.Z-r1_all.ipk for older versions.", "Install") {
            PkgQueue.shared.run(app, "pkg_upload", [name], extra: ["data": d.base64EncodedString()], done: "Router updated")
        }
    }
}

/// Uninstall Doorman from the router: only after saying that you understand.
struct RemoveView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var understand = false
    @State private var purge = false

    var body: some View {
        List {
            Section("Doorman will be removed from this router") {
                Text("New devices are no longer held for approval, and blocked or paused devices get internet again.")
                Text("Schedules, data limits, game mode, router alerts and the activity log stop.")
                Text("This app can't reach the router any more. It's taken out of the app, with the settings backups saved in it.")
                Note("Your WiFi, network settings, installed packages and Tailscale stay as they are. You can install Doorman again later.")
            }
            Section {
                Toggle("I understand Doorman will be removed from this router", isOn: $understand)
                Toggle("Also delete its device list, names, settings and activity log (otherwise they're kept for a reinstall)", isOn: $purge)
            }
            TapRow("Remove Doorman", danger: true) {
                ui.ask("Remove Doorman?", "From \(app.current?.name ?? "this router")" + (purge ? ", with its device list, settings and activity log." : "."), "Remove", danger: true) { remove() }
            }.disabled(!understand)
        }
        .page("Remove Doorman", ui)
    }

    private func remove() {
        let id = app.current?.id, purge = purge
        app.act("Doorman is being removed from the router") {
            try await app.api.post("uninstall", ["confirm": "remove doorman", "purge": purge])
            if let id { AutoBackup.forget(id); app.remove(id) }
        }
    }
}

// MARK: - Updates

/// Doorman's newest release on GitHub, next to what this phone and the router have.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    @Published private(set) var latest: String?
    @Published private(set) var notes = ""
    @Published private(set) var router: String?
    @Published private(set) var routerBehind = false
    @Published var hidden = false

    static var mine: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    func check(_ app: AppState) async throws {
        if app.demo { latest = "4.3.1"; router = "4.3.1"; return }
        let v = try? await app.api.get("agent_version")
        router = v?["installed"].text
        routerBehind = v?["update"].bool ?? false
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/darsaliq00/doorman/releases/latest")!, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (d, _) = try await URLSession.shared.data(for: req)
        let j = J(data: d)
        guard let tag = j["tag_name"].text else { throw AppError("GitHub gave no answer. Try again later.") }
        latest = tag.replacingOccurrences(of: "v", with: "")
        notes = j["body"].string.replacingOccurrences(of: "[#*`]", with: "", options: .regularExpression).trimmed
    }

    func updateRouter(_ app: AppState, _ ui: Popups) {
        ui.ask("Update the router?", "The router downloads Doorman \(latest ?? "") from GitHub and installs it. The app may lose the router for a few seconds while it restarts its service.", "Update") {
            PkgQueue.shared.run(app, "pkg_update", ["doorman"], done: "Router updated") { Task { try? await self.check(app) } }
        }
    }
}

struct UpdatesView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var updates = Updates.shared
    @StateObject private var ui = Popups()
    @State private var error = ""
    @State private var busy = true

    var body: some View {
        List {
            Section {
                if busy { HStack { Text("Checking for updates…"); Spacer(); ProgressView() } }
                if !error.isEmpty { DotRow(.orange, "Couldn't check", error) }
                if let l = updates.latest { LabeledContent("Newest Doorman", value: l) }
                if let r = updates.router { LabeledContent("On the router", value: r) }
                LabeledContent("This iPhone app", value: Updates.mine)
            }
            if updates.routerBehind && app.canChange { TapRow("Update the router") { updates.updateRouter(app, ui) } }
            Section(footer: Text("The iPhone app has its own version number. It can't update itself: install a newer file the same way you installed this one.")) {
                if !updates.notes.isEmpty { TapRow("What's new") { ui.output("What's new", updates.notes) } }
                Link("Releases on GitHub", destination: URL(string: "https://github.com/darsaliq00/doorman/releases")!)
            }
        }
        .page("Check for updates", ui)
        .task {
            do { try await updates.check(app); error = "" } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
