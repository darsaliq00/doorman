import SwiftUI

@main
struct DoormanApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            Root().environmentObject(app)
        }
    }
}

struct Root: View {
    @EnvironmentObject var app: AppState
    @State private var settings = false
    /// `-tab 2` opens on that tab (used for screenshots).
    @State private var tab: Int = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-tab"), i + 1 < a.count { return Int(a[i + 1]) ?? 0 }
        return 0
    }()

    var body: some View {
        Group {
            if app.demo, let page = DemoPage.asked {
                NavigationStack { DemoPage(name: page) }
            } else if app.routers.isEmpty {
                NavigationStack { AddRouterView(first: true) }
            } else {
                TabView(selection: $tab) {
                    page { HomeView() }.tabItem { Label("Home", systemImage: "house") }.tag(0)
                    page { DevicesView() }.tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }.tag(1)
                    page { WifiView() }.tabItem { Label("WiFi", systemImage: "wifi") }.tag(2)
                    page { RouterView() }.tabItem { Label("Router", systemImage: "wifi.router") }.tag(3)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let t = app.toast {
                Text(t).font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule()).padding(.bottom, 70)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: app.toast)
        .sheet(isPresented: $settings) { NavigationStack { SettingsView() } }
        .task(id: app.currentId) {
            if let w = try? await app.api.get("whoami") { app.role = w["role"].string.isEmpty ? "owner" : w["role"].string }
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
