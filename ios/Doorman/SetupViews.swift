import SwiftUI
import AVFoundation
import Tsbridge

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @Environment(\.isPresented) private var presented
    @State private var signingIn = false
    @State private var edited: Router?
    @State private var removing: Router?

    var body: some View {
        Form {
            Section(header: Text("Routers"), footer: Text("Tap one to use it. The pencil changes its name, address and connection. Swipe left to remove it from this phone, swipe right to pause it: a paused router sends no alerts and is only asked for something while you look at it.")) {
                ForEach(app.routers) { r in
                    HStack {
                        Button { app.pick(r.id) } label: {
                            HStack {
                                Text(r.name).subtitle(r.url + (r.direct ? " · direct" : " · built-in Tailscale") + (r.isPaused ? " · paused" : ""))
                                Spacer()
                                if r.id == app.current?.id { Image(systemName: "checkmark") }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button { edited = r } label: { Image(systemName: "pencil") }.buttonStyle(.borderless).accessibilityLabel("Change \(r.name)")
                    }
                    // With swipe actions of its own a row gets no delete button by itself.
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { removing = r } label: { Label("Remove", systemImage: "trash") }.tint(.red)
                    }
                    .swipeActions(edge: .leading) {
                        Button { pause(r, !r.isPaused) } label: { Label(r.isPaused ? "Resume" : "Pause", systemImage: r.isPaused ? "play.fill" : "pause.fill") }.tint(r.isPaused ? Color.green : Color.orange)
                    }
                }
                NavigationLink("Add a router") { AddRouterView(first: false) }
            }
            Section(header: Text("Tailscale"), footer: Text("Doorman has Tailscale built in: it reaches your router over your own private tailnet from anywhere. Sign in with the same account as the router.")) {
                if Tailnet.joined {
                    Label("This phone is signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Sign out", role: .destructive) { Tailnet.reset(); app.reload += 1 }
                } else {
                    Button(signingIn ? "Waiting for the login…" : "Sign in with Tailscale") { Task { await TailscaleLogin.run(app) { signingIn = $0 } } }
                        .disabled(signingIn)
                }
            }
            Section {
                Link("Doorman on GitHub", destination: URL(string: "https://github.com/darsaliq00/doorman")!)
                LabeledContent("Version", value: Updates.mine)
            } footer: { Text("Based on Doorman by Mohammad Saliq. Free software under the GNU GPL v3 or later.") }
        }
        .navigationTitle("Settings")
        .toolbar { ToolbarItem(placement: .confirmationAction) { if presented { Button("Done") { dismiss() } } } }
        .sheet(item: $edited) { r in NavigationStack { EditRouterView(router: r) } }
        .alert("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { r in
            Button("Remove", role: .destructive) { app.remove(r.id); app.reload += 1 }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(EditRouterView.removeText) }
    }
}

extension SettingsView {
    fileprivate func pause(_ r: Router, _ on: Bool) {
        var x = r
        x.paused = on
        app.save(x)
        app.show(on ? "\(r.name) is paused" : "\(r.name) is watched again")
    }
}

