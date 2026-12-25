import SwiftUI

struct HomeView: View {
    @EnvironmentObject var app: AppState

    struct Snap { let info: J; let health: J; let speed: J; let enforce: Bool; let devices: [Device] }

    var body: some View {
        Loader(load: { api in
            async let i = api.get("info")
            async let h = api.get("health", "hours=24&minutes=10")
            async let s = api.get("speed")
            async let l = api.get("list")
            let list = try await l
            return Snap(info: try await i, health: (try? await h) ?? J(nil), speed: (try? await s) ?? J(nil),
                        enforce: list["enforce"].bool, devices: list["devices"].array.map(Device.init))
        }) { d in
            List {
                status(d)
                // With protection off new devices already have internet: nothing waits.
                let waiting = d.enforce ? d.devices.filter { $0.state == "pending" } : []
                if !waiting.isEmpty {
                    Section("Waiting for approval") {
                        ForEach(waiting) { dev in
                            HStack {
                                Text(dev.label).subtitle(dev.mac)
                                Spacer()
                                if app.role != "viewer" {
                                    Button("Block") { app.act("Blocked") { try await app.api.post("block", ["mac": dev.mac]) } }
                                        .buttonStyle(.bordered).tint(.red)
                                    Button("Approve") { app.act("Approved") { try await app.api.post("approve", ["mac": dev.mac]) } }
                                        .buttonStyle(.borderedProminent)
                                }
                            }
                        }
                    }
                }
                Section("Connection health · 24 h") {
                    let s = d.health["summary"]
                    LabeledContent("Packet loss to your ISP", value: String(format: "%.1f%%", s["isp_loss_pct"].double))
                    LabeledContent("Packet loss to the internet", value: String(format: "%.1f%%", s["net_loss_pct"].double))
                    LabeledContent("Average ping", value: String(format: "%.0f ms", s["avg_ping"].double))
                    if s["alerting"].bool { Label("Your ISP is dropping packets right now", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section("Router") {
                    LabeledContent("Model", value: d.info["model"].string)
                    LabeledContent("Firmware", value: d.info["firmware"].string)
                    LabeledContent("Running for", value: formatDuration(d.info["uptime"].int))
                    if d.info["temperature"].exists { LabeledContent("Temperature", value: "\(d.info["temperature"].int) °C") }
                    let m = d.info["memory"]
                    if m["total"].double > 0 {
                        LabeledContent("Memory free", value: "\(formatBytes(m["available"].double)) of \(formatBytes(m["total"].double))")
                    }
                }
            }
        }
        .navigationTitle("Home")
    }

    @ViewBuilder private func status(_ d: Snap) -> some View {
        let wan = d.info["wan"]
        let rates = d.speed["bps"].dict.values
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(wan["up"].bool ? "Online" : "Internet down")
                    .font(.largeTitle.bold()).foregroundStyle(wan["up"].bool ? .green : .red)
                Text("↓ \(formatBits(rates.reduce(0) { $0 + $1["down"].double }))   ↑ \(formatBits(rates.reduce(0) { $0 + $1["up"].double }))")
                    .font(.title3.monospacedDigit())
                HStack(spacing: 16) {
                    Label("\(d.devices.filter(\.online).count) online", systemImage: "circle.fill").foregroundStyle(.green)
                    Label("\(d.devices.count) known", systemImage: "laptopcomputer")
                }.font(.callout).foregroundStyle(.secondary)
                if wan["ip"].exists { Text("\(wan["proto"].string.uppercased()) · \(wan["ip"].string)").font(.footnote).foregroundStyle(.secondary) }
            }.padding(.vertical, 6)
        }
    }
}
