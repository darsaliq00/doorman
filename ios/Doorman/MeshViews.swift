import SwiftUI
import Tsbridge

// WiFi, Mesh WiFi: the routers linked to this one over WiFi, and adding one.
//
// Adding goes in stages, like in the Android app:
//   1. the main router gets a mesh network (through Doorman's API)
//   2. auto: cable between the two. The main router keeps that port apart from
//      the home network and opens a tunnel to the new router; through it the
//      app sets the password and an address of its own (SSH end to end)
//   3. over the cable: mesh link and WiFi names
//   4. cable out: the second router joins the home network over the mesh
// When the main router can't do 2, or the second one has a password already,
// it goes by hand: connect (phone on the second router's WiFi), then cable.
// The stage is remembered, so the app may be closed in between. The second
// router's password is only kept while the page is open.

@MainActor
final class MeshModel: ObservableObject {
    enum Stage: String { case status, auto, connect, cable, unplug, done }
    struct Step: Identifiable { let id = UUID(); var mark: String; let text: String }

    @Published var plan: [String: Any]?
    @Published var mesh: J?
    @Published var loadError: String?
    @Published var busy = false
    @Published var status = ""
    @Published var steps: [Step] = []
    @Published var details = ""
    // What was typed, kept while the page is open.
    @Published var host = "192.168.1.1"
    @Published var user = "root"
    @Published var pass = ""
    @Published var name = ""

    private weak var state: AppState?
    private var app: AppState { state! }
    private var api: Api { app.api }
    private let keyName = "mesh"

    var stage: Stage { Stage(rawValue: plan?["stage"] as? String ?? "") ?? .status }
    func text(_ k: String) -> String { J(plan)[k].string }

    func start(_ a: AppState) {
        state = a
        if plan == nil, let d = UserDefaults.standard.data(forKey: "mesh_plan"), let p = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           p["router"] as? String == a.current?.id { plan = p }
        Task { await refresh() }
    }

    func refresh() async {
        do { mesh = try await api.need("mesh"); loadError = nil } catch { loadError = error.localizedDescription }
    }

    private func set(_ more: [String: Any]) {
        plan = (plan ?? [:]).merging(more) { _, b in b }
        if let p = plan, let d = try? JSONSerialization.data(withJSONObject: p) { UserDefaults.standard.set(d, forKey: "mesh_plan") }
    }
    private func go(_ s: Stage) { set(["stage": s.rawValue]); clear() }
    func forget() { plan = nil; UserDefaults.standard.removeObject(forKey: "mesh_plan"); clear(); Task { await refresh() } }
    func byHand() { pass = ""; set(["by_hand": true]); go(.connect) }

    // --- Progress

