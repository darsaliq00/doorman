import SwiftUI

// The Store tab: software for the router, laid out like an app store.

/// Store pages loaded in the last 30 minutes. Installing or removing
/// something, or pulling down, clears them.
@MainActor
enum StoreCache {
    private static var pages: [String: (Date, J)] = [:]

    static func get(_ api: Api, _ action: String, _ query: String = "") async throws -> J {
        let key = "\(api.router?.id ?? "")|\(action)|\(query)"
        if let (t, d) = pages[key], Date().timeIntervalSince(t) < 1800 { return d }
        let d = try await api.need(action, query)
        pages[key] = (Date(), d)
        return d
    }
    static func clear() { pages = [:] }
}

extension String {
    /// Safe inside an address, after "name=".
    var inQuery: String { addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
}

struct StoreView: View {
    enum Part: String, CaseIterable { case home = "Discover", installed = "Installed", updates = "Updates" }
    @EnvironmentObject var app: AppState
    @State private var part = Part.home
    @State private var query = ""
    @State private var search: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
            switch part {
            case .home: StoreHome()
            case .installed: PackagesView(action: "pkg_installed", query: "", field: "packages")
            case .updates: StoreUpdates()
            }
        }
        .navigationTitle("Store")
        .searchable(text: $query, prompt: "Search packages")
        .onSubmit(of: .search) {
            let q = query.trimmed
            if q.count < 2 { app.show("Type at least 2 letters") } else { search = q }
        }
        .navigationDestination(isPresented: Binding(get: { search != nil }, set: { if !$0 { search = nil } })) {
            PackagesView(action: "pkg_search", query: "q=\((search ?? "").inQuery)&n=100", field: "results").navigationTitle("Results for \"\(search ?? "")\"")
        }
    }
}

extension View {
    /// Pulling down loads from the router again, not from the cache.
    func storeRefresh(_ app: AppState) -> some View {
        refreshable {
            StoreCache.clear()
            app.reload += 1
        }
    }
}

struct StoreHome: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        Loader(load: { try await StoreCache.get($0, "pkg_home") }) { d in
            List {
                storage(d["storage"])
                if d["updates_allowed"].bool || !d["updates_allowed"].exists { strip("Updates for you", Array(d["updates"].array.prefix(12))) }
                strip("Top picks", d["top"].array)
                let cats = d["categories"].array
                if !cats.isEmpty {
                    Section("Categories") {
                        ForEach(cats.indices, id: \.self) { i in
                            let c = cats[i]
                            NavigationLink {
                                PackagesView(action: "pkg_category", query: "id=\(c["id"].string.inQuery)&n=300", field: "packages").navigationTitle(c["title"].string)
                            } label: {
                                HStack { Text(c["icon"].string); Text(c["title"].string); Spacer(); Text(c["count"].int.formatted()).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                let groups = d["groups"].array
                ForEach(groups.indices, id: \.self) { i in strip(groups[i]["title"].string, groups[i]["packages"].array) }
                Section(footer: Text("\(d["total"].int.formatted()) packages from OpenWrt's repositories · \(d["manager"].string)")) {
                    if app.can("software") {
                        TapRow("Refresh package list") {
                            StoreCache.clear()
                            PkgQueue.shared.run(app, "pkg_refresh", ["catalogue"], done: "Package list refreshed")
                        }
                    }
                }
            }.storeRefresh(app)
        }
    }

    @ViewBuilder private func storage(_ s: J) -> some View {
        let total = s["total_kb"].double, free = s["free_kb"].double
        if total > 0 {
            Section { Meter(name: "Router storage", value: "\(formatBytes(free * 1024)) free of \(formatBytes(total * 1024))", part: s["used_kb"].double / total) }
        }
    }

    /// A row of packages that scrolls sideways.
    @ViewBuilder private func strip(_ title: String, _ list: [J]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(list.indices, id: \.self) { i in StoreTile(p: list[i]) }
                    }.padding(.vertical, 4)
                }
            }
        }
    }
}

private struct StoreTile: View {
    let p: J
    @State private var open = false
    private var state: String {
        p["update"].exists ? "Update" : p["installed"].bool ? "Installed" : p["size"].double > 0 ? formatBytes(p["size"].double) : ""
    }
    var body: some View {
        // Not a NavigationLink: in a list's row every one of them would open.
        Button { open = true } label: {
            VStack(spacing: 4) {
                PkgIcon(name: p["name"].string, size: 60)
                Text(p["name"].string).font(.caption).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(Color.primary)
                Text(state).font(.caption2).foregroundStyle(.secondary)
            }.frame(width: 88)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) { NavigationStack { PackageView(name: p["name"].string, sheet: true) } }
    }
}

