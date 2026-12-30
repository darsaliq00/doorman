import Charts
import SwiftUI

// Data use: graph, usage hours, top sites, and the whole home's data page.

struct UsagePoint: Identifiable {
    let id: Int
    let time: Date
    let down: Double
    let up: Double
    var total: Double { down + up }
}

/// Bars per hour or per day; tapping one shows its numbers.
struct UsageSection: View {
    let history: J
    @Binding var daily: Bool
    @State private var picked: Int?

    private var points: [UsagePoint] {
        history[daily ? "days" : "hours"].array.enumerated().map { i, p in
            UsagePoint(id: i, time: Date(timeIntervalSince1970: p["t"].double), down: p["down"].double, up: p["up"].double)
        }
    }

    var body: some View {
        Section("Data use") {
            if history["error"].exists {
                Text("Update the router for graphs").subtitle("They need Doorman 3.7.0 or newer on the router.")
            } else if history["small"].bool {
                Text("No graphs on this router").subtitle("It has too little memory for them (small-router mode).")
            } else if !history["available"].bool {
                Text("Data isn't counted yet").subtitle("The router needs the package nlbwmon for it. You can install it from the Store.")
            } else {
                Picker("Time", selection: $daily) { Text("24 hours").tag(false); Text("30 days").tag(true) }
                    .pickerStyle(.segmented)
                    .onChange(of: daily) { _ in picked = nil }
                graph(points)
                if !daily, let today = history["days"].array.last {
                    Text("Today since midnight: \(formatBytes(today["down"].double + today["up"].double))").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func graph(_ list: [UsagePoint]) -> some View {
        let one = list.first { $0.id == picked }
        let down = one?.down ?? list.reduce(0) { $0 + $1.down }
        let up = one?.up ?? list.reduce(0) { $0 + $1.up }
        return VStack(alignment: .leading, spacing: 4) {
            Text(formatBytes(down + up)).font(.title2.bold().monospacedDigit())
            Text("\(one.map({ name($0) }) ?? (daily ? "Last 30 days" : "Last 24 hours")) · ↓ \(formatBytes(down)) ↑ \(formatBytes(up))")
                .font(.footnote).foregroundStyle(.secondary)
            UsageChart(points: list, hourly: !daily, picked: $picked).frame(height: 170).padding(.top, 6)
        }.padding(.vertical, 4)
    }

    private func name(_ p: UsagePoint) -> String {
        if daily { return p.time.formatted(.dateTime.weekday().day().month()) }
        let end = p.time.addingTimeInterval(3600)
        return p.time.formatted(.dateTime.weekday().hour().minute()) + " to " + end.formatted(date: .omitted, time: .shortened)
    }
}

struct UsageChart: View {
    let points: [UsagePoint]
    let hourly: Bool
    @Binding var picked: Int?

    /// A round step (1, 2 or 5 of KB, MB, GB) so that two steps cover the tallest bar.
    private var step: Double {
        let half = max(points.map(\.total).max() ?? 0, 2048) / 2
        let unit = pow(1024, floor(log(half) / log(1024)))
        let x = half / unit
        let p = pow(10, floor(log10(x)))
        let round = [1.0, 2.0, 5.0, 10.0].first { $0 * p >= x - 1e-9 } ?? 10
        return unit * p * round
    }

    var body: some View {
        let s = step
        Chart {
            ForEach(points) { p in
                bar(p, "Download", p.down)
                bar(p, "Upload", p.up)
            }
        }
        .chartForegroundStyleScale(["Download": Color.blue, "Upload": Color.teal])
        .chartYScale(domain: 0...(s * 2))
        .chartYAxis {
            AxisMarks(values: [0, s, s * 2]) { v in
                AxisGridLine()
                AxisValueLabel { Text(formatBytes(v.as(Double.self) ?? 0)) }
            }
        }
        .chartXAxis {
            if hourly {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            } else {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(Color.clear).contentShape(Rectangle())
                    .onTapGesture { at in tap(at, proxy, geo) }
            }
        }
    }

    private func bar(_ p: UsagePoint, _ kind: String, _ bytes: Double) -> some ChartContent {
        BarMark(x: .value("Time", p.time, unit: hourly ? .hour : .day), y: .value("Data", bytes))
            .foregroundStyle(by: .value("Kind", kind))
            .opacity(picked == nil || picked == p.id ? 1 : 0.35)
    }

    /// Picks the bar at the tap; the same bar again shows the total. Bars are drawn on the
    /// phone's own hours, which start half an hour off the router's in India, for example.
    private func tap(_ at: CGPoint, _ proxy: ChartProxy, _ geo: GeometryProxy) {
        guard let t = proxy.value(atX: at.x - geo[proxy.plotAreaFrame].origin.x, as: Date.self) else { return }
        let hit = points.first { Calendar.current.isDate($0.time, equalTo: t, toGranularity: hourly ? .hour : .day) }
        picked = hit?.id == picked ? nil : hit?.id
    }
}

/// Minutes online in each hour of the last 7 days.
struct HoursSection: View {
    let days: [J]

    var body: some View {
        if let today = days.last {
            Section(header: Text("Usage hours"), footer: Text("Darker means online for more of that hour. A phone on the WiFi counts as online while nobody uses it.")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Online today: " + text(today))
                    VStack(spacing: 3) {
                        ForEach(Array(days.enumerated()), id: \.offset) { _, d in line(d) }
                        HStack(spacing: 0) {
                            Text("").frame(width: 34)
                            ForEach([0, 6, 12, 18], id: \.self) { h in
                                Text(Clock.date("\(h):00").formatted(.dateTime.hour())).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.font(.caption2).foregroundStyle(.secondary)
                    }
                    .accessibilityHidden(true)
                }.padding(.vertical, 4)
            }
        }
    }

    private func line(_ d: J) -> some View {
        let minutes = d["hours"].array.map(\.double)
        let counted = d["hours"].exists
        return HStack(spacing: 2) {
            Text(Date(timeIntervalSince1970: d["t"].double).formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption2).foregroundStyle(.secondary).frame(width: 32, alignment: .leading)
            ForEach(0..<24, id: \.self) { h in
                RoundedRectangle(cornerRadius: 2)
                    .fill(shade(h < minutes.count ? minutes[h] : 0, counted))
                    .frame(maxWidth: .infinity).frame(height: 14)
            }
        }
    }

    private func shade(_ minutes: Double, _ counted: Bool) -> Color {
        if minutes > 0 { return Color.blue.opacity(0.25 + 0.75 * min(minutes / 60, 1)) }
        return Color.secondary.opacity(counted ? 0.14 : 0.05)
    }

    private func text(_ d: J) -> String {
        let m = Int(d["hours"].array.reduce(0) { $0 + $1.double })
        return m == 0 ? "not yet" : m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
}

/// Which sites and apps use the most data. The owner sees them, and people the owner allows to.
struct SitesSection: View {
    @EnvironmentObject var app: AppState
    let sites: J
    @State private var week = false
    @State private var ask = false

    var body: some View {
        if sites["allowed"].bool {
            Section(header: Text("Top sites and apps"), footer: Text(sites["on"].bool
                ? "Amounts are approximate. \"Other\" is traffic the router can't name, for example with private DNS or a VPN. Only the owner sees this, and people allowed to."
                : "Off until you turn it on.")) {
                if sites["on"].bool { list } else if sites["small"].bool {
                    Text("This router has too little memory for it (small-router mode).").foregroundStyle(.secondary)
                } else {
                    Button("Turn on") { ask = true }
                        .alert("Turn on top sites?", isPresented: $ask) {
                            Button("Turn on") { set(true) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("The router notes which sites and apps every device on your network uses, and how much data. Not the pages, searches or messages.\n\nOnly you, the owner, see it, and people you give the permission \"Sites people use\". It stays on the router for 7 days and is gone after a restart.\n\nTell the people who use your internet. In many places you have to.")
                        }
                }
            }
        }
    }

    @ViewBuilder private var list: some View {
        let rows = Array(sites[week ? "week" : "today"].array.prefix(12))
        let top = rows.map { total($0) }.max() ?? 1
        Picker("Time", selection: $week) { Text("Today").tag(false); Text("7 days").tag(true) }.pickerStyle(.segmented)
        if rows.isEmpty { Text("Nothing yet. It fills up as the internet is used.").foregroundStyle(.secondary) }
        ForEach(rows, id: \.["name"].string) { s in
            VStack(spacing: 4) {
                HStack {
                    Text(s["name"].string).lineLimit(1)
                    Spacer()
                    Text(formatBytes(total(s))).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressView(value: min(total(s) / max(top, 1), 1))
            }.padding(.vertical, 2)
        }
        Button("Turn off and delete", role: .destructive) { ask = true }
            .alert("Turn off top sites?", isPresented: $ask) {
                Button("Turn off and delete", role: .destructive) { set(false) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The router stops noting sites and deletes what it has, for every device.") }
    }

    private func total(_ s: J) -> Double { s["down"].double + s["up"].double }
    private func set(_ on: Bool) {
        app.act(on ? "Top sites is on" : "Top sites is off") { try await app.api.post("sites_set", ["on": on]) }
    }
}

/// The whole home: how much data, and which devices used the most.
struct DataView: View {
    @State private var daily = false
    struct Snap { let history: J; let devices: [Device] }

    var body: some View {
        Loader(load: { api in
            async let h = api.get("history")
            async let l = api.get("list")
            return Snap(history: try await h, devices: (try await l)["devices"].array.map(Device.init))
        }) { d in
            List {
                UsageSection(history: d.history, daily: $daily)
                let top = d.history[daily ? "top_month" : "top_today"].array
                if !top.isEmpty {
                    Section(daily ? "Devices, last 30 days" : "Devices today, since midnight") {
                        ForEach(top, id: \.["mac"].string) { row($0, d.devices) }
                    }
                }
                SitesSection(sites: d.history["sites"])
            }
        }
        .navigationTitle("Data use")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func row(_ o: J, _ devices: [Device]) -> some View {
        let mac = o["mac"].string
        let known = devices.first { $0.mac == mac }
        let text = HStack {
            Text(known?.label ?? mac).subtitle("↓ \(formatBytes(o["down"].double)) ↑ \(formatBytes(o["up"].double))")
            Spacer()
            Text(formatBytes(o["down"].double + o["up"].double)).foregroundStyle(.secondary).monospacedDigit()
        }
        if known == nil { text } else { NavigationLink { DeviceDetail(mac: mac) } label: { text } }
    }
}
