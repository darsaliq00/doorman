import SwiftUI
import SwiftTerm
import Tsbridge

// The router's command line, in a terminal of its own (SwiftTerm). The router
// starts an SSH server for this one session and lets in only a key made for it
// (tsbridge/shell.go). Routers whose SSH server is too old for that start a
// ttyd with a password used once.

/// What the terminal view tells the app; plain closures, so that the rest
/// doesn't depend on SwiftTerm.
final class TerminalEvents: NSObject, TerminalViewDelegate {
    var onSend: (([UInt8]) -> Void)?
    var onSize: ((Int, Int) -> Void)?
    var onLink: ((String) -> Void)?

    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { onSend?(Array(data)) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) { onSize?(newCols, newRows) }
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) { onLink?(link) }
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    // Programs on the router don't get to change what's copied on this phone.
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}

/// The connection to the router: SSH, or a WebSocket to ttyd. ttyd's messages start with one
/// character. To ttyd: "{" the login and size (once, first), "0" typed text,
/// "1" a new size. From ttyd: "0" output, others for its own web page.
@MainActor
final class TerminalSession: ObservableObject {
    enum State: Equatable { case connecting, open, ended }
    @Published private(set) var state = State.connecting
    @Published var problem: String?
    let view: SwiftTerm.TerminalView
    private let events = TerminalEvents()
    private var socket: URLSessionWebSocketTask?
    private var work: Task<Void, Never>?
    private var ping: Task<Void, Never>?
    private var overTailnet = false
    private var ssh = false
    /// Opening a session and typing, in order; and waiting for what the router says.
    private static let writer = DispatchQueue(label: "terminal.write")
    private static let reader = DispatchQueue(label: "terminal.read", attributes: .concurrent)

    static var textSize: Double {
        get { let s = UserDefaults.standard.double(forKey: "terminal_size"); return s == 0 ? 12 : s }
        set { UserDefaults.standard.set(min(24, max(7, newValue)), forKey: "terminal_size") }
    }

    init() {
        view = SwiftTerm.TerminalView(frame: CGRect(x: 0, y: 0, width: 380, height: 500), font: UIFont.monospacedSystemFont(ofSize: TerminalSession.textSize, weight: .regular))
        view.nativeBackgroundColor = UIColor.black
        view.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        view.keyboardAppearance = .dark
        view.terminalDelegate = events
        events.onSend = { [weak self] d in self?.write(0x30, d) }
        events.onSize = { [weak self] c, r in self?.resize(c, r) }
        events.onLink = { s in
            guard let u = URL(string: s), u.scheme == "https" || u.scheme == "http" else { return }
            UIApplication.shared.open(u)
        }
    }

    deinit {
        // The view's timer holds on to it otherwise.
        let v = view
        Task { @MainActor in v.updateUiClosed() }
    }

    func resizeText(_ by: Double) {
        TerminalSession.textSize += by
        view.font = UIFont.monospacedSystemFont(ofSize: TerminalSession.textSize, weight: .regular)
    }

    private func write(_ kind: UInt8, _ data: [UInt8]) {
        guard state == .open else { return }
        if ssh {
            if kind == 0x30 { let d = Data(data); TerminalSession.writer.async { var e: NSError?; _ = TsbridgeShellWrite(d, &e) } }
            return
        }
        guard let s = socket else { return }
        s.send(.data(Data([kind] + data))) { _ in }
    }
    private func size(_ c: Int, _ r: Int) -> String { "\"columns\":\(c),\"rows\":\(r)" }
    private func resize(_ c: Int, _ r: Int) {
        if ssh { if state == .open { TerminalSession.writer.async { TsbridgeShellResize(c, r) } } } else { write(0x31, Array("{\(size(c, r))}".utf8)) }
    }

    func connect(_ app: AppState) {
        close()
        state = .connecting
        problem = nil
        let api = app.api
        if api.demo {
            view.feed(text: "BusyBox v1.37.0 built-in shell (ash)\r\n\r\n OpenWrt 25.12.6\r\n\r\nroot@OpenWrt:~# uptime\r\n 14:22:08 up 4 days, 18:40,  load average: 0.08, 0.05, 0.01\r\nroot@OpenWrt:~# ")
            state = .open
            return
        }
        work = Task {
            do { try await run(api) } catch {
                if Task.isCancelled { return }
                let why = error.localizedDescription
                if state == .open { end(socket?.closeCode == .normalClosure ? nil : why) } else { problem = why; state = .ended }
            }
        }
    }