/// A coloured square with the package's first letter.
struct PkgIcon: View {
    let name: String
    let size: CGFloat
    private static let colors: [Color] = [.blue, .green, .orange, .purple, .teal, .pink, .brown, .indigo]

    var body: some View {
        var n = name
        for p in ["luci-app-", "luci-proto-", "luci-theme-", "luci-", "kmod-"] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)); break }
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffffff }
        return Text(n.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(PkgIcon.colors[sum % PkgIcon.colors.count], in: RoundedRectangle(cornerRadius: size / 4))
    }
}

/// A list of packages: installed ones, a category or search results.
struct PackagesView: View {
    let action: String
    let query: String
    let field: String
    @EnvironmentObject var app: AppState

    var body: some View {
        Loader(load: { try await StoreCache.get($0, action, query) }) { d in
            let list = d[field].array
            List {
                if list.isEmpty { Text("Nothing found").subtitle(field == "results" ? "Try another word, or browse the categories." : nil) }
                ForEach(list.indices, id: \.self) { i in PackageRow(p: list[i]) }
            }.storeRefresh(app)
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PackageRow: View {
    let p: J
    @ObservedObject private var queue = PkgQueue.shared

    private var details: String {
        [p["version"].text, p["size"].double > 0 ? formatBytes(p["size"].double) : nil, p["protected"].bool ? "core" : nil,
         p["third_party"].exists ? "third-party" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let name = p["name"].string
        NavigationLink { PackageView(name: name) } label: {
            HStack(spacing: 12) {
                PkgIcon(name: name, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).bold()
                    if let d = p["description"].text { Text(d).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                    if !details.isEmpty { Text(details).font(.caption2).foregroundStyle(.secondary) }
                    if queue.busy, let i = queue.item(name) {
                        Text(PkgQueue.text(i)).font(.caption).foregroundStyle(Color.accentColor)
                        if let part = PkgQueue.part(i) { ProgressView(value: part) }
                    }
                }
                Spacer()
                if p["update"].exists { Text("Update").font(.caption.bold()).foregroundStyle(Color.accentColor) }
                else if p["installed"].bool { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }
        }
    }
}

struct StoreUpdates: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await StoreCache.get($0, "pkg_updates") }) { d in
            let list = d["updates"].array
            let allowed = d["allowed"].bool || !d["allowed"].exists
            // Everything except the core system can be updated in one go.
            let safe = list.filter { !$0["core"].bool && !$0["protected"].bool }.map { $0["name"].string }
            List {
                if !allowed { off } else if list.isEmpty { Text("Everything is up to date").subtitle("No package updates right now.") }
                else {
                    Section(footer: Text("Core system packages (kernel, firmware, base files) are left out of \"Update all\": for those use Router, Firmware and backup. A full upgrade is safer than mixing versions.")) {
                        if app.can("software") && !safe.isEmpty {
                            TapRow("Update all (\(safe.count))") {
                                ui.ask("Update \(safe.count) packages?", safe.joined(separator: ", "), "Update all") {
                                    StoreCache.clear()
                                    PkgQueue.shared.run(app, "pkg_update", safe, done: "Packages updated") { StoreCache.clear() }
                                }
                            }
                        }
                    }
                }
                if !list.isEmpty {
                    Section("Updates · \(list.count)") {
                        ForEach(list.indices, id: \.self) { i in
                            let u = list[i]
                            NavigationLink { PackageView(name: u["name"].string) } label: {
                                Text(u["name"].string).subtitle("\(u["from"].string) to \(u["to"].string)" + (u["core"].bool ? " · core system: prefer a firmware upgrade" : ""))
                            }
                        }
                    }
                }
            }.storeRefresh(app)
        }
        .popups(ui)
    }

    @ViewBuilder private var off: some View {
        Section {
            Text("Package updates are off").subtitle("Updating packages one by one can leave a mix of versions that breaks the router (it happened on some routers). OpenWrt recommends a firmware upgrade instead: Router, Firmware and backup. Installing and removing packages still works.")
            if app.can("doorman") {
                SwitchRow("Allow package updates (advanced)", "Only if you know you need a newer package", on: false) { on in
                    if !on { return }
                    ui.ask("Allow package updates?", "Mixing package versions can break the router so that it needs a reset. A firmware upgrade is the safe way to get updates. Turn this on anyway?", "Allow", danger: true) {
                        StoreCache.clear()
                        app.act("Package updates allowed") { try await app.api.post("pkg_updates_set", ["on": true]) }
                    }
                }
            }
        }
    }
}

/// One package: what it is, and install, update or remove it.
struct PackageView: View {
    let name: String
    var sheet = false
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @ObservedObject private var queue = PkgQueue.shared
    @StateObject private var ui = Popups()
    private static let thirdParty = "Third-party: this comes from its author's GitHub releases, not from OpenWrt, and isn't signed by OpenWrt. Install it only if you trust the author."

