import Foundation
import Security
import Tsbridge

// MARK: - JSON

/// Loose JSON access, like the Android app's JSONObject.optX calls:
/// j["devices"].array, j["name"].string, j["up"].bool.
struct J {
    let v: Any?
    init(_ v: Any?) { self.v = v }
    init(data: Data) { v = try? JSONSerialization.jsonObject(with: data) }
    subscript(_ k: String) -> J { J((v as? [String: Any])?[k]) }
    subscript(_ i: Int) -> J { let a = v as? [Any] ?? []; return J(i < a.count ? a[i] : nil) }
    var string: String { if let s = v as? String { return s }; if let n = v as? NSNumber { return n.stringValue }; return "" }
    var int: Int { (v as? NSNumber)?.intValue ?? Int(string) ?? 0 }
    var double: Double { (v as? NSNumber)?.doubleValue ?? Double(string) ?? 0 }
    var bool: Bool { (v as? NSNumber)?.boolValue ?? (v as? Bool) ?? false }
    var array: [J] { (v as? [Any] ?? []).map(J.init) }
    var dict: [String: J] { (v as? [String: Any] ?? [:]).mapValues(J.init) }
    var exists: Bool { v != nil && !(v is NSNull) }
    var strings: [String] { array.map(\.string) }
}

struct AppError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: - Routers

struct Router: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var url: String
    var token: String
    var direct: Bool
    /// Only looked at while the app is open. Optional: routers saved by older versions don't have it.
    var paused: Bool?
    var isPaused: Bool { paused == true }
}

/// Small Keychain wrapper: the routers (with their tokens) live here, not in plain settings.
enum Keychain {
    static func get(_ key: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func set(_ key: String, _ data: Data) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var routers: [Router] = []
    @Published var currentId: String = ""
    /// What this person may do on the current router (Rights.swift).
    @Published var rights = Rights()
    /// Bumped to make pages load again (after a change, or pull to refresh).
    @Published var reload = 0
    /// Doorman runs on a switch: no internet, WiFi or devices of its own to manage.
    @Published var isSwitch = false
    @Published var toast: String?

    let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    /// The tab on screen; `-tab 2` opens on that one (used for screenshots).
    @Published var tab: Int = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-tab"), i + 1 < a.count else { return 0 }
        return Int(a[i + 1]) ?? 0
    }()
    /// Pages on Home that the user picked, by their titles.
    @Published var favourites: [String] = UserDefaults.standard.stringArray(forKey: "favourites") ?? [] {
        didSet { UserDefaults.standard.set(favourites, forKey: "favourites") }
    }

    /// The routers saved on this phone.
    nonisolated static func stored() -> [Router] {
        Keychain.get("routers").flatMap { try? JSONDecoder().decode([Router].self, from: $0) } ?? []
    }

    init() {
        if demo {
            routers = [Router(id: "demo", name: "Home", url: "http://100.64.0.1:8099", token: "demo", direct: true)]
            currentId = "demo"
            return
        }
        routers = AppState.stored()
        if UserDefaults.standard.double(forKey: "first_start") == 0 { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "first_start") }
        currentId = UserDefaults.standard.string(forKey: "current") ?? routers.first?.id ?? ""
    }

    var current: Router? { routers.first { $0.id == currentId } ?? routers.first }
    var api: Api { Api(router: current, demo: demo) }

    func save(_ r: Router) {
        if let i = routers.firstIndex(where: { $0.id == r.id }) { routers[i] = r } else { routers.append(r) }
        persist()
    }
    /// A router that is added again (set up again, or another address): the same one, not a second one.
    func known(_ token: String) -> Router? { routers.first { !token.isEmpty && $0.token == token } }

    func remove(_ id: String) {
        if let r = routers.first(where: { $0.id == id }), Relay.port(r) != nil, let main = Relay.through(r, in: routers) {
            // The main router needn't pass anything on to it any more.
            Task { do { try await Relay.close(r, main) } catch { show("\(main.name) still passes questions on to \(r.name): \(error.localizedDescription)") } }
        }
        routers.removeAll { $0.id == id }
        AutoBackup.forget(id)
        if currentId == id { currentId = routers.first?.id ?? "" }
        persist()
    }
    func pick(_ id: String) { if id != currentId { rights = Rights(); isSwitch = false }; currentId = id; persist(); reload += 1 }
    private func persist() {
        if demo { return }
        if let d = try? JSONEncoder().encode(routers) { Keychain.set("routers", d) }
        UserDefaults.standard.set(currentId, forKey: "current")
    }
    func show(_ s: String) { toast = s; Task { try? await Task.sleep(nanoseconds: 2_500_000_000); if toast == s { toast = nil } } }

    /// Run a change, then show what happened and reload the pages.
    func act(_ done: String? = nil, _ block: @escaping () async throws -> Void) {
        Task {
            do { try await block(); if let done { show(done) } } catch { show("Failed: " + error.localizedDescription) }
            reload += 1
        }
    }
    static func newId() -> String { "r" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) }
}