    func clear() { steps = []; status = ""; details = "" }
    private func note(_ s: String) { details = String((details + s + "\n").suffix(6000)) }
    private func stepDone() { if let i = steps.indices.last, steps[i].mark == "•" { steps[i].mark = "✓" } }
    private func step(_ s: String) { stepDone(); steps.append(Step(mark: "•", text: s)); note("== " + s) }
    private func pause(_ s: Double) async throws { try await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    /// Runs one stage with its progress; a failure leaves the stage to try again.
    private func run(_ title: String, _ block: @escaping @MainActor () async throws -> Void) {
        if busy { return }
        busy = true
        clear()
        status = title
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do { try await block() } catch {
                if let i = steps.indices.last { steps[i].mark = "✗" }
                status = "Didn't work: " + error.localizedDescription
                note("!! " + error.localizedDescription)
            }
            RouterSsh.close()
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func stepName(_ s: String) -> String {
        ["ports": "Keeping the free LAN ports apart", "plug": "Waiting for the cable", "found": "Connecting to the second router", "check": "Checking the router",
         "package": "Getting the mesh WiFi package", "install": "Installing it", "mesh": "Starting the mesh WiFi", "link": "Waiting for the routers to find each other"][s] ?? s
    }

    // --- The main router

    func prepareMain(on: Bool) {
        run("Preparing your main router…") { [self] in
            if !on {
                step("Asking your main router")
                try await api.post("mesh_setup")
                try await watchJob()
            }
            step("Finding a free address for the second router")
            let p = try await api.need("mesh_plan")
            stepDone()
            plan = nil
            set((p.v as? [String: Any] ?? [:]).merging(["router": app.current?.id ?? "", "name": name]) { _, b in b })
            if p["auto"].bool { go(.auto) } else { pass = ""; go(.connect) }
        }
    }

    /// Follows the work on the main router; this phone loses its WiFi on the way.
    private func watchJob() async throws {
        var shown = ""
        let end = Date().addingTimeInterval(360)
        while Date() < end {
            try await pause(2)
            guard let j = try? await api.get("mesh")["job"] else { note("no answer yet"); continue }
            let s = j["step"].string
            if !s.isEmpty && s != shown { shown = s; step(stepName(s)) }
            if j["state"].string == "done" { stepDone(); return }
            if j["state"].string == "failed" { throw AppError(j["error"].string) }
        }
        throw AppError("The main router didn't answer for 6 minutes. Check that this phone is on your home WiFi, then try again.")
    }

    func turnOff() {
        run("Turning the mesh off…") { [self] in
            step("Asking your main router")
            try await api.post("mesh_remove")
            try await watchJob()
            clear()
            await refresh()
        }
    }

    // --- Over the cable

    func closeLink(_ ok: Bool) { Task { _ = try? await api.post("mesh_link_close", ["ok": ok]) } }

    /// Waits until the main router's part is over; the error when that failed.
    private func linkEnded(_ seconds: Double) async throws -> String? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let l = try? await api.get("mesh")["link"]
            if l?["state"].string == "done" { return nil }
            if l?["state"].string == "failed" { return l?["error"].string }
            try await pause(1.5)
        }
        return "The main router didn't answer. Unplug the cable and try again."
    }

    /// The main router finds the new one on the cable; its password and address are set through a tunnel.
    func linkNode() {
        if pass.count < 8 { app.show("Type a password with at least 8 characters"); return }
        run("Preparing your main router…") { [self] in
            if try await api.get("mesh")["link"]["state"].string == "running" {      // left over from a closed app
                try await api.post("mesh_link_close", ["ok": false])
                _ = try await linkEnded(30)
            }
            try await api.post("mesh_link")
            var shown = "", info = J(nil), keys: [String] = []
            let end = Date().addingTimeInterval(420)
            while !info.exists {
                try await pause(1.5)
                if Date() > end { throw AppError("The main router didn't answer. Unplug the cable and try again.") }
                guard let l = try? await api.get("mesh")["link"], l.exists else { note("no answer yet"); continue }
                if l["state"].string == "failed" { throw AppError(l["error"].string) }
                let s = l["step"].string
                if s != shown && !s.isEmpty {
                    shown = s
                    if s != "open" { step(stepName(s)) }
                    if s == "plug" { status = "Now plug the cable in: from a free LAN port of the main router to a LAN port of the second one." }
                    if s == "found" { status = "Found it. Leave the cable in." }
                }
                if s == "plug" && l["info"]["hint"].string == "silent" {
                    status = "The cable is in, but no router answers yet. Is it in a LAN port of the second router, not the WAN port? It may also still be starting."
                }
                if s == "open" { info = l["info"]; keys = l["hostkeys"].strings }
            }
            do { try await prepareNode(info, keys) } catch {
                RouterSsh.close()
                _ = try? await api.post("mesh_link_close", ["ok": false])
                throw AppError(error.localizedDescription + " Unplug the cable before you try again.")
            }
            RouterSsh.close()
            step("Connecting it to your home network")
            try await api.post("mesh_link_close", ["ok": true])
            if let why = try await linkEnded(60) { throw AppError(why) }
            stepDone()
            set(["user": "root", "stage": Stage.cable.rawValue])     // a failure from here on continues with the cable step
            try await finishNode()
        }
    }

    private func prepareNode(_ info: J, _ keys: [String]) async throws {
        if keys.isEmpty { throw AppError("The second router's SSH key couldn't be read.") }
        // The keys came over the cable, so nothing else can pose as the new router.
        _ = try await RouterSsh.connect(info["address"].string, port: info["port"].int, user: "root", password: "", keyName: keyName, only: keys)
        try await upload()
        step("Checking the second router")
        _ = try await script("node-check \(text("main_mac")) new")
        step("Setting its password")
        _ = try await script("node-password", Data((pass + "\n").utf8))
        let ip = text("node_ip")
        step("Giving it the address \(ip)")
        _ = try await script("node-address \(ip) \(text("netmask")) \(text("main_ip")) \(now)")
        let end = Date().addingTimeInterval(60)
        while true {
            try await pause(2)
            if try await script("node-ready \(ip)")["ready"] == "1" { return }
            if Date() > end { throw AppError("The second router didn't take its new address.") }
        }
    }

