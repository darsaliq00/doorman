import SwiftUI

/// The router's package queue (install, update, remove, one at a time):
/// watched while something runs, shown in a bar above the tabs and in the Store.
@MainActor
final class PkgQueue: ObservableObject {
    static let shared = PkgQueue()
    /// The router's last answer to pkg_job.
    @Published private(set) var job: J?
    /// A queue is running, or just started.
    @Published private(set) var busy = false
    private var watcher: Task<Void, Never>?

    var items: [J] { job?["items"].array ?? [] }
    var current: J? { items.first { $0["state"].string == "running" } }
    func item(_ name: String) -> J? { items.last { $0["name"].string == name } }

    /// Start a job and watch it; `done` is what the app says when it worked.
    func run(_ app: AppState, _ action: String, _ names: [String], extra: [String: Any] = [:], done: String, then: (() -> Void)? = nil) {
        Task {
            do {
                try await app.api.post(action, extra.merging(["name": names.joined(separator: " ")]) { a, _ in a })
                watch(app, started: true, done: done, then: then)
            } catch { app.show("Failed: " + error.localizedDescription) }
        }
    }

    /// Look once, and keep looking while something runs.
    func watch(_ app: AppState, started: Bool = false, done: String? = nil, then: (() -> Void)? = nil) {
        if busy && !started { return }
        watcher?.cancel()
        if started { job = nil; busy = true }
        let api = app.api
        watcher = Task {
            var ran = started, errors = 0
            while !Task.isCancelled {
                guard let j = try? await api.get("pkg_job") else {
                    errors += 1
                    if errors > 20 { break }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                if Task.isCancelled { return }
                errors = 0
                job = j
                if j["state"].string == "running" {
                    ran = true; busy = true
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                if ran {
                    let ok = j["state"].string == "done"
                    app.show(ok ? done ?? "Packages ready" : "Didn't work: open Store for details")
                    if ok { then?() }
                    app.reload += 1
                }
                break
            }
            if !Task.isCancelled { busy = false }
        }
    }

    static func text(_ i: J) -> String {
        let action = i["action"].string
        switch i["state"].string {
        case "queued": return "Waiting…"
        case "running":
            switch i["phase"].string {
            case "update": return "Checking for updates…"
            case "download":
                return i["total"].double > 0 ? "Downloading \(formatBytes(i["done"].double)) of \(formatBytes(i["total"].double)) · \(i["percent"].int)%" : "Downloading…"
            case "install": return action == "update" ? "Updating…" : "Installing…"
            case "remove": return "Removing…"
            default: return "Starting…"
            }
        case "done": return action == "remove" ? "Removed" : action == "update" ? "Updated" : "Installed"
        case "failed": return "Didn't work. Tap for details"
        case "cancelled": return "Cancelled"
        default: return ""
        }
    }

    /// 0 to 1, or nil when only "busy" can be shown.
    static func part(_ i: J) -> Double? {
        i["state"].string == "running" && i["phase"].string == "download" && i["percent"].exists && i["total"].double > 0
            ? min(1, max(0, i["percent"].double / 100)) : nil
    }

    var title: String {
        guard let first = items.first else { return "Working on packages…" }
        let verb = ["update": "Updating", "remove": "Removing"][first["action"].string] ?? "Installing"
        if items.count == 1 { return "\(verb) \(first["name"].string)" }
        if let n = items.firstIndex(where: { $0["state"].string == "running" }) { return "\(verb) \(n + 1) of \(items.count) · \(items[n]["name"].string)" }
        return "\(verb) \(items.count) packages"
    }
}

/// Above the tabs while packages are being installed, updated or removed.
struct PkgBar: View {
    @ObservedObject private var queue = PkgQueue.shared

    var body: some View {
        if queue.busy {
            let part = queue.items.count > 1 ? queue.job.map { $0["percent"].double / 100 } : queue.current.flatMap { PkgQueue.part($0) }
            VStack(alignment: .leading, spacing: 6) {
                Text(queue.title).font(.callout.weight(.medium)).lineLimit(1)
                if let part { ProgressView(value: min(1, max(0, part))) } else { ProgressView().progressViewStyle(.linear) }
                if let c = queue.current { Text(PkgQueue.text(c)).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
        }
    }
}
