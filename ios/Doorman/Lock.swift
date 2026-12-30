import SwiftUI
import LocalAuthentication

/// Face ID, Touch ID or the phone's passcode, before Doorman opens or before
/// it changes something on the router.
@MainActor
final class Lock: ObservableObject {
    enum Mode: String, CaseIterable {
        case off, app, actions
        var title: String {
            switch self {
            case .off: return "Off"
            case .app: return "Lock the whole app"
            case .actions: return "Ask only for approvals and changes"
            }
        }
        var short: String {
            switch self {
            case .off: return "Off"
            case .app: return "On, to open Doorman"
            case .actions: return "On, before changes"
            }
        }
    }

    static let shared = Lock()
    /// Requests that change nothing on the router.
    private static let safe: Set<String> = ["confirm", "revert", "uplink_scan", "wifi_scan", "diagnostics", "terminal_stop", "page_close", "smart_find", "speedtest", "bloat_test", "jack_blink",
                                            "mesh_link_close", "ping", "traceroute", "backup"]
    /// A confirmed owner stays confirmed this long.
    private static let grace: TimeInterval = 60

    @Published private(set) var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "lock_mode") ?? "") ?? .off
    /// The whole app is covered until the owner unlocks it.
    @Published private(set) var covered: Bool
    private var unlockedAt = Date.distantPast
    private var leftAt: Date?
    private var asking: Task<Bool, Never>?

    private init() { covered = UserDefaults.standard.string(forKey: "lock_mode") == Mode.app.rawValue }

    private var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    /// One prompt at a time: whoever asks meanwhile gets the same answer.
    private func prompt(_ why: String) async -> Bool {
        if let asking { return await asking.value }
        // The phone's passcode was removed after the lock was turned on: nothing
        // can check the owner, so don't lock them out of their router.
        guard available else { unlockedAt = Date(); return true }
        let t = Task { () -> Bool in (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)) ?? false }
        asking = t
        let ok = await t.value
        asking = nil
        if ok { unlockedAt = Date(); leftAt = nil }
        return ok
    }

    func left() { if leftAt == nil { leftAt = Date() } }

    func back() {
        guard mode == .app else { return }
        if let l = leftAt, Date().timeIntervalSince(l) >= Lock.grace { covered = true }
        leftAt = nil
        if covered { Task { await unlock() } }
    }

    func unlock() async { if await prompt("Unlock Doorman") { covered = false } }

    /// Before a change on the router (Api.post).
    func check(_ action: String) async throws {
        if mode != .actions || Lock.safe.contains(action) || Date().timeIntervalSince(unlockedAt) < Lock.grace { return }
        if await !prompt("Needed to change the router") { throw AppError("Not confirmed, nothing was changed") }
    }

    /// Ask now, for example before a backup leaves the app.
    func verify(_ why: String, _ then: @escaping () -> Void) {
        if mode == .off { then(); return }
        Task { if await prompt(why) { then() } }
    }

    func set(_ m: Mode, _ app: AppState) {
        guard m != mode else { return }
        guard available else {
            app.show("Set up Face ID, Touch ID or a passcode on this phone first")
            return
        }
        Task {
            // Changing the lock always needs the owner, so it can't just be turned off.
            guard await prompt("To change the app lock") else { return }
            mode = m
            UserDefaults.standard.set(m.rawValue, forKey: "lock_mode")
            app.show(m == .off ? "App lock is off" : m == .app ? "Doorman now asks when it opens" : "Doorman now asks before changes")
        }
    }
}

struct LockView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var lock = Lock.shared

    var body: some View {
        List {
            Section(footer: Text("Uses Face ID, Touch ID or this phone's passcode. After you confirm, Doorman doesn't ask again for a minute.")) {
                ForEach(Lock.Mode.allCases, id: \.self) { m in
                    Button { lock.set(m, app) } label: {
                        HStack { Text(m.title).foregroundStyle(Color.primary); Spacer(); if lock.mode == m { Image(systemName: "checkmark") } }
                    }
                }
            }
        }
        .navigationTitle("App lock")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Covers the app while it's locked.
struct LockCover: View {
    @ObservedObject private var lock = Lock.shared
    var body: some View {
        if lock.covered {
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Doorman is locked").font(.title2.bold())
                Button("Unlock") { Task { await lock.unlock() } }.buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        }
    }
}