// MARK: - Built-in Tailscale (tsbridge, the same Go code as on Android)

enum Tailnet {
    static let hostname = "doorman-iphone"
    static var dir: String {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tailscale")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        // Not backed up: the node's identity belongs to this phone only.
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var uu = u; try? uu.setResourceValues(v)
        return u.path
    }
    static var joined: Bool {
        get { UserDefaults.standard.bool(forKey: "ts_joined") }
        set { UserDefaults.standard.set(newValue, forKey: "ts_joined") }
    }
    private static let queue = DispatchQueue(label: "tailnet")
    /// Requests don't wait for each other: a page asks for several things at once.
    private static let requests = DispatchQueue(label: "tailnet.requests", attributes: .concurrent)

    static func run<T>(on other: DispatchQueue? = nil, _ f: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in (other ?? queue).async { c.resume(with: Result { try f() }) } }
    }

    static func ensureUp() async throws {
        if TsbridgeRunning() { return }
        if !joined { throw AppError("Sign in with Tailscale first (Settings).") }
        try await run {
            var e: NSError?
            _ = TsbridgeStart(dir, "", hostname, &e)
            if let e { throw AppError(e.localizedDescription) }
        }
    }

    /// The login page to open, or "" when already signed in.
    static func beginLogin() async throws -> String {
        let url: String = try await run {
            var e: NSError?
            let u = TsbridgeBeginLogin(dir, hostname, &e)
            if let e { throw e }
            return u
        }
        if url.isEmpty { joined = true }
        return url
    }
    static func loginDone() async -> Bool {
        let done = ((try? await run { TsbridgeLoginStatus() }) ?? "") == "running"
        if done { joined = true }
        return done
    }
    static func reset() {
        TsbridgeStop()
        try? FileManager.default.removeItem(atPath: dir)
        joined = false
    }
    static func request(_ method: String, _ url: String, _ token: String, _ body: String?) async throws -> String {
        try await run(on: requests) {
            var e: NSError?
            let s = body == nil ? TsbridgeRequest(method, url, token, &e) : TsbridgeRequestBody(method, url, token, body, &e)
            if let e { throw AppError(e.localizedDescription) }
            return s
        }
    }
}

// MARK: - Formatting

func formatBits(_ bps: Double) -> String {
    bps >= 1_000_000 ? String(format: "%.1f Mbps", bps / 1_000_000) : bps >= 1000 ? String(format: "%.0f kbps", bps / 1000) : "\(Int(bps)) bps"
}
func formatBytes(_ b: Double) -> String {
    b >= 1_073_741_824 ? String(format: "%.1f GB", b / 1_073_741_824) : b >= 1_048_576 ? String(format: "%.0f MB", b / 1_048_576)
        : b >= 1024 ? String(format: "%.0f KB", b / 1024) : "\(Int(b)) B"
}
func formatDuration(_ s: Int) -> String {
    let d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
    return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
}