    private func run(_ api: Api) async throws {
        guard let r = api.router, let itsHost = URL(string: r.url)?.host else { throw AppError("No router set up yet") }
        if !r.direct { try await Tailnet.ensureUp() }
        // Reached through another router: the terminal isn't, so straight to it, at home.
        let near = try await Relay.near(r)
        let host = near ?? itsHost, direct = r.direct || near != nil
        let key: String = try await Tailnet.run(on: TerminalSession.writer) {
            var e: NSError?
            let k = TsbridgeShellKey(&e)
            if let e { throw AppError(e.localizedDescription) }
            return k
        }
        let t = try await api.post("terminal", ["key": key])
        try Task.checkCancellation()
        if t["ssh"].bool { try await shell(t, host, direct); return }
        let port = t["port"].int, auth = t["auth"].string
        var req: URLRequest
        if direct {
            req = URLRequest(url: URL(string: "ws://\(host):\(port)/ws")!, timeoutInterval: 20)
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        } else {
            // The app's own Tailscale has no sockets for iOS; its local proxy does the same (tsbridge/proxy.go).
            overTailnet = true
            let (local, secret) = try await TailnetProxy.start("\(host):\(port)", auth: auth)
            req = URLRequest(url: URL(string: "ws://127.0.0.1:\(local)/ws")!, timeoutInterval: 20)
            req.setValue("dg_proxy=" + secret, forHTTPHeaderField: "Cookie")
        }
        try Task.checkCancellation()
        req.setValue("tty", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let s = TerminalSession.sockets.webSocketTask(with: req)
        s.maximumMessageSize = 4 * 1024 * 1024
        socket = s
        s.resume()
        let term = view.getTerminal()
        // ttyd wants the login before anything else.
        let token = auth.hasPrefix("Basic ") ? String(auth.dropFirst(6)) : auth
        do {
            try await s.send(.data(Data("{\"AuthToken\":\"\(token)\",\(size(term.cols, term.rows))}".utf8)))
            handle(try await s.receive())
        } catch {
            if Task.isCancelled { throw error }
            throw AppError("The terminal started, but this phone can't reach port \(port) on the router. If you connect through your own VPN, allow that port there. (\(error.localizedDescription))")
        }
        state = .open
        resize(term.cols, term.rows)
        _ = view.becomeFirstResponder()
        ping = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                s.sendPing { _ in }
            }
        }
        while !Task.isCancelled { handle(try await s.receive()) }
    }

    private func shell(_ t: J, _ host: String, _ direct: Bool) async throws {
        ssh = true
        let term = view.getTerminal(), c = term.cols, r = term.rows
        let target = "\(host):\(t["port"].int)", user = t["user"].text ?? "root", keys = t["hostkeys"].strings.joined(separator: "\n")
        try await Tailnet.run(on: TerminalSession.writer) {
            var e: NSError?
            _ = TsbridgeShellOpen(target, direct, user, keys, c, r, &e)
            if let e { throw AppError(e.localizedDescription) }
        }
        try Task.checkCancellation()
        state = .open
        // The size can have changed since.
        resize(term.cols, term.rows)
        _ = view.becomeFirstResponder()
        while true {
            let d: Data = try await Tailnet.run(on: TerminalSession.reader) {
                var e: NSError?
                let d = TsbridgeShellRead(&e)
                if let e { throw AppError(e.localizedDescription) }
                return d ?? Data()
            }
            try Task.checkCancellation()
            if d.isEmpty { end(nil); return }
            view.feed(byteArray: [UInt8](d)[...])
        }
    }

    private static let sockets: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()

    private func handle(_ m: URLSessionWebSocketTask.Message) {
        let d: [UInt8]
        switch m {
        case .data(let x): d = [UInt8](x)
        case .string(let x): d = Array(x.utf8)
        @unknown default: return
        }
        if d.count > 1 && d[0] == 0x30 { view.feed(byteArray: d[1...]) }
    }

    private func end(_ why: String?) {
        state = .ended
        ping?.cancel()
        view.feed(text: "\r\n[The session has ended.]\r\n")
        if let why, UIApplication.shared.applicationState == .active { problem = why }
    }

    /// End the session. The router ends the shell when its only visitor leaves.
    func close() {
        work?.cancel(); work = nil
        ping?.cancel(); ping = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        if ssh { TsbridgeShellClose(); ssh = false }
        if overTailnet { TsbridgeStopProxy(); overTailnet = false }
    }

    /// End this session and start with an empty screen.
    func fresh(_ app: AppState) {
        close()
        // A full reset of the terminal, also of what was scrolled out of it.
        view.feed(text: "\u{1b}c\u{1b}[H\u{1b}[2J\u{1b}[3J")
        connect(app)
    }

    func leave(_ api: Api) {
        close()
        _ = view.resignFirstResponder()
        if !api.demo { Task { try? await api.post("terminal_stop") } }
    }

    func paste() { if let s = UIPasteboard.general.string, !s.isEmpty { write(0x30, Array(s.replacingOccurrences(of: "\r\n", with: "\n").utf8)) } }
    func copy() { UIPasteboard.general.string = String(data: view.getTerminal().getBufferAsData(), encoding: .utf8)?.trimmed }
}

