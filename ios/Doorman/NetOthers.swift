import Foundation

/// The other routers in this app that work as access points: their own maps
/// say who is on their WiFi, which the main router can't see. Asked by the
/// app, so the routers need no login for each other.
actor NetOthers {
    static let shared = NetOthers()
    private struct Answer { let at: Date; let map: J }
    private var known: [String: Answer] = [:]
    private var asking: Set<String> = []
    private var since: [String: Date] = [:]
    private var silent: [String: Date] = [:]
    private var why: [String: String] = [:]

    /// The current router's map, with the access points and switches on its cables.
    static func load(_ api: Api) async throws -> J { try await loadAll(api).map }

    /// Also why a router of this app isn't on the map (`notes`), and whether an answer is still on its way (`late`).
    static func loadAll(_ api: Api) async throws -> (map: J, notes: [String], late: Bool) {
        let main = try await api.get("netmap")
        guard !api.demo, main["mode"].string == "router", let me = api.router else { return (main, [], false) }
        let others = Array(AppState.stored().filter { $0.id != me.id }.prefix(8))
        if others.isEmpty { return (main, [], false) }
        // An access point or switch that was here before, and isn't on any cable now: switched off. Nothing to wait for.
        let seen = main["links"].dict
        let away = Set(others.filter { r in
            let s = before(r.id)
            return ["ap", "switch"].contains(s.first ?? "") && !s.dropFirst().contains { seen[$0]?["via"].string == "wired" && seen[$0]?["port"].text != nil }
        }.map { $0.id })
        let found = await shared.answers(others, away)
        let aps = merge(main, found.filter { $0.1["mode"].string == "ap" })
        let map = switches(aps, found.filter { $0.1["mode"].string == "switch" })
        let (notes, late) = await shared.missing(others, away, map, me.name)
        return (map, notes, late)
    }

    /// What a router's own map said last about itself: its mode, then its addresses.
    private static func before(_ id: String) -> [String] { UserDefaults.standard.stringArray(forKey: "netself_\(id)") ?? [] }

    private func missing(_ others: [Router], _ away: Set<String>, _ map: J, _ here: String) -> ([String], Bool) {
        let placed = Set(map["nodes"].array.map { $0["name"].string })
        var notes: [String] = []
        for r in others where !placed.contains(r.name) {
            if away.contains(r.id) {
                notes.append("\(r.name) is off, or not on a cable of \(here).")
            } else if let k = known[r.id], ["ap", "switch"].contains(k.map["mode"].string), Date().timeIntervalSince(k.at) < 90 {
                notes.append("\(r.name) answered, but \(here) doesn't see it on a cable.")
            } else if Self.before(r.id).first == "router" {
                continue    // a main router somewhere else: it has no place on this map
            } else if asking.contains(r.id) {
                let long = Date().timeIntervalSince(since[r.id] ?? .distantPast) > 10
                notes.append(long ? "\(r.name) doesn't answer. Is it on?" : "Waiting for \(r.name) to say who is on it.")
            } else if let w = why[r.id] {
                let silent = w.range(of: "timeout|timed out|deadline|unreachable|no route|refused|could not connect|offline|can't reach", options: [.regularExpression, .caseInsensitive]) != nil
                notes.append(silent ? "\(r.name) doesn't answer. Is it on?" : "\(r.name) didn't say who is on it: \(w.prefix(200))")
            }
        }
        return (notes, others.contains { asking.contains($0.id) && !away.contains($0.id) })
    }

    private func answers(_ others: [Router], _ away: Set<String>) async -> [(String, J)] {
        var fresh: Set<String> = []
        for r in others {
            // Paused ones too: pausing is about background checks, and the map is on screen.
            // One that isn't an access point is asked again after a minute only: it can become one.
            // One that is away is asked now and then only, unseen, in case it got other addresses.
            let gone = away.contains(r.id)
            if let k = known[r.id], Date().timeIntervalSince(k.at) < (gone ? 600 : ["ap": 10, "switch": 45][k.map["mode"].string] ?? 60) { continue }
            // One that doesn't answer holds the map up only once, and gets another try after half a minute.
            if asking.contains(r.id) || Date().timeIntervalSince(silent[r.id] ?? .distantPast) < (gone ? 600 : 30) { continue }
            asking.insert(r.id)
            since[r.id] = Date()
            if !gone { fresh.insert(r.id) }
            Task {
                do { self.answered(r.id, try await Api(router: r, demo: false).get("netmap"), nil) }
                catch { self.answered(r.id, nil, error.localizedDescription) }
            }
        }
        for _ in 0..<12 {
            if asking.isDisjoint(with: fresh) { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return others.compactMap { r in
            guard let k = known[r.id], ["ap", "switch"].contains(k.map["mode"].string), Date().timeIntervalSince(k.at) < 90 else { return nil }
            return (r.name, k.map)
        }
    }
    private func answered(_ id: String, _ m: J?, _ problem: String?) {
        asking.remove(id)
        if let m, !m["error"].exists {
            known[id] = Answer(at: Date(), map: m); why[id] = nil
            UserDefaults.standard.set([m["mode"].string] + m["self"].strings.map { $0.lowercased() }.sorted(), forKey: "netself_\(id)")
            return
        }
        silent[id] = Date()
        let e = problem ?? m?["error"].string ?? ""
        why[id] = e.isEmpty || e == "unknown action" ? "its Doorman is too old" : e
    }

    /// Puts switches with Doorman on their port, and what is on that port under them. After `merge`.
    static func switches(_ main: J, _ all: [(String, J)]) -> J {
        guard var out = main.v as? [String: Any] else { return main }
        var links = out["links"] as? [String: Any] ?? [:]
        var nodes = out["nodes"] as? [Any] ?? []
        var mine = main["self"].strings
        var taken: Set<String> = []
        for (name, sw) in all {
            let own = sw["self"].strings.map { $0.lowercased() }, seen = J(links).dict
            guard let mac = own.first(where: { seen[$0]?["via"].string == "wired" && seen[$0]?["port"].text != nil }),
                  let port = seen[mac]?["port"].text, !taken.contains(port) else { continue }
            taken.insert(port)
            for m in own { links.removeValue(forKey: m) }
            for (dev, l) in seen {
                if own.contains(dev) || mine.contains(dev) || l["via"].string != "wired" || l["port"].string != port || l["under"].exists { continue }
                guard var link = l.v as? [String: Any] else { continue }
                link["under"] = mac
                links[dev] = link
            }
            mine += own
            let node: [String: Any] = ["mac": mac, "name": name, "kind": "switch", "linked": true, "port": port, "speed": main["ports"][port]["speed"].int]
            nodes.append(node)
        }
        out["links"] = links; out["nodes"] = nodes; out["self"] = mine
        return J(out)
    }

    /// Puts access points on the cable they are on, and the devices they see
    /// under them. The main router only sees all of those on one port.
    static func merge(_ main: J, _ aps: [(String, J)]) -> J {
        guard var out = main.v as? [String: Any] else { return main }
        let before = main["links"].dict
        var links = out["links"] as? [String: Any] ?? [:]
        var nodes = out["nodes"] as? [Any] ?? []
        var mine = main["self"].strings
        for (name, ap) in aps {
            let own = ap["self"].strings.map { $0.lowercased() }, seen = ap["links"].dict
            guard let mac = own.first(where: { before[$0]?["via"].string == "wired" && before[$0]?["port"].text != nil }),
                  let port = before[mac]?["port"].text else { continue }
            // Through this port of its own it sees the main router and all behind it.
            let uplink = main["self"].strings.lazy.compactMap { seen[$0.lowercased()]?["port"].text }.first
            for (dev, l) in seen {
                if own.contains(dev) || main["self"].strings.contains(dev) { continue }
                let there = l["via"].string == "wifi" || (l["via"].string == "wired" && uplink != nil && l["port"].text != nil && l["port"].text != uplink)
                if !there { continue }
                // Just moved to the main router's own WiFi: that is the newer news.
                if let here = before[dev], here["via"].string != "wired" || here["port"].string != port { continue }
                guard var link = l.v as? [String: Any] else { continue }
                link["under"] = mac
                links[dev] = link
            }
            for m in own { links.removeValue(forKey: m) }
            mine += own
            let node: [String: Any] = ["mac": mac, "name": name, "kind": "ap", "linked": true, "port": port, "speed": main["ports"][port]["speed"].int]
            nodes.append(node)
        }
        out["links"] = links; out["nodes"] = nodes; out["self"] = mine
        return J(out)
    }
}
