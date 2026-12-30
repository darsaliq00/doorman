import SwiftUI
import WebKit
import Tsbridge

/// Pages the router serves itself, shown in the app: its own settings (LuCI)
/// and AdGuard Home, already logged in.
struct RouterWebView: View {
    enum Page {
        case luci, adguard
        var title: String { self == .luci ? "Router settings" : "AdGuard Home" }
    }
    let page: Page
    @EnvironmentObject var app: AppState
    @StateObject private var web = WebModel()

    var body: some View {
        ZStack(alignment: .top) {
            WebHost(view: web.view).ignoresSafeArea(edges: .bottom)
            if web.loading { ProgressView().progressViewStyle(.linear) }
            if let e = web.problem {
                VStack(spacing: 12) {
                    Text("Can't open it").font(.headline)
                    Text(e).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try again") { Task { await web.open(page, app.api) } }.buttonStyle(.borderedProminent)
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .systemBackground))
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { web.view.goBack() } label: { Image(systemName: "chevron.backward.circle") }.disabled(!web.canGoBack).accessibilityLabel("Page before")
                Button { web.view.reload() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Load again")
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear { if !web.opened { Task { await web.open(page, app.api) } } }
        .onDisappear { web.close() }
    }
}

private struct WebHost: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

@MainActor
final class WebModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var problem: String?
    @Published var loading = false
    @Published var canGoBack = false
    private(set) var opened = false
    private var hosts: Set<String> = ["127.0.0.1"]
    private var overTailnet = false
    let view: WKWebView

    override init() {
        let c = WKWebViewConfiguration()
        // Logins are gone when the page closes.
        c.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: c)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func open(_ page: RouterWebView.Page, _ api: Api) async {
        opened = true
        problem = nil
        loading = true
        do {
            guard !api.demo, let r = api.router, let host = URL(string: r.url)?.host else { throw AppError("There is no router behind the demo") }
            if let near = try await Relay.near(r) { hosts.insert(near); try await direct(page, api, near); return }
            hosts.insert(host)
            if r.direct { try await direct(page, api, host) } else { try await tailnet(page, api, host) }
        } catch { problem = error.localizedDescription; loading = false }
    }

    private func tailnet(_ page: RouterWebView.Page, _ api: Api, _ host: String) async throws {
        try await Tailnet.ensureUp()
        overTailnet = true
        let way: (port: Int, secret: String)
        if page == .adguard {
            let g = try await api.post("adguard_web")
            way = try await TailnetProxy.start("\(host):\(g["port"].int)", auth: g["auth"].string)
        } else {
            // Older routers without this just show the login page.
            let sid = (try? await api.post("luci_session"))?["sid"].string ?? ""
            way = try await TailnetProxy.start(host + ":80", luci: sid)
        }
        view.load(URLRequest(url: URL(string: "http://127.0.0.1:\(way.port)/__dg_auth?k=\(way.secret)")!))
    }

    private func direct(_ page: RouterWebView.Page, _ api: Api, _ host: String) async throws {
        if page == .adguard {
            // AdGuard Home keeps its login in a cookie: log in once, hand it over.
            let g = try await api.post("adguard_web")
            let base = "http://\(host):\(g["port"].int)"
            if let c = try await adguardCookie(base, g["auth"].string) { await setCookie("agh_session", c, host, "/") }
            view.load(URLRequest(url: URL(string: base + "/")!))
        } else {
            let sid = (try? await api.post("luci_session"))?["sid"].string ?? ""
            if !sid.isEmpty { await setCookie("sysauth_http", sid, host, "/cgi-bin/luci/") }
            view.load(URLRequest(url: URL(string: "http://\(host)/cgi-bin/luci/")!))
        }
    }

    private func setCookie(_ name: String, _ value: String, _ host: String, _ path: String) async {
        guard let c = HTTPCookie(properties: [.name: name, .value: value, .domain: host, .path: path]) else { return }
        await view.configuration.websiteDataStore.httpCookieStore.setCookie(c)
    }

    private func adguardCookie(_ base: String, _ auth: String) async throws -> String? {
        guard auth.hasPrefix("Basic "), let d = Data(base64Encoded: String(auth.dropFirst(6))), let login = String(data: d, encoding: .utf8),
              let colon = login.firstIndex(of: ":") else { return nil }
        var req = URLRequest(url: URL(string: base + "/control/login")!, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["name": String(login[..<colon]), "password": String(login[login.index(after: colon)...])])
        let (_, answer) = try await URLSession(configuration: .ephemeral).data(for: req)
        guard let set = (answer as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie"), let at = set.range(of: "agh_session=") else { return nil }
        return String(set[at.upperBound...].prefix { $0 != ";" })
    }

    func close() {
        opened = false
        view.stopLoading()
        if overTailnet { TsbridgeStopProxy(); overTailnet = false }
    }

    // MARK: The web view asks

    /// Every page of the router stays here; links to other places open in Safari.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = action.request.url else { return .cancel }
        if u.scheme == "about" || u.scheme == "blob" || hosts.contains(u.host ?? "") { return .allow }
        if action.navigationType == .linkActivated && (u.scheme == "https" || u.scheme == "http") { _ = await UIApplication.shared.open(u) }
        return .cancel
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { loading = true }
    func webView(_ webView: WKWebView, didFinish n: WKNavigation!) { loading = false; canGoBack = webView.canGoBack }
    func webView(_ webView: WKWebView, didFail n: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: Error) { failed(error) }
    private func failed(_ e: Error) {
        loading = false
        // Another page was opened before this one was there.
        let c = (e as NSError).code
        if c != NSURLErrorCancelled && c != 102 { problem = e.localizedDescription }
    }

    /// A link that wants a window of its own opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url {
            if hosts.contains(u.host ?? "") { webView.load(action.request) } else { UIApplication.shared.open(u) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await say(message, cancel: false)
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await say(message, cancel: true)
    }
    private func say(_ text: String, cancel: Bool) async -> Bool {
        var top = view.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top else { return false }
        return await withCheckedContinuation { done in
            let a = UIAlertController(title: nil, message: text, preferredStyle: .alert)
            if cancel { a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) }) }
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            top.present(a, animated: true)
        }
    }
}