/// The name, address and token of a router that's already in the app.
struct EditRouterView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let router: Router
    static let removeText = "The app forgets this router and its key. Doorman keeps running on the router; you can add it again later. Its settings backups saved in this app are deleted."
    @State private var removing = false
    @State private var working = false
    @State private var problem: String?
    @State private var name: String
    @State private var url: String
    @State private var token = ""
    @State private var direct: Bool
    @State private var paused: Bool

    init(router: Router) {
        self.router = router
        _name = State(initialValue: router.name)
        _url = State(initialValue: router.url)
        _direct = State(initialValue: router.direct)
        _paused = State(initialValue: router.isPaused)
    }

    var body: some View {
        Form {
            Section(footer: Text("Leave the token empty to keep the one you have. A new one: run doorman pair on the router.")) {
                FieldRow(field: Field("Name"), text: $name)
                FieldRow(field: Field("Address", "", .address, hint: "http://192.168.1.1:8099"), text: $url)
                FieldRow(field: Field("New token", "", .secret, hint: "Keep the old one"), text: $token)
            }
            Section(footer: Text("On: over this phone's own network, at home or with the Tailscale or VPN app you already use (then with the router's 100.x address). Off: over the Tailscale built into Doorman, from anywhere.")) {
                Toggle("Direct connection", isOn: $direct)
            }
            if Relay.port(router) != nil {
                Section(footer: Text("Reached through \(Relay.through(router, in: app.routers)?.name ?? "another router"). Its terminal and its own pages work at home only.")) {
                    Button(working ? "One moment…" : "Use it at home only") { relay { try await Relay.off(router, app) } }.disabled(working)
                }
            } else if !Relay.choices(router, app.routers).isEmpty {
                Section(footer: Text(Relay.text)) {
                    ForEach(Relay.choices(router, app.routers)) { m in
                        Button(working ? "One moment…" : "Away from home: reach it through \(m.name)") { relay { try await Relay.on(router, m, app) } }.disabled(working)
                    }
                }
            }
            Section(footer: Text("For a router you rarely need, or one that is switched off: no alerts, and it's only asked for something while you look at it.")) {
                Toggle("Paused", isOn: $paused)
            }
            Section(footer: Text("After a reset or new firmware the router has a new SSH key, and Doorman refuses to send it your password. Forget the old key only if that was you.")) {
                Button("Forget the router's SSH key") {
                    if let h = URL(string: router.url)?.host { RouterSsh.forget(h) }
                    app.show("Forgotten: the next setup asks the router again")
                }
            }
            Section { Button("Remove this router", role: .destructive) { removing = true } }
        }
        .alert("Remove \(router.name)?", isPresented: $removing) {
            Button("Remove", role: .destructive) { app.remove(router.id); app.reload += 1; dismiss() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(EditRouterView.removeText) }
        .alert("Didn't work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .formBar("Change router", ok: !name.trimmed.isEmpty && URL(string: url.trimmed)?.host != nil) {
            var r = router
            r.name = name.trimmed
            r.url = url.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !token.trimmed.isEmpty { r.token = token.trimmed }
            r.direct = direct
            r.paused = paused
            app.save(r)
            app.reload += 1
            return true
        }
    }

    private func relay(_ f: @escaping () async throws -> Void) {
        working = true
        Task {
            do { try await f(); app.reload += 1; app.show("Saved"); dismiss() } catch { problem = error.localizedDescription }
            working = false
        }
    }
}

enum TailscaleLogin {
    /// Open the Tailscale login page and wait (up to 10 min) until it's done.
    @MainActor static func run(_ app: AppState, busy: @escaping (Bool) -> Void) async -> Bool {
        busy(true); defer { busy(false) }
        do {
            let link = try await Tailnet.beginLogin()
            if link.isEmpty { return true }
            await UIApplication.shared.open(URL(string: link)!)
            for _ in 0..<200 {
                try await Task.sleep(nanoseconds: 3_000_000_000)
                if await Tailnet.loginDone() { app.show("Signed in with Tailscale"); app.reload += 1; return true }
            }
            app.show("Login not finished. Try again.")
        } catch { app.show("Couldn't start Tailscale: " + error.localizedDescription) }
        return false
    }
}

// MARK: - Adding a router

