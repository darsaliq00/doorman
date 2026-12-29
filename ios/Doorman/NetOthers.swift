import Foundation

/// The other routers in this app that work as access points: their own maps
/// say who is on their WiFi, which the main router can't see. Asked by the
/// app, so the routers need no login for each other.
actor NetOthers {
    static let shared = NetOthers()
    private struct Answer { let at: Date; let map: J }
    private var known: [String: Answer] = [:]
    private var asking: Set<String> = []
    private var silent: [String: Date] = [:]

    /// The current router's map, with the access points and switches on its cables.
    static func load(_ api: Api) async throws -> J {
        let main = try await api.get("netmap")
        guard !api.demo, main["mode"].string == "router", let me = api.router else { return main }
        let others = AppState.stored().filter { $0.id != me.id && !$0.isPaused }
        if others.isEmpty { return main }
        let found = await shared.answers(Array(others.prefix(8)))
        let aps = merge(main, found.filter { $0.1["mode"].string == "ap" })
        return switches(aps, found.filter { $0.1["mode"].string == "switch" })
    }

    private func answers(_ others: [Router]) async -> [(String, J)] {
        var fresh: Set<String> = []
        for r in others {
            // One that isn't an access point is asked again after ten minutes only.
            if let k = known[r.id], Date().timeIntervalSince(k.at) < (["ap": 10, "switch": 45][k.map["mode"].string] ?? 600) { continue }
            // One that doesn't answer holds the map up only once, and gets another try after two minutes.
            if asking.contains(r.id) || Date().timeIntervalSince(silent[r.id] ?? .distantPast) < 120 { continue }
            asking.insert(r.id); fresh.insert(r.id)
            Task {
                let m = try? await Api(router: r, demo: false).get("netmap")
                self.answered(r.id, m)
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
    private func answered(_ id: String, _ m: J?) {
        asking.remove(id)
        if let m, !m["error"].exists { known[id] = Answer(at: Date(), map: m) } else { silent[id] = Date() }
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
