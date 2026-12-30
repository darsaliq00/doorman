import SwiftUI
import Tsbridge

/// Set up Doorman on a router with its admin password, over SSH (the same
/// steps and the same router-setup.sh as the Android app). The password is
/// only kept for the connection.
struct InstallView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openURL) var openURL
    @State private var host = "192.168.1.1"
    @State private var user = "root"
    @State private var password = ""
    @State private var remote = true
    @State private var steps: [(String, String)] = []   // (mark, text)
    @State private var status = ""
    @State private var details = ""
    @State private var showDetails = false
    @State private var running = false
    @State private var done = false
    @State private var offer: (Router, Router)?      // no room for Tailscale: reach it through this one

    var body: some View {
        Form {
            Section(footer: Text("The password is only used for this setup and is never saved.")) {
                TextField("Router address", text: $host).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Username", text: $user).autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField("Password (blank if none is set yet)", text: $password)
                Toggle("Also use it away from home (installs Tailscale on the router, about 12 MB)", isOn: $remote)
                Button(running ? "Setting up…" : done ? "Done" : "Set up") { Task { await run() } }.disabled(running || done)
            }
            if !steps.isEmpty {
                Section(status) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, s in Text("\(s.0)  \(s.1)") }
                    if running { ProgressView() }
                    Button(showDetails ? "Hide details" : "Show details") { showDetails.toggle() }
                    if showDetails { Text(details.suffix(5000)).font(.caption.monospaced()).textSelection(.enabled) }
                }
            }
        }
        .navigationTitle("Set up a router")
        .alert("Use \(offer?.0.name ?? "it") away from home too?", isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } })) {
            Button("Turn on") { if let o = offer { Task { await relay(o.0, o.1) } } }
            Button("Only at home", role: .cancel) {}
        } message: { Text("Through \(offer?.1.name ?? ""). " + Relay.text) }
    }

    private func step(_ t: String) {
        if let i = steps.indices.last, steps[i].0 == "•" { steps[i].0 = "✓" }
        steps.append(("•", t)); details += "== \(t)\n"
    }

    private func ssh(_ cmd: String, _ input: Data? = nil) async throws -> (String, Int) {
        let out: String = try await Tailnet.run {
            var e: NSError?
            let s = TsbridgeSSHRun(cmd, input, &e)
            if let e { throw AppError(e.localizedDescription) }
            return s
        }
        var text = out, code = 0
        if let r = out.range(of: "\n@@exit ", options: .backwards) { code = Int(out[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0; text = String(out[..<r.lowerBound]) }
        details += text + "\n"
        return (text, code)
    }

    /// router-setup.sh with an action: its @@info values; throws on @@fail.
    private func script(_ args: String) async throws -> [String: String] {
        let (out, _) = try await ssh("sh /tmp/doorman-setup.sh " + args)
        var info: [String: String] = [:]
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("@@info "), let eq = line.firstIndex(of: "=") {
                info[String(line[line.index(line.startIndex, offsetBy: 7)..<eq])] = String(line[line.index(after: eq)...])
            } else if line.hasPrefix("@@fail ") { throw AppError(String(line.dropFirst(7))) }
        }
        return info
    }

    private func run() async {
        running = true; steps = []; details = ""; status = "Setting up…"
        defer { running = false; TsbridgeSSHClose() }
        do {
            let h = host.trimmingCharacters(in: .whitespaces)
            step("Connecting to \(h)")
            let known = UserDefaults.standard.string(forKey: "ssh_key_" + h) ?? ""
            let (u, p) = (user, password)
            let key: String = try await Tailnet.run {
                var e: NSError?
                let k = TsbridgeSSHConnect(h, u, p, known, &e)
                if let e { throw AppError(e.localizedDescription) }
                return k
            }
            UserDefaults.standard.set(key, forKey: "ssh_key_" + h)
            details += "SSH key " + TsbridgeSSHFingerprint(key) + "\n"
            guard let sURL = Bundle.main.url(forResource: "router-setup", withExtension: "sh"),
                  let s = try? String(contentsOf: sURL) else { throw AppError("The setup script is missing from the app") }
            _ = try await ssh("cat > /tmp/doorman-setup.sh", Data(s.replacingOccurrences(of: "\r", with: "").utf8))

            step("Checking the router")
            let info = try await script("check")
            status = "\(info["model"].flatMap { $0.isEmpty ? nil : $0 } ?? "OpenWrt router") · OpenWrt \(info["release"] ?? "")"
            let have = info["doorman"] ?? ""
            let ext = info["ext"] ?? "apk"
            let latest = try await latestRelease()
            if have.isEmpty || have == "old" || newer(latest.version, have) {
                if info["online"] != "1" { throw AppError("The router has no internet. It needs it once to download what Doorman uses.") }
                step(have.isEmpty ? "Getting Doorman \(latest.version) for the router" : "Updating Doorman on the router (\(have) → \(latest.version))")
                // The release also has the web app's package (doorman-web), so match the version too.
                let prefix = (ext == "apk" ? "doorman-" : "doorman_") + latest.version + "-"
                guard let asset = latest.assets.first(where: { $0.0.hasPrefix(prefix) && $0.0.hasSuffix("." + ext) })
                else { throw AppError("No router package for this router in the latest release") }
                let (pkg, _) = try await URLSession.shared.data(from: URL(string: asset.1)!)
                let f = "/tmp/doorman-setup." + ext
                _ = try await ssh("cat > '\(f)'", pkg)
                step("Installing (the router downloads what it needs)")
                _ = try await script("install " + f)
            } else { step("Doorman \(have) is already on the router") }

            var url = "", direct = true
            // Small devices (some switches) have no room for it: set up for home then.
            let noRoom = info["tailscale"] != "1" && info["tailscale_fits"] == "0"
            if remote && noRoom { step("Not enough space for Tailscale: setting up for use at home") }
            if remote && !noRoom {
                if info["tailscale"] != "1" { step("Installing Tailscale"); _ = try await script("tailscale") }
                step("Signing the router in to Tailscale")
                var ts = try await tsLogin()
                if ts["tailscale"].string != "running" {
                    let link = ts["auth_url"].string
                    if link.isEmpty { throw AppError("Tailscale on the router didn't give a login link (\(ts["tailscale"].string)).") }
                    status = "Log in on the page that opens, with the same account you'll use in this app. Then come back."
                    openURL(URL(string: link)!)
                    for _ in 0..<200 {
                        try await Task.sleep(nanoseconds: 3_000_000_000)
                        ts = try await tsLogin()
                        if ts["tailscale"].string == "running" && !ts["tailscale_ip"].string.isEmpty { break }
                    }
                    if ts["tailscale"].string != "running" { throw AppError("The router's Tailscale login didn't finish. Tap Set up to try again.") }
                }
                if !Tailnet.joined {
                    step("Signing this phone in to Tailscale")
                    guard await TailscaleLogin.run(app, busy: { _ in }) else { throw AppError("This phone's Tailscale login didn't finish.") }
                }
                url = "http://\(ts["tailscale_ip"].string):8099"; direct = false
            }

            step("Pairing this app with the router")
            let (out, code) = try await ssh("doorman pair --json")
            guard code == 0, let b = out.firstIndex(of: "{") else { throw AppError("doorman pair failed: " + String(out.prefix(200))) }
            let pair = J(data: Data(out[b...].utf8))
            if direct { url = "http://\(pair["lan_ip"].string.isEmpty ? h : pair["lan_ip"].string):8099" }
            // Set up again: the same router, not a second one.
            let n = pair["name"].string, before = app.known(pair["token"].string)
            let r = Router(id: before?.id ?? AppState.newId(), name: before?.name ?? (n.isEmpty || n == "OpenWrt" ? (app.routers.isEmpty ? "Home" : "Router \(app.routers.count + 1)") : n),
                           url: url, token: pair["token"].string, direct: direct, paused: before?.paused)

            step("Checking the app can reach Doorman")
            var ok = false
            for _ in 0..<10 {
                if (try? await Api(router: r, demo: false).get("list")) != nil { ok = true; break }
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
            if !ok { throw AppError("Doorman is installed, but the app can't reach it at \(url) yet.") }
            if let i = steps.indices.last { steps[i].0 = "✓" }
            app.save(r); app.pick(r.id)
            status = "Done. Doorman is set up on \(r.name)." +
                (remote && noRoom ? "\n\nThis device has no room for Tailscale (about 12 MB), so Doorman works on it only at home." : "")
            done = true
            let mains = Relay.choices(r, app.routers)
            if remote && noRoom {
                if mains.count == 1 { offer = (r, mains[0]) }
                else if !mains.isEmpty { status += " Another router can pass the app's questions on to it: Settings, the pencil next to \(r.name)." }
            }
        } catch {
            if let i = steps.indices.last { steps[i].0 = "✗" }
            status = "Didn't work: " + error.localizedDescription
            details += "!! \(error.localizedDescription)\n"
            if error.localizedDescription.contains("different SSH key") {
                details += "If you reset the router, delete the app's remembered key by reinstalling the app or changing the address.\n"
            }
        }
    }

    private func relay(_ r: Router, _ main: Router) async {
        status = "Asking \(main.name)…"
        do { try await Relay.on(r, main, app); app.reload += 1; status = "Done. \(r.name) works at home and away, through \(main.name)." }
        catch { status = "Doorman is set up on \(r.name), but only for use at home.\n\n" + error.localizedDescription }
    }

    private func tsLogin() async throws -> J {
        let (out, _) = try await ssh("doorman tailscale-login")
        guard let b = out.firstIndex(of: "{") else { return J(nil) }
        return J(data: Data(out[b...].utf8))
    }

    private struct Release { let version: String; let assets: [(String, String)] }
    private func latestRelease() async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/darsaliq00/doorman/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (d, _) = try await URLSession.shared.data(for: req)
        let j = J(data: d)
        return Release(version: j["tag_name"].string.replacingOccurrences(of: "v", with: ""),
                       assets: j["assets"].array.map { ($0["name"].string, $0["browser_download_url"].string) })
    }
    private func newer(_ a: String, _ b: String) -> Bool {
        let x = a.split(whereSeparator: { $0 == "." || $0 == "-" }).map { Int($0) ?? 0 }
        let y = b.split(whereSeparator: { $0 == "." || $0 == "-" }).map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) { let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0; if p != q { return p > q } }
        return false
    }
}