/// The private way from this phone to a page on the router, over the built-in
/// Tailscale: a port on this phone, and the secret it asks for.
enum TailnetProxy {
    /// `luci`: the login session for the router's own pages.
    static func start(_ target: String, auth: String = "", luci: String? = nil) async throws -> (port: Int, secret: String) {
        let s: String = try await Tailnet.run {
            // One from before the phone slept may not answer any more.
            TsbridgeStopProxy()
            var e: NSError?
            let s = luci != nil ? TsbridgeStartProxy(target, luci, &e) : TsbridgeStartWeb(target, "/", auth, &e)
            if let e { throw AppError(e.localizedDescription) }
            return s
        }
        let p = s.split(separator: "|").map(String.init)
        guard p.count == 2, let port = Int(p[0]) else { throw AppError("The connection to the router didn't start") }
        return (port, p[1])
    }
}

private struct TerminalHost: UIViewRepresentable {
    let view: SwiftTerm.TerminalView
    func makeUIView(context: Context) -> SwiftTerm.TerminalView { view }
    func updateUIView(_ v: SwiftTerm.TerminalView, context: Context) {}
}

struct RouterTerminal: View {
    @EnvironmentObject var app: AppState
    @StateObject private var session = TerminalSession()
    @StateObject private var ui = Popups()
    @State private var started = false

    var body: some View {
        VStack(spacing: 0) {
            if session.state == .connecting { ProgressView().progressViewStyle(.linear) }
            TerminalHost(view: session.view).padding(.horizontal, 4)
            if session.state == .ended {
                Button("Connect again") { session.connect(app) }.buttonStyle(.borderedProminent).padding(8)
            }
        }
        .background(SwiftUI.Color.black.ignoresSafeArea())
        .page("Terminal", ui)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { session.paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    Button { session.copy(); app.show("Copied everything in the terminal") } label: { Label("Copy all", systemImage: "doc.on.doc") }
                    Button { session.resizeText(1) } label: { Label("Bigger text", systemImage: "textformat.size.larger") }
                    Button { session.resizeText(-1) } label: { Label("Smaller text", systemImage: "textformat.size.smaller") }
                    Button { session.fresh(app) } label: { Label("New session", systemImage: "plus.square") }
                    Button { session.connect(app) } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear { if !started { started = true; session.connect(app) } }
        .onDisappear { started = false; session.leave(app.api) }
        .onChange(of: session.problem) { p in
            guard let p else { return }
            if p.contains("needs ttyd") && app.can("software") {
                Task {
                    // An older Doorman on the router always wants ttyd; a newer one only when the router's SSH server is too old.
                    let have = (try? await app.api.get("agent_version"))?["installed"].string ?? ""
                    let old = !have.isEmpty && have.compare("4.8.0", options: .numeric) == .orderedAscending
                    ui.ask(old ? "Update Doorman on the router" : "The terminal needs ttyd",
                           old ? "This router has Doorman \(have). Since 4.8.0 the terminal needs nothing extra on OpenWrt 25.12 and newer, so update Doorman on the router first. Or install ttyd, a package of about 1 MB."
                               : "The SSH server on this router is too old for this, or missing. ttyd is a package of about 1 MB. It only runs while the terminal is open.",
                           old ? "Install ttyd" : "Install") {
                        PkgQueue.shared.run(app, "pkg_install", ["ttyd"], done: "Installed") { session.connect(app) }
                    }
                }
            } else { ui.info("Terminal", p) }
        }
    }
}
