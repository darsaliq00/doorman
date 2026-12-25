import SwiftUI

@main
struct DoormanApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            Root().environmentObject(app)
        }
        .backgroundTask(.appRefresh(Alerts.task)) { await Alerts.shared.background() }
    }
}

struct Root: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var look = Look.shared
    @State private var settings = false

    var body: some View {
        Group {
            if app.demo, let page = DemoPage.asked {
                NavigationStack { DemoPage(name: page) }
            } else if app.routers.isEmpty {
                NavigationStack { AddRouterView(first: true) }
            } else {
                TabView(selection: $app.tab) {
                    page { HomeView() }.tabItem { Label("Home", systemImage: "house") }.tag(0)
                    page { DevicesView() }.tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }.tag(1)
                    page { WifiView() }.tabItem { Label("WiFi", systemImage: "wifi") }.tag(2)
                    page { StoreView() }.tabItem { Label("Store", systemImage: "bag") }.tag(3)
                    page { RouterView() }.tabItem { Label("Router", systemImage: "wifi.router") }.tag(4)
                }
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let t = app.toast {
                    Text(t).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16)
                        .transition(.opacity)
                }
                PkgBar()
            }.padding(.bottom, 60)
        }
        .overlay { if look.snow && !app.demo && !app.routers.isEmpty { SnowView() } }
        .overlay { LockCover() }
        .accentColor(look.style.color)
        .tint(look.style.color)
        .animation(.default, value: app.toast)
        .sheet(isPresented: $settings) { NavigationStack { SettingsView() } }
        // Again after every reload: the owner can change what someone may do at any time.
        .task(id: "\(app.currentId)-\(app.reload)") { if !app.routers.isEmpty { await app.askRights() } }
        .task(id: app.currentId) {
            if app.routers.isEmpty { return }
            PkgQueue.shared.watch(app)
            try? await Updates.shared.check(app)
        }
        .task(id: "\(app.currentId) \(phase == .active)") { if phase == .active { await awake() } }
        .onAppear { look.apply() }
        .onChange(of: phase) { p in
            look.apply()
            if p == .active { Lock.shared.back() } else if p == .background { Lock.shared.left(); Alerts.plan() }
        }
    }

    /// While the app is open: the weekly backup when it's time, and the router's news as they happen.
    private func awake() async {
        guard let r = app.current, !app.demo else { return }
        let api = app.api
        await AutoBackup.ifDue(api, r.id)
        while !Task.isCancelled {
            let news = await Alerts.shared.news(api, r.id)
            if Task.isCancelled { return }
            if let last = news.last {
                app.show(last.1)
                // Someone waits for an answer: show them.
                if news.contains(where: { $0.0 == "new_device" || $0.0 == "time_request" }) { app.reload += 1 }
            }
            try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    /// Each tab: its own navigation, router switcher and settings button.
    private func page<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        NavigationStack {
            v().toolbar {
                ToolbarItem(placement: .principal) {
                    Menu {
                        ForEach(app.routers) { r in
                            Button { app.pick(r.id) } label: { Label(r.name, systemImage: r.id == app.current?.id ? "checkmark" : "wifi.router") }
                        }
                    } label: {
                        HStack(spacing: 4) { Text(app.current?.name ?? "Doorman").font(.headline); Image(systemName: "chevron.down").font(.caption) }
                            .foregroundStyle(.primary)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Loads a page's data when shown, on pull to refresh, and after changes.
struct Loader<T, Content: View>: View {
    @EnvironmentObject var app: AppState
    let load: (Api) async throws -> T
    @ViewBuilder let content: (T) -> Content
    @State private var value: T?
    @State private var error: String?

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(error.hasPrefix("Can't reach") ? "Can't reach the router" : "This page can't open").font(.headline)
                    Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try again") { Task { await fetch() } }.buttonStyle(.borderedProminent)
                }.padding()
            } else {
                ProgressView("Connecting to your router…")
            }
        }
        .task(id: "\(app.currentId)-\(app.reload)") { await fetch() }
        .refreshable { await fetch() }
    }

    private func fetch() async {
        do { value = try await load(app.api); error = nil } catch { if value == nil { self.error = error.localizedDescription } }
    }
}

extension View {
    /// A row with a title and grey subtitle.
    func subtitle(_ s: String?) -> some View { modifier(Sub(text: s)) }
}
private struct Sub: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            content
            if let text, !text.isEmpty { Text(text).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}