    // --- The second router

    private var now: Int { Int(Date().timeIntervalSince1970) }
    private func upload() async throws { try await RouterSsh.upload("mesh", to: "/tmp/doorman-mesh.sh") }

    /// Run mesh.sh on the second router; its @@info values, throws on @@fail.
    private func script(_ args: String, _ input: Data? = nil) async throws -> [String: String] {
        let (out, code) = try await RouterSsh.run("sh /tmp/doorman-mesh.sh " + args, input)
        var info: [String: String] = [:], failed: String?, done = false
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("@@info ") {
                let kv = line.dropFirst(7).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if kv.count == 2 { info[String(kv[0])] = String(kv[1]) }
            } else if line.hasPrefix("@@fail ") { failed = String(line.dropFirst(7)) }
            else if line == "@@done" { done = true } else if !line.hasPrefix("@@") { note(line) }
        }
        if let failed { throw AppError(failed) }
        if !done { throw AppError("The second router stopped answering in the middle (code \(code)). Check that it's on, then try again.") }
        return info
    }

    func connect() {
        let h = host.trimmed.isEmpty ? "192.168.1.1" : host.trimmed
        let label = !name.trimmed.isEmpty ? name.trimmed : text("name").isEmpty ? "Upstairs" : text("name")
        let who = user.trimmed.isEmpty ? "root" : user.trimmed
        if h.split(separator: ".").compactMap({ Int($0) }).count != 4 { app.show("Type the address as numbers, like 192.168.1.1"); return }
        if pass.isEmpty { status = "The second router must have its own password, otherwise anyone on your WiFi could control it. Open http://\(h) in a browser, set one under System, Administration, then type it here."; return }
        run("Connecting to the second router…") { [self] in
            step("Connecting to \(h)")
            RouterSsh.forget(keyName)      // another router than last time
            let key = try await RouterSsh.connect(h, user: who, password: pass, keyName: keyName)
            note("SSH key " + TsbridgeSSHFingerprint(key))
            try await upload()
            step("Checking the router")
            let i = try await script("node-check \(text("main_mac"))")
            if i["joined"] == "1" { throw AppError("This router is already part of a mesh.") }
            // Already on the home network with its own address: keep that one.
            func net(_ s: String) -> String { s.split(separator: ".").prefix(3).joined(separator: ".") }
            let main = text("main_ip"), ip = h != main && net(h) == net(main) ? h : text("node_ip")
            step("Giving it the address \(ip)")
            _ = try await script("node-address \(ip) \(text("netmask")) \(main) \(now)")
            set(["node_ip": ip, "name": label, "user": who])
            stepDone()
            go(.cable)
        }
    }

    private func needPassword() -> Bool {
        if pass.isEmpty { app.show("Type the second router's password") }
        return pass.isEmpty
    }

    func setUpNode() {
        if needPassword() { return }
        run("Setting up the second router…") { [self] in try await finishNode() }
    }

    /// The second router has its own address and is on the cable: mesh link, WiFi names, ready to join.
    private func finishNode() async throws {
        status = "Setting up the second router… Leave the cable in."
        step("Getting your WiFi settings")
        let profile = try await api.post("mesh_profile")
        let ip = text("node_ip")
        step("Connecting to \(ip)")
        let key = try await connectNode()
        try await upload()
        step("Mesh WiFi and your WiFi names (up to 3 minutes)")
        let i = try await script("node-setup \(now)", try JSONSerialization.data(withJSONObject: profile.v ?? [:]))
        stepDone()
        note("link signal \(i["signal"] ?? "?") dBm, \(i["wifi"] ?? "?") WiFi networks")
        let mac = i["mesh_mac"] ?? ""
        try await api.post("mesh_node_add", ["mac": mac, "lan_mac": i["lan_mac"] ?? "", "ip": ip, "name": text("name")])
        RouterSsh.remember(key, as: keyName + ":" + mac)
        _ = try await script("node-join")
        var skipped: [String] = []
        for s in profile["skipped"].strings where !skipped.contains(s) { skipped.append(s) }
        set(["skipped": skipped.joined(separator: ", ")])
        go(.unplug)
    }

    /// The second router at its new address: the phone may still be changing networks.
    private func connectNode(_ tries: Int = 6) async throws -> String {
        let ip = text("node_ip")
        var last = ""
        for n in 0..<tries {
            do { return try await RouterSsh.connect(ip, user: text("user").isEmpty ? "root" : text("user"), password: pass, keyName: keyName) } catch {
                last = error.localizedDescription
                note("not yet: " + last)
                if last.hasPrefix("Wrong username") || last.contains("SSH key") { throw error }
            }
            if n < tries - 1 { try await pause(3) }
        }
        throw AppError("Can't reach the second router at \(ip). Is the cable in LAN ports on both sides, and this phone on your home WiFi? (\(last))")
    }

    func waitJoined() {
        if needPassword() { return }
        run("Waiting for the second router…") { [self] in
            step("Joining your home network over the mesh")
            let end = Date().addingTimeInterval(240)
            while true {
                var state = ""
                do {
                    _ = try await connectNode(1)
                    state = try await script("node-status")["state"] ?? ""
                    if state == "timeout" || state == "none" { _ = try await script("node-join") }
                } catch {
                    let m = error.localizedDescription
                    if m.hasPrefix("Wrong username") || m.contains("different SSH key") { throw error }
                }
                RouterSsh.close()
                if state == "joined" { break }
                if state == "failed" { throw AppError("The second router couldn't reach your main router over the mesh, so it went back to waiting. Plug the cable in again and tap Start over.") }
                if state == "waiting" { status = "The second router still sees the cable. Unplug it from one of the two routers." }
                if state == "joining" { status = "Cable is out. Joining…" }
                if Date() > end {
                    throw AppError(state == "waiting" ? "The cable seems to be still plugged in." : "The second router isn't reachable over the mesh yet. Put it close to the main one and tap the button again.")
                }
                try await pause(4)
            }
            stepDone()
            go(.done)
        }
    }

    // --- Existing mesh routers

    func remove(_ mac: String) {
        run("Removing…") { [self] in
            try await api.post("mesh_node_del", ["mac": mac])
            clear()
            await refresh()
        }
    }

    func leave(_ r: J, _ label: String, _ pw: String) {
        run("Putting its settings back…") { [self] in
            let ip = r["ip"].string, mac = r["mac"].string
            step("Connecting to \(ip)")
            _ = try await RouterSsh.connect(ip, user: "root", password: pw, keyName: keyName + ":" + mac)
            try await upload()
            step("Restoring")
            _ = try await script("node-leave")
            try await api.post("mesh_node_del", ["mac": mac])
            clear()
            await refresh()
            app.show("\(label) has its own settings again")
        }
    }
}

