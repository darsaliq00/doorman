import SwiftUI

struct RouterView: View {
    @EnvironmentObject var app: AppState
    @State private var reboot = false
    @State private var output: (title: String, text: String)?
    @State private var busy: String?

    var body: some View {
        List {
            Section("Diagnostics") {
                tool("Ping google.com", "ping") { try await app.api.post("ping", ["host": "google.com", "count": 4]) }
                tool("Traceroute to 1.1.1.1", "trace") { try await app.api.post("traceroute", ["host": "1.1.1.1"]) }
                tool("Speed test from the router", "speed") { try await app.api.post("speedtest", [:]) }
                tool("Lag under load test (about 40 s)", "bloat") { try await app.api.post("bloat_test", [:]) }
            }
            if app.role != "viewer" {
                Section {
                    Button("Restart WiFi") { app.act("WiFi restarting") { try await app.api.post("wifi_restart") } }
                    Button("Reboot router", role: .destructive) { reboot = true }
                }
            }
            Section(footer: Text("More router settings (interfaces, package store, AdGuard Home, firmware) are in the Android app for now.")) {}
        }
        .navigationTitle("Router")
        .confirmationDialog("Reboot the router?", isPresented: $reboot, titleVisibility: .visible) {
            Button("Reboot", role: .destructive) { app.act("Router restarting") { try await app.api.post("reboot") } }
        } message: { Text("The internet is off for about a minute.") }
        .sheet(isPresented: Binding(get: { output != nil }, set: { if !$0 { output = nil } })) {
            if let output {
                NavigationStack {
                    ScrollView { Text(output.text).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                        .navigationTitle(output.title).navigationBarTitleDisplayMode(.inline)
                }
            }
        }
    }

    private func tool(_ title: String, _ key: String, _ run: @escaping () async throws -> J) -> some View {
        Button {
            busy = key
            Task {
                do {
                    let r = try await run()
                    output = (title, pretty(r))
                } catch { app.show("Failed: " + error.localizedDescription) }
                busy = nil
            }
        } label: {
            HStack { Text(title); Spacer(); if busy == key { ProgressView() } }
        }.disabled(busy != nil)
    }

    /// Show the router's answer: its text output if it has one, otherwise the fields.
    private func pretty(_ j: J) -> String {
        for k in ["output", "text", "result"] where j[k].exists && !j[k].string.isEmpty { return j[k].string }
        if let d = try? JSONSerialization.data(withJSONObject: j.v ?? [:], options: [.prettyPrinted, .sortedKeys]) {
            return String(data: d, encoding: .utf8) ?? ""
        }
        return ""
    }
}
