import Foundation

/// Reaching a switch or access point without Tailscale of its own through the
/// main router's. The main router opens a port for it to the tailnet (relay.uc),
/// so its address in the app is the main router's with that port.
enum Relay {
    private static let ports = 8101...8120
    static let text = "It needs no Tailscale of its own then: the main router passes the app's questions on to it, over your private Tailscale network only. Nothing is opened to the internet, and it still asks for its own key. The main router has to be on for this. The terminal and the router's own pages of this device work at home only."

    /// The main router's port for it, or nil when it's reached in another way.
    static func port(_ r: Router) -> Int? {
        guard !r.direct, let p = URL(string: r.url)?.port, ports.contains(p) else { return nil }
        return p
    }

    /// The router it is reached through.
    static func through(_ r: Router, in all: [Router]) -> Router? {
        guard port(r) != nil, let host = URL(string: r.url)?.host else { return nil }
        return all.first { !$0.direct && port($0) == nil && URL(string: $0.url)?.host == host }
    }

    /// Routers in the app that it could be reached through.
    static func choices(_ r: Router, _ all: [Router]) -> [Router] {
        r.direct ? all.filter { $0.id != r.id && !$0.direct && port($0) == nil } : []
    }

    /// From now on through `main`; stays as it was when it doesn't answer that way.
    @MainActor static func on(_ r: Router, _ main: Router, _ app: AppState) async throws {
        let api = Api(router: main, demo: false)
        let a: J
        do { a = try await api.post("relay_add", ["ip": URL(string: r.url)?.host ?? "", "name": r.name]) } catch {
            guard error.localizedDescription.contains("unknown action") else { throw error }
            throw AppError("Update Doorman on \(main.name) first: this needs version 4.8.5 or newer.")
        }
        let p = a["port"].int
        guard let host = URL(string: main.url)?.host, ports.contains(p) else { throw AppError("\(main.name) gave no port for it") }
        var x = r
        x.url = "http://\(host):\(p)"
        x.direct = false
        var why = ""
        for _ in 0..<4 {
            do { _ = try await Api(router: x, demo: false).get("list"); app.save(x); return } catch { why = error.localizedDescription }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        _ = try? await api.post("relay_del", ["port": p])
        throw AppError("\(main.name) opened the way, but \(r.name) doesn't answer through it: \(why)")
    }

    /// Its address at home, from the router it's reached through.
    private static func home(_ r: Router, _ main: Router) async throws -> String {
        let all = try await Api(router: main, demo: false).get("relays")["relays"].array
        guard let ip = all.first(where: { $0["port"].int == port(r) })?["ip"].text else { throw AppError("\(main.name) no longer passes it on. Turn it on again in Settings, the pencil next to \(r.name).") }
        return ip
    }

    /// Where the terminal and the router's own pages are: they aren't passed on, so only at home.
    /// nil for a router that isn't reached through another one.
    static func near(_ r: Router) async throws -> String? {
        if port(r) == nil { return nil }
        guard let main = through(r, in: AppState.stored()) else { throw AppError("The router it is reached through is no longer in this app.") }
        let ip = try await home(r, main)
        do { _ = try await URLSession.shared.data(for: URLRequest(url: URL(string: "http://\(ip):8099/cgi-bin/api?a=web_hello")!, timeoutInterval: 5)) }
        catch { throw AppError("This works only at home for \(r.name), because it is reached through \(main.name).") }
        return ip
    }

    /// Back to its own address, only at home.
    @MainActor static func off(_ r: Router, _ app: AppState) async throws {
        guard let main = through(r, in: app.routers) else { throw AppError("The router it is reached through is no longer in this app.") }
        let ip = try await home(r, main)
        try await close(r, main)
        var x = r
        x.url = "http://\(ip):8099"
        x.direct = true
        app.save(x)
    }

    /// Close the port on the main router.
    static func close(_ r: Router, _ main: Router) async throws {
        guard let p = port(r) else { return }
        _ = try await Api(router: main, demo: false).post("relay_del", ["port": p])
    }
}