struct MeshView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var m = MeshModel()
    @StateObject private var ui = Popups()
    @State private var showDetails = false

    var body: some View {
        List {
            switch m.stage {
            case .status: status
            case .auto: auto
            case .connect: connect
            case .cable: cable
            case .unplug: unplug
            case .done: done
            }
            progress
        }
        .page("Mesh WiFi", ui)
        .task { m.start(app) }
    }

    @ViewBuilder private var progress: some View {
        if m.busy || !m.status.isEmpty {
            Section {
                HStack(spacing: 12) { if m.busy { ProgressView() }; Text(m.status).font(.headline) }
                ForEach(m.steps) { s in Text(s.mark + "  " + s.text) }
                if !m.details.isEmpty {
                    Button(showDetails ? "Hide details" : "Show details") { showDetails.toggle() }
                    if showDetails { Text(m.details).font(.caption.monospaced()).textSelection(.enabled) }
                }
            }
        }
    }

    private func button(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).disabled(m.busy)
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
    }

    private var password: some View { FieldRow(field: Field("Second router's password", "", .secret), text: $m.pass) }

    // --- Pages

    @ViewBuilder private var status: some View {
        Section { Note("A second OpenWrt router spreads your WiFi to more rooms. It connects to this router over encrypted WiFi, so no cable is needed between them, and your devices stay on one network.") }
        if let e = m.loadError {
            Text("Can't show the mesh").subtitle(e)
            Button("Try again") { Task { await m.refresh() } }
        } else if let x = m.mesh {
            let on = x["on"].bool, list = x["routers"].array
            Section {
                DotRow(!on ? .gray : x["up"].bool ? .green : .orange, !on ? "Mesh is off" : x["up"].bool ? "Mesh is on" : "Mesh is on, but not running",
                       on ? "5 GHz, channel \(x["channel"].string)" : "It's turned on when you add a router")
            }
            if !list.isEmpty {
                Section("Mesh routers") {
                    ForEach(list.indices, id: \.self) { i in node(list[i]) }
                }
            }
            if app.can("wifi") {
                button("Add a mesh router") { startAdding(on) }
                if on {
                    TapRow("Turn the mesh off", danger: true) {
                        let linked = list.contains { $0["linked"].bool }
                        ui.ask("Turn the mesh off?", (linked ? "The mesh routers lose their connection, and so do the devices on them. " : "") + "WiFi restarts for a few seconds.", "Turn off", danger: true) { m.turnOff() }
                    }.disabled(m.busy)
                }
            }
        } else { ProgressView() }
    }

    @ViewBuilder private func node(_ r: J) -> some View {
        let label = r["name"].text ?? "Router " + r["mac"].string, dbm = r["signal"].int, ip = r["ip"].string
        let word = dbm >= -60 ? "Strong" : dbm >= -70 ? "Good" : dbm >= -78 ? "Weak" : "Very weak"
        let info = r["linked"].bool ? "\(word) signal (\(dbm) dBm) · up to \(r["tx_mbit"].int) Mbit/s" : "Not connected"
        let row = DotRow(r["linked"].bool ? .green : .gray, label, info + (ip.isEmpty ? "" : "\n" + ip))
        if app.can("wifi") && !ip.isEmpty {
            Button { menu(r, label) } label: { row.foregroundStyle(Color.primary).multilineTextAlignment(.leading) }.disabled(m.busy)
        } else { row }
    }

    private func menu(_ r: J, _ label: String) {
        ui.choose(label, [Option("Put its own settings back", "It leaves the mesh and works as before"), Option("Remove from this list", "For a router you no longer use")]) { i in
            if i == 1 {
                ui.ask("Remove \(label)?", "Only this list changes, not the router.", "Remove") { m.remove(r["mac"].string) }
            } else {
                ui.form("Put \(label)'s settings back", [Field("Its password", "", .secret, needed: true)],
                        note: "It gets the address, WiFi and DHCP settings it had before the mesh. Make sure no cable connects the two routers: both may then give out addresses. This phone has to be on your home WiFi.", button: "Put back") { v in
                    m.leave(r, label, v[0])
                }
            }
        }
    }

    private func startAdding(_ on: Bool) {
        ui.form("Add a mesh router", [Field("Name, for example its room", m.name.isEmpty ? "Upstairs" : m.name), Field("New password for it", "", .secret, needed: true), Field("The same password again", "", .secret, needed: true)],
                note: "The second router gets this password. You need it to open that router's own settings later. Doorman sends it encrypted and doesn't save it.", button: "Next") { v in
            if v[1].count < 8 { app.show("The password needs at least 8 characters"); return }
            if v[1] != v[2] { app.show("The two passwords are different"); return }
            m.name = v[0].isEmpty ? "Upstairs" : String(v[0].prefix(40))
            m.pass = v[1]
            if on { m.prepareMain(on: true); return }
            ui.ask("Turn the mesh on?", "Your main router gets a WiFi package that can do mesh, and its 5 GHz WiFi gets a fixed channel.\n\nAll WiFi stops for about a minute: phones, TVs and cameras reconnect by themselves. If the WiFi doesn't come back, the router undoes the change itself.", "Turn on") { m.prepareMain(on: false) }
        }
    }

    @ViewBuilder private var auto: some View {
        Section("Prepare the second router") {
            Text("\(m.text("name")) needs OpenWrt, freshly installed or reset, and power. Its WiFi may be off.\n\nHave a network cable ready, but don't plug it in yet. If it's already between the two routers, unplug it.\n\nTap Start. The app tells you when to plug it in. Stay on your home WiFi.")
            if m.pass.isEmpty || !m.busy { FieldRow(field: Field("New password for the second router (at least 8 characters)", "", .secret), text: $m.pass) }
        }
        button("Start") { m.linkNode() }
        TapRow("It already has a password: set it up by hand") { m.byHand() }.disabled(m.busy)
        TapRow("Stop", danger: true) { if m.busy { m.closeLink(false) } else { cancel() } }
    }

    @ViewBuilder private var connect: some View {
        Section("Connect to the second router") {
            if !m.text("auto_why").isEmpty { Text("This goes by hand, because your main router can't do it over the cable: \(m.text("auto_why")).") }
            Text("Your main router is ready. Now:\n\n1. Switch the second router on, near the main one. It needs OpenWrt, its WiFi on, and a password set (in a browser: System, Administration).\n2. Connect this phone to the second router's WiFi. The iPhone may say it has no internet: stay connected.\n3. Type its address and password.\n\nIf it's already plugged into your home network with an address of its own, stay on your home WiFi and type that address.")
        }
        Section(footer: Text("The password is only used for this setup and is never saved.")) {
            FieldRow(field: Field("Second router's address", "", .address), text: $m.host)
            FieldRow(field: Field("User name"), text: $m.user)
            FieldRow(field: Field("Password", "", .secret), text: $m.pass)
            FieldRow(field: Field("Name in Doorman", hint: m.text("name")), text: $m.name)
        }
        button("Continue") { m.connect() }
        TapRow("Cancel", danger: true) { cancel() }.disabled(m.busy)
    }

    @ViewBuilder private var cable: some View {
        let prepared = J(m.plan)["auto"].bool && m.text("auto_why").isEmpty && !J(m.plan)["by_hand"].bool
        Section("Cable and home WiFi") {
            Text(prepared ? "The second router is prepared, its address is \(m.text("node_ip")). Leave the cable in and this phone on your home WiFi. It gets its mesh WiFi and your WiFi names now."
                : "The second router's address is now \(m.text("node_ip")).\n\n1. Plug a network cable from a LAN port of the main router into a LAN port of the second one. Not the WAN port.\n2. Connect this phone to your home WiFi again.\n3. Tap Continue.\n\nThe second router gets its mesh WiFi and your WiFi names over the cable. The cable is only needed for this.")
            if !m.busy { password }
        }
        button("Continue") { m.setUpNode() }
        TapRow("Start over", danger: true) { cancel() }.disabled(m.busy)
    }

    @ViewBuilder private var unplug: some View {
        Section("Unplug the cable") {
            Text("The two routers are linked over WiFi. Now unplug the cable between them.\n\nThe second router notices and joins your home network by itself, in about a minute. Keep this phone on your main router's WiFi until then.")
            if !m.busy { password }
        }
        button("It's unplugged") { m.waitJoined() }
        TapRow("Start over", danger: true) { cancel() }.disabled(m.busy)
    }

    @ViewBuilder private var done: some View {
        Section("Done") {
            Text("\(m.text("name")) is connected over the mesh. You can now move it where the WiFi was weak, at most one or two rooms from the main router. After moving it, give it two minutes to start.")
        }
        Section {
            Text("Never plug a cable between the two routers again").font(.headline)
                .subtitle("Cable and mesh together make a loop that can stop your whole network. The second router has protection against it, but don't rely on that.")
            Text("Updating its firmware").font(.headline).subtitle("Mesh needs the wpad-mesh package. Firmware without it cuts the second router off.")
            if !m.text("skipped").isEmpty { Text("Not copied").font(.headline).subtitle("These WiFi networks stay on the main router only: \(m.text("skipped"))") }
        }
        button("Close") { m.forget() }
    }

    private func cancel() {
        let changed = m.stage != .connect && m.stage != .auto
        ui.ask("Stop adding this router?", changed ? "The second router keeps what was set so far. To give it its old settings back, connect it with the cable again and choose \"Put its own settings back\" under Mesh WiFi, or reset it."
            : "Your main router keeps the mesh on. You can turn it off under Mesh WiFi.", "Stop", danger: true) { m.forget() }
    }
}