    var body: some View {
        Loader(load: { try await $0.need("pkg_info", "name=" + name.inQuery) }) { p in
            List {
                Section {
                    HStack(spacing: 14) {
                        PkgIcon(name: name, size: 56)
                        Text(p["version"].string).subtitle("\(formatBytes(p["size"].double)) · \(p["license"].text ?? "licence not stated")")
                    }
                    Text(p["description"].text ?? "No description.").textSelection(.enabled)
                    if let u = p["url"].text, u.hasPrefix("http"), let link = URL(string: u) { Link("Website", destination: link) }
                }
                Section(footer: Text(p["third_party"].exists ? PackageView.thirdParty : "")) {
                    if p["installed"].bool { LabeledContent("Installed", value: p["installed_version"].string) }
                    if p["update"].exists { LabeledContent("Update to", value: p["update"]["to"].string) }
                    let needs = p["depends"].strings.joined(separator: " ").trimmed
                    if !needs.isEmpty { Text("Needs").subtitle(needs) }
                    if p["storage"].exists { LabeledContent("Router storage", value: free(p)) }
                    if p["protected"].bool { Note("Core package: it can't be removed from the app.") }
                }
                if queue.busy, let i = queue.item(name) {
                    Section { Text(PkgQueue.text(i)); if let part = PkgQueue.part(i) { ProgressView(value: part) } }
                } else if app.can("software") { buttons(p) }
                if queue.busy && queue.items.count > 1 && app.can("software") {
                    TapRow("Cancel the rest", "The package being worked on now finishes; the ones still waiting are skipped.") {
                        app.act("The rest is cancelled") { try await app.api.post("pkg_cancel") }
                    }
                }
                if let i = queue.item(name), i["state"].string == "failed" {
                    SlowRow("Why it didn't work", "What the router said") {
                        let j = try await app.api.get("pkg_job")
                        ui.output(name, String((j["output"].text ?? "No output.").suffix(6000)))
                    }
                }
            }
        }
        .page(name, ui)
        .toolbar { ToolbarItem(placement: .cancellationAction) { if sheet { Button("Close") { dismiss() } } } }
    }

    private func free(_ p: J) -> String { "\(formatBytes(p["storage"]["free_kb"].double * 1024)) free of \(formatBytes(p["storage"]["total_kb"].double * 1024))" }

    @ViewBuilder private func buttons(_ p: J) -> some View {
        Section {
            if p["update"].exists { TapRow("Update") { update(p) } }
            if !p["installed"].bool { TapRow("Install") { install(p) } }
            if p["installed"].bool && !p["protected"].bool {
                TapRow("Remove", danger: true) {
                    ui.ask("Remove \(name)?", "Settings files it created may stay behind. Anything that needs it may stop working.", "Remove", danger: true) { start("pkg_remove", "Removed") }
                }
            }
        }
    }

    private func install(_ p: J) {
        let size = p["size"].double, left = p["storage"]["free_kb"].double * 1024
        var text = size > 0 ? "Needs about \(formatBytes(size)) (plus anything it depends on)." : "Downloads and installs it on the router."
        if p["storage"].exists {
            text += "\n\nRouter storage: \(free(p))."
            if size > 0 && size + 512 * 1024 >= left { text += "\n\nThat's probably not enough space." }
        }
        if p["third_party"].exists { text += "\n\n" + PackageView.thirdParty }
        ui.ask("Install \(name)?", text, "Install") { start("pkg_install", "Installed") }
    }

    private func update(_ p: J) {
        let text = "\(p["update"]["from"].text ?? p["installed_version"].string) to \(p["update"]["to"].string)" + (p["third_party"].exists ? "\n\n" + PackageView.thirdParty : "")
        ui.ask("Update \(name)?", text, "Update") {
            Task {
                // Doorman's own router package can always be updated.
                if name != "doorman", let u = try? await StoreCache.get(app.api, "pkg_updates"), u["allowed"].exists && !u["allowed"].bool {
                    ui.info("Package updates are off", "A firmware upgrade is the safe way to get updates. The owner can allow single updates in Store, Updates.")
                    return
                }
                start("pkg_update", "Updated")
            }
        }
    }

    private func start(_ action: String, _ done: String) {
        StoreCache.clear()
        PkgQueue.shared.run(app, action, [name], done: "\(name): \(done.lowercased())") { StoreCache.clear() }
    }
}
