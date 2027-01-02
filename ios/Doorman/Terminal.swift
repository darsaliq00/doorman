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

/// One shell on the router, and what it showed.
@MainActor
final class TerminalTab: Identifiable {
    let number: Int
    let view: SwiftTerm.TerminalView
    let events = TerminalEvents()
    /// Its number in tsbridge/shell.go. 0: no shell (or ttyd).
    var shell = 0
    /// Something answers what is typed here.
    var open = false
    var reader: Task<Void, Never>?
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

    init(_ number: Int) {
        self.number = number
        view = SwiftTerm.TerminalView(frame: CGRect(x: 0, y: 0, width: 380, height: 500), font: UIFont.monospacedSystemFont(ofSize: TerminalSession.textSize, weight: .regular))
        view.nativeBackgroundColor = UIColor.black
        view.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        view.keyboardAppearance = .dark
        view.terminalDelegate = events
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

    func say(_ text: String) { view.feed(text: "\r\n[\(text)]\r\n") }
}

/// The connection to the router and its tabs. Over SSH every tab has a shell of its own on the same connection.
/// ttyd (a WebSocket) has only one. ttyd's messages start with one
/// character. To ttyd: "{" the login and size (once, first), "0" typed text,
/// "1" a new size. From ttyd: "0" output, others for its own web page.
@MainActor
final class TerminalSession: ObservableObject {
    enum State: Equatable { case connecting, open, ended }
    static let most = 6
    @Published private(set) var state = State.connecting
    @Published var problem: String?
    @Published private(set) var tabs: [TerminalTab] = []
    @Published private(set) var tab: TerminalTab
    private var socket: URLSessionWebSocketTask?
    private var work: Task<Void, Never>?
    private var ping: Task<Void, Never>?
    private var overTailnet = false
    private var ssh = false
    /// This connection was made after one broke, not asked for; and when.
    private var byItself = false
    private var openedAt = Date.distantPast
    /// The connection broke while the app wasn't on the screen.
    private var reconnectLater = false
    /// Opening a session and typing, in order; and waiting for what the router says.
    private static let writer = DispatchQueue(label: "terminal.write")
    private static let reader = DispatchQueue(label: "terminal.read", attributes: .concurrent)

    static var textSize: Double {
        get { let s = UserDefaults.standard.double(forKey: "terminal_size"); return s == 0 ? 12 : s }
        set { UserDefaults.standard.set(min(24, max(7, newValue)), forKey: "terminal_size") }
    }

    init() {
        let t = TerminalTab(1)
        tab = t
        add(t)
    }

    private func add(_ t: TerminalTab) {
        t.events.onSend = { [weak self, weak t] d in if let t { self?.write(t, 0x30, d) } }
        t.events.onSize = { [weak self, weak t] c, r in if let t { self?.resize(t, c, r) } }
        tabs.insert(t, at: tabs.filter { $0.number < t.number }.count)
    }

    func resizeText(_ by: Double) {
        TerminalSession.textSize += by
        for t in tabs { t.view.font = UIFont.monospacedSystemFont(ofSize: TerminalSession.textSize, weight: .regular) }
    }

    private func write(_ t: TerminalTab, _ kind: UInt8, _ data: [UInt8]) {
        guard t.open else { return }
        if ssh {
            if kind == 0x30 { let d = Data(data), id = t.shell; TerminalSession.writer.async { var e: NSError?; _ = TsbridgeShellWrite(id, d, &e) } }
            return
        }
        guard let s = socket else { return }
        s.send(.data(Data([kind] + data))) { _ in }
    }
    private func size(_ c: Int, _ r: Int) -> String { "\"columns\":\(c),\"rows\":\(r)" }
    private func resize(_ t: TerminalTab, _ c: Int, _ r: Int) {
        if ssh { let id = t.shell; if t.open { TerminalSession.writer.async { TsbridgeShellResize(id, c, r) } } }
        else { write(t, 0x31, Array("{\(size(c, r))}".utf8)) }
    }

    // MARK: Tabs

    func newTab(_ app: AppState) {
        if !app.api.demo && !(ssh && state == .open) {
            app.show(state == .open ? "With ttyd the router allows one terminal at a time" : "The terminal isn't connected")
            return
        }
        guard tabs.count < TerminalSession.most, let n = (1...TerminalSession.most).first(where: { n in !tabs.contains { $0.number == n } }) else {
            app.show("\(TerminalSession.most) tabs at most"); return
        }
        let t = TerminalTab(n)
        add(t)
        tab = t
        if app.api.demo { demo(t) } else { open(t, app) }
    }

    func show(_ t: TerminalTab) {
        tab = t
        // The view is on the screen a moment later.
        DispatchQueue.main.async { _ = t.view.becomeFirstResponder() }
    }

