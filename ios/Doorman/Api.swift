import Foundation

/// Talks to the router's Doorman agent (same API as the Android app): over the
/// built-in tailnet, or directly over the phone's own network.
struct Api {
    let router: Router?
    let demo: Bool
    /// Questions the router needs a while for; tests and changes always get a minute.
    private static let slow: Set<String> = ["wait", "doctor", "diagnostics", "firmware", "backup", "game_ping", "selfcheck", "netmap", "pkg_updates", "pkg_search",
                                            "pkg_home", "pkg_category", "pkg_installed", "pkg_info", "adguard", "router_status", "agent_version", "firmware_log"]

    private func url(_ action: String, _ query: String) -> String {
        (router?.url ?? "http://192.168.1.1:8099") + "/cgi-bin/api?a=" + action + (query.isEmpty ? "" : "&" + query)
    }

    private func send(_ method: String, _ action: String, _ query: String = "", body: [String: Any]? = nil) async throws -> J {
        if demo { return Demo.answer(action, body) }
        guard let r = router else { throw AppError("No router set up yet") }
        let bodyText = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        let text: String
        var failed = false
        if r.direct {
            var req = URLRequest(url: URL(string: url(action, query))!, timeoutInterval: method == "POST" || Api.slow.contains(action) ? 60 : 20)
            req.httpMethod = method
            req.setValue("Bearer " + r.token, forHTTPHeaderField: "Authorization")
            if let bodyText { req.httpBody = bodyText.data(using: .utf8); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            do {
                let (data, answer) = try await URLSession.shared.data(for: req)
                text = String(data: data, encoding: .utf8) ?? ""
                failed = (answer as? HTTPURLResponse).map { $0.statusCode / 100 != 2 } ?? false
            } catch {
                throw AppError("Can't reach the router at \(r.url). Are you at home, or is your VPN on? (\(error.localizedDescription))")
            }
        } else {
            try await Tailnet.ensureUp()
            do {
                text = try await Tailnet.request(method, url(action, query), r.token, bodyText)
            } catch {
                // What the router refuses comes as: 400 {"error": "why"}
                let m = error.localizedDescription
                guard let brace = m.firstIndex(of: "{") else { throw error }
                text = String(m[brace...])
                failed = true
            }
        }
        let j = J(data: Data(text.utf8))
        if !j.exists { throw AppError("The router answered: " + String(text.prefix(160))) }
        let why = j["error"].string
        // Pages look for "unknown action" themselves: the router is older than the app.
        if failed && !why.isEmpty && !(method == "GET" && why == "unknown action") { throw AppError(why) }
        return j
    }

    func get(_ action: String, _ query: String = "") async throws -> J { try await send("GET", action, query) }

    /// A page that can't show anything without this answer.
    func need(_ action: String, _ query: String = "", since version: String? = nil) async throws -> J {
        let r = try await get(action, query)
        let e = r["error"].string
        if e == "unknown action" { throw AppError("Update Doorman on the router first: this needs " + (version.map { "version \($0) or newer." } ?? "a newer version.")) }
        if !e.isEmpty { throw AppError(e) }
        return r
    }

    @discardableResult
    func post(_ action: String, _ body: [String: Any] = [:], quiet: Bool = false) async throws -> J {
        // quiet: catching up on a change that was allowed before, so the lock isn't asked again.
        if !demo && !quiet { try await Lock.shared.check(action) }
        let r = try await send("POST", action, body: body)
        if r["error"].exists { throw AppError(r["error"].string) }
        return r
    }

    /// A change the router undoes by itself after 90 s unless confirmed:
    /// confirm it once the router still answers.
    @discardableResult
    func change(_ action: String, _ body: [String: Any]) async throws -> J {
        let r = try await post(action, body)
        guard r["confirm_within"].exists else { return r }
        // For as long as the router waits: when WiFi restarts, a phone can take
        // a minute to get back on it.
        let window = TimeInterval(max(r["confirm_within"].int, 30)), start = Date()
        try await Task.sleep(nanoseconds: 4_000_000_000)
        var last: Error?
        while Date().timeIntervalSince(start) < window {
            do {
                _ = try await get("info")
                let done = try await post("confirm")
                // Too late: the router has put the old settings back.
                if done["nothing"].bool && Date().timeIntervalSince(start) > window { break }
                return r
            } catch { last = error }
            try await Task.sleep(nanoseconds: 4_000_000_000)
        }
        if last == nil { throw AppError("The phone was away too long, so the router put the old settings back. Try again.") }
        throw AppError("The router stopped answering; it will undo the change by itself. (\(last?.localizedDescription ?? ""))")
    }
}

/// One device from "list".
struct Device: Identifiable {
    let j: J
    var id: String { mac }
    var mac: String { j["mac"].string }
    var name: String { j["name"].string }
    var hostname: String { j["hostname"].string }
    var label: String { !name.isEmpty ? name : !hostname.isEmpty ? hostname : "Unnamed device" }
    var state: String { j["state"].string.isEmpty ? "pending" : j["state"].string }
    var ip: String { j["ip"].string }
    var online: Bool { j["online"].bool }
    var paused: Bool { j["paused"].bool }
    var pausedNow: Bool { j["paused_now"].bool }
    var lastSeen: Int { j["last_seen"].int }
    /// Phones pick a random ("private") MAC per WiFi network; it can change.
    var privateMac: Bool { MacTools.isPrivate(mac) }
}

enum MacTools {
    static func isPrivate(_ mac: String) -> Bool {
        let h = mac.lowercased().filter { "0123456789abcdef".contains($0) }
        guard h.count >= 2 else { return false }
        return "26ae".contains(h[h.index(after: h.startIndex)])
    }
}