struct AddRouterView: View {
    @EnvironmentObject var app: AppState
    let first: Bool
    @State private var scanning = false
    @State private var manual = false
    @State private var name = "Home"
    @State private var url = ""
    @State private var token = ""
    @State private var direct = false
    @State private var status = ""

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "door.left.hand.closed").font(.system(size: 44)).foregroundStyle(.blue)
                    Text(first ? "Welcome to Doorman" : "Add a router").font(.title2.bold())
                    Text("Manage your OpenWrt router from your phone: approve new devices, WiFi, guest WiFi and more.").foregroundStyle(.secondary)
                }.padding(.vertical, 8)
            }
            Section(footer: Text("The easiest way, also when Doorman is already on the router. It installs or updates Doorman and connects the app. Be on the router's WiFi.")) {
                NavigationLink { InstallView() } label: { Label("Set up Doorman on a router (with its password)", systemImage: "wand.and.stars") }
            }
            Section(footer: Text("For the Tailscale or VPN app you already use on this phone (then with the router's 100.x address), or only at home. The app doesn't sign in to Tailscale itself then. Set this before you scan or type.")) {
                Toggle("Direct connection", isOn: $direct)
            }
            Section(header: Text("Doorman is already on the router"), footer: Text("Where the QR code comes from:\n• Doorman on another phone: Router, People, Invite someone.\n• The router's command line: run doorman pair. It shows the address and token too.\n\nKeep both private: they are a key to your router.")) {
                Button { scanning = true } label: { Label("Scan the router's QR code", systemImage: "qrcode.viewfinder") }
                Button { manual.toggle() } label: { Label("Type the address and token", systemImage: "keyboard") }
                if manual {
                    TextField("Name", text: $name)
                    TextField("Address, e.g. http://100.64.0.1:8099", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Connect") { Task { await connect() } }.disabled(url.isEmpty || token.isEmpty)
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(first ? "Doorman" : "Add a router")
        .sheet(isPresented: $scanning) {
            QRScanner { code in
                scanning = false
                guard let u = URLComponents(string: code), u.scheme == "doorman", u.host == "pair" else { status = "That QR code isn't from \"doorman pair\"."; return }
                let q = Dictionary(uniqueKeysWithValues: (u.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                url = q["u"] ?? ""; token = q["t"] ?? ""; if let n = q["n"], !n.isEmpty { name = n }
                if !url.contains("//100.") { direct = true }
                manual = true
                Task { await connect() }
            }.ignoresSafeArea()
        }
    }

    private func connect() async {
        let key = token.trimmingCharacters(in: .whitespaces), before = app.known(key)
        let r = Router(id: before?.id ?? AppState.newId(), name: before?.name ?? (name.isEmpty ? "Router" : name), url: url.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                       token: key, direct: direct, paused: before?.paused)
        if !direct && !Tailnet.joined {
            status = "First sign this phone in to Tailscale…"
            guard await TailscaleLogin.run(app, busy: { _ in }) else { status = "Tailscale sign-in didn't finish."; return }
        }
        status = "Contacting the router…"
        do {
            let l = try await Api(router: r, demo: false).get("list")
            app.save(r); app.pick(r.id)
            status = "Connected: \(l["devices"].array.count) devices."
        } catch { status = "Failed: " + error.localizedDescription }
    }
}

// MARK: - QR scanner

struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerVC { let v = ScannerVC(); v.found = found; return v }
    func updateUIViewController(_ vc: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var found: ((String) -> Void)?
        private let session = AVCaptureSession()
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam),
                  session.canAddInput(input) else {
                let l = UILabel(); l.text = "No camera available"; l.textColor = .white; l.frame = view.bounds; l.textAlignment = .center
                view.addSubview(l); return
            }
            session.addInput(input)
            let out = AVCaptureMetadataOutput()
            if session.canAddOutput(out) { session.addOutput(out); out.setMetadataObjectsDelegate(self, queue: .main); out.metadataObjectTypes = [.qr] }
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.frame = view.layer.bounds; preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
            DispatchQueue.global().async { self.session.startRunning() }
        }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); session.stopRunning() }
        func metadataOutput(_ o: AVCaptureMetadataOutput, didOutput objs: [AVMetadataObject], from c: AVCaptureConnection) {
            guard let s = (objs.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            session.stopRunning()
            found?(s); found = nil
        }
    }
}