    func closeTab(_ t: TerminalTab) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0 === t }) else { return }
        stop(t)
        tabs.remove(at: i)
        if t === tab { show(tabs[min(i, tabs.count - 1)]) }
    }

    /// "Connect again": this tab only, while the others are still connected.
    func connectAgain(_ app: AppState) { if ssh && state == .open { open(tab, app) } else { connect(app) } }

    private func open(_ t: TerminalTab, _ app: AppState) {
        Task {
            do { try await start(t, app); show(t) } catch {
                // Asked for with a tap, so always a new connection.
                if ssh && state == .open && tabs.contains(where: { $0 === t }) { connect(app) }
            }
        }
    }

    /// End a tab's shell.
    private func stop(_ t: TerminalTab) {
        t.reader?.cancel(); t.reader = nil
        if t.shell != 0 { let id = t.shell; TerminalSession.writer.async { TsbridgeShellEnd(id) } }
        t.shell = 0
        t.open = false
        objectWillChange.send()
    }

    private func demo(_ t: TerminalTab) {
        t.view.feed(text: "BusyBox v1.37.0 built-in shell (ash)\r\n\r\n OpenWrt 25.12.6\r\n\r\nroot@OpenWrt:~# uptime\r\n 14:22:08 up 4 days, 18:40,  load average: 0.08, 0.05, 0.01\r\nroot@OpenWrt:~# ")
        t.open = true
    }

    // MARK: Connecting

    func connect(_ app: AppState) {
        close()
        state = .connecting
        problem = nil
        byItself = false
        let api = app.api
        if api.demo {
            demo(tab)
            state = .open
            return
        }
        work = Task {
            do { try await run(app) } catch {
                if Task.isCancelled { return }
                let why = error.localizedDescription
                if state == .open {
                    if socket?.closeCode == .normalClosure { end(nil) } else { lost(app, why) }
                } else { drop(); problem = why; state = .ended }
            }
        }
    }

    /// The connection broke: a new shell, by itself. Not for a connection that was itself made this way and broke at
    /// once: then another phone has opened the terminal, and the two would keep throwing each other out.
    private func lost(_ app: AppState, _ why: String) {
        if byItself && Date().timeIntervalSince(openedAt) < 30 { end(why); return }
        for t in tabs { t.say("The connection was lost. Connecting again...") }
        reconnect(app)
    }

    /// Back on the screen after the connection broke.
    func shown(_ app: AppState) { if reconnectLater { reconnect(app) } }

    private func reconnect(_ app: AppState) {
        close()
        state = .connecting
        if UIApplication.shared.applicationState != .active { reconnectLater = true; return }
        work = Task {
            var why = ""
            for wait: UInt64 in [0, 2, 4, 8, 15, 15] {
                do {
                    try await Task.sleep(nanoseconds: wait * 1_000_000_000)
                    byItself = true
                    try await run(app)
                    return
                } catch {
                    if Task.isCancelled { return }
                    why = error.localizedDescription
                    if state == .open { lost(app, why); return }
                    drop()
                }
            }
            end("Couldn't connect again: " + why)
        }
    }

    /// Over SSH this returns once every tab has a shell; with ttyd it stays until the end.
    private func run(_ app: AppState) async throws {
        let api = app.api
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
        if t["ssh"].bool { try await shells(t, host, direct, app); return }
        // ttyd takes one visitor.
        for x in tabs where x !== tab { closeTab(x) }
        let only = tab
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
        let term = only.view.getTerminal()
        // ttyd wants the login before anything else.
        let token = auth.hasPrefix("Basic ") ? String(auth.dropFirst(6)) : auth
        do {
            try await s.send(.data(Data("{\"AuthToken\":\"\(token)\",\(size(term.cols, term.rows))}".utf8)))
            handle(only, try await s.receive())
        } catch {
            if Task.isCancelled { throw error }
            throw AppError("The terminal started, but this phone can't reach port \(port) on the router. If you connect through your own VPN, allow that port there. (\(error.localizedDescription))")
        }
        state = .open
        openedAt = Date()
        only.open = true
        resize(only, term.cols, term.rows)
        _ = only.view.becomeFirstResponder()
        ping = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                s.sendPing { _ in }
            }
        }
        while !Task.isCancelled { handle(only, try await s.receive()) }
    }

    private func shells(_ t: J, _ host: String, _ direct: Bool, _ app: AppState) async throws {
        ssh = true
        let target = "\(host):\(t["port"].int)", user = t["user"].text ?? "root", keys = t["hostkeys"].strings.joined(separator: "\n")
        try await Tailnet.run(on: TerminalSession.writer) {
            var e: NSError?
            _ = TsbridgeShellConnect(target, direct, user, keys, &e)
            if let e { throw AppError(e.localizedDescription) }
        }
        try Task.checkCancellation()
        for x in tabs { try await start(x, app) }
        state = .open
        openedAt = Date()
        _ = tab.view.becomeFirstResponder()
    }

    /// A new shell for this tab, on the connection there is.
    private func start(_ t: TerminalTab, _ app: AppState) async throws {
        stop(t)
        let term = t.view.getTerminal(), c = term.cols, r = term.rows
        let id: Int = try await Tailnet.run(on: TerminalSession.writer) {
            var e: NSError?
            var id = 0
            _ = TsbridgeShellStart(c, r, &id, &e)
            if let e { throw AppError(e.localizedDescription) }
            return id
        }
        // Closed, or connected anew, while it started.
        if Task.isCancelled || !ssh || t.shell != 0 || !tabs.contains(where: { $0 === t }) {
            TerminalSession.writer.async { TsbridgeShellEnd(id) }
            throw CancellationError()
        }
        t.shell = id
        t.open = true
        objectWillChange.send()
        // The size can have changed since.
        resize(t, term.cols, term.rows)
        t.reader = Task { [weak self, weak t] in
            while true {
                let got: Result<Data, Error>
                do {
                    let d: Data = try await Tailnet.run(on: TerminalSession.reader) {
                        var e: NSError?
                        let d = TsbridgeShellRead(id, &e)
                        if let e { throw AppError(e.localizedDescription) }
                        return d ?? Data()
                    }
                    got = .success(d)
                } catch { got = .failure(error) }
                guard let self, let t, !Task.isCancelled, t.shell == id else { return }
                switch got {
                case .success(let d) where !d.isEmpty: t.view.feed(byteArray: [UInt8](d)[...])
                case .success: self.exited(t); return
                case .failure(let e): self.lost(app, e.localizedDescription); return
                }
            }
        }
    }

    /// "exit" in one of several: its tab goes too.
    private func exited(_ t: TerminalTab) {
        if tabs.count > 1 { closeTab(t) } else { stop(t); t.say("The session has ended.") }
    }

    private static let sockets: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()

    private func handle(_ t: TerminalTab, _ m: URLSessionWebSocketTask.Message) {
        let d: [UInt8]
        switch m {
        case .data(let x): d = [UInt8](x)
        case .string(let x): d = Array(x.utf8)
        @unknown default: return
        }
        if d.count > 1 && d[0] == 0x30 { t.view.feed(byteArray: d[1...]) }
    }

    private func end(_ why: String?) {
        state = .ended
        ping?.cancel()
        for t in tabs { stop(t); t.say("The session has ended.") }
        if let why, UIApplication.shared.applicationState == .active { problem = why }
    }

    /// End the session. The router ends the shell when its only visitor leaves.
    func close() {
        work?.cancel(); work = nil
        reconnectLater = false
        drop()
    }

    private func drop() {
        for t in tabs { t.reader?.cancel(); t.reader = nil; t.shell = 0; t.open = false }
        ping?.cancel(); ping = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        if ssh { TsbridgeShellClose(); ssh = false }
        if overTailnet { TsbridgeStopProxy(); overTailnet = false }
    }

    /// End this tab's session and start with an empty screen.
    func fresh(_ app: AppState) {
        // A full reset of the terminal, also of what was scrolled out of it.
        tab.view.feed(text: "\u{1b}c\u{1b}[H\u{1b}[2J\u{1b}[3J")
        connectAgain(app)
    }

    func leave(_ api: Api) {
        close()
        _ = tab.view.resignFirstResponder()
        if !api.demo { Task { try? await api.post("terminal_stop") } }
    }

    func paste() { if let s = UIPasteboard.general.string, !s.isEmpty { write(tab, 0x30, Array(s.replacingOccurrences(of: "\r\n", with: "\n").utf8)) } }
    func copy() { UIPasteboard.general.string = String(data: tab.view.getTerminal().getBufferAsData(), encoding: .utf8)?.trimmed }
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
    @Environment(\.scenePhase) private var phase

    /// Only with more than one tab: a phone has little height to spare.
    private var strip: some View {
        ScrollViewReader { reader in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(session.tabs) { t in
                    let on = t === session.tab
                    HStack(spacing: 10) {
                        Button("Shell \(t.number)") { session.show(t) }
                        Button { session.closeTab(t) } label: { Image(systemName: "xmark").font(.caption) }.accessibilityLabel("Close shell \(t.number)")
                    }
                    .font(.footnote).buttonStyle(.plain)
                    .foregroundStyle(on ? SwiftUI.Color.white : SwiftUI.Color.gray)
                    .padding(.horizontal, 14).frame(height: 40)
                    .background(on ? SwiftUI.Color.accentColor : SwiftUI.Color.clear)
                }
            }
        }
        .frame(height: 40)
        .onChange(of: session.tab.id) { t in reader.scrollTo(t) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if session.tabs.count > 1 { strip }
            if session.state == .connecting { ProgressView().progressViewStyle(.linear) }
            TerminalHost(view: session.tab.view).id(session.tab.id).padding(.horizontal, 4)
            if session.state == .ended || (session.state == .open && !session.tab.open) {
                Button("Connect again") { session.connectAgain(app) }.buttonStyle(.borderedProminent).padding(8)
            }
        }
        .background(SwiftUI.Color.black.ignoresSafeArea())
        .page("Terminal", ui)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { session.newTab(app) } label: { Image(systemName: "plus") }.accessibilityLabel("New tab")
            }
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
        .onChange(of: phase) { p in if p == .active { session.shown(app) } }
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
