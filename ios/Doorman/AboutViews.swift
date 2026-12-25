import SwiftUI

enum Links {
    static let discord = "https://discord.gg/4DKrTpKwc5"
    static let telegram = "https://t.me/+7fkhOTq1YRUyNWU1"
    static let india = "https://payments.cashfree.com/forms/supportdoorman"
    static let coffee = "https://buymeacoffee.com/darsaliq00"
    static let author = "https://github.com/darsaliq00"
    static let source = "https://github.com/darsaliq00/doorman"
    static let gpl = "https://www.gnu.org/licenses/gpl-3.0.html"
}

/// A row that opens a web page.
struct WebRow: View {
    let title: String
    var sub: String?
    let url: String
    init(_ title: String, _ sub: String? = nil, url: String) { self.title = title; self.sub = sub; self.url = url }
    var body: some View {
        Link(destination: URL(string: url)!) {
            HStack { Text(title).subtitle(sub).multilineTextAlignment(.leading); Spacer(); Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// The places where users help each other.
struct CommunitySection: View {
    var body: some View {
        Section("Community") {
            WebRow("Join the Discord", "The main place: help, ideas and news", url: Links.discord)
            WebRow("Telegram group", "Group chat", url: Links.telegram)
        }
    }
}

struct SupportView: View {
    var body: some View {
        List {
            Section(footer: Text("Doorman is free and open source, with no paid features and no ads. A small donation helps keep it going.")) {
                WebRow("India", "UPI, cards and netbanking, through Cashfree", url: Links.india)
                WebRow("Buy Me a Coffee", "Every other country: cards and more", url: Links.coffee)
            }
            CommunitySection()
        }
        .navigationTitle("Support Doorman")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutView: View {
    @StateObject private var ui = Popups()
    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "door.left.hand.closed").font(.system(size: 52)).foregroundStyle(Color.accentColor)
                    Text("Doorman").font(.title.bold())
                    Text("Version \(Updates.mine) for iPhone").foregroundStyle(.secondary)
                    Text("Manage your OpenWrt router from anywhere, privately.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            CommunitySection()
            Section("Made by") {
                WebRow("Mohammad Saliq", "github.com/darsaliq00", url: Links.author)
                LinkRow("Support Doorman", "Free and open source: UPI or cards in India, Buy Me a Coffee elsewhere") { SupportView() }
                WebRow("Source code", "github.com/darsaliq00/doorman", url: Links.source)
                WebRow("License: GPL-3.0-or-later", "Free software: you may change and share it; forks must stay open source and keep this author credit", url: Links.gpl)
            }
            Section(header: Text("Built with"), footer: Text("Written with help from Claude, Anthropic's AI assistant.")) {
                WebRow("Tailscale", "Private connection to your router (tsnet)", url: "https://tailscale.com")
                WebRow("OpenWrt", "The router firmware Doorman runs on", url: "https://openwrt.org")
                WebRow("SwiftTerm", "The terminal, by Miguel de Icaza", url: "https://github.com/migueldeicaza/SwiftTerm")
                TapRow("Open-source licenses", "The components Doorman uses") {
                    let u = Bundle.main.url(forResource: "licenses", withExtension: "txt")
                    ui.output("Licenses", u.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "The licence texts are at " + Links.source)
                }
            }
        }
        .page("About Doorman", ui)
    }
}

/// For a new router or a new user: internet, WiFi and devices, one step at a time.
struct QuickSetupView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        List {
            Section("What Doorman does") {
                Text("New devices wait for your OK before they get internet.")
                Text("Pause devices, set bedtimes and data limits, see who is online.")
                Text("WiFi, guest WiFi, ports, updates and router health in one place.")
                Text("Reach the router from anywhere through Tailscale.")
            }
            Section(header: Text("Three steps"), footer: Text("Until protection is on, every device still gets internet. Turn it on in Devices when the list looks right.")) {
                LinkRow("1. Internet connection", "Cable, PPPoE or WiFi", icon: "globe") { InternetView() }
                if app.can("wifi") { SlowRow("2. WiFi name and password", "The same for all your main WiFi networks") { try await wifi() } }
                TapRow("3. Approve your devices", "The phones, computers and TVs that belong in your home") { app.tab = 1 }
            }
        }
        .page("Quick setup", ui)
    }

    private func wifi() async throws {
        let nets = try await app.api.get("wifi")["networks"].array.filter { !$0["guest"].bool && $0["network"].string == "lan" && $0["enabled"].bool }
        guard let first = nets.first?["ssid"].string else { throw AppError("No WiFi network is turned on") }
        let names = Set(nets.map { $0["ssid"].string })
        ui.form("WiFi name and password", [Field("WiFi name", first, needed: true), Field("New password (empty: keep the old one)", "", .secret)],
                note: (names.count > 1 ? "Used for all \(nets.count) main WiFi networks (\(names.sorted().joined(separator: ", "))). " : "") + "Devices that know the old name or password will need the new one, this phone too.") { v in
            guard v[0].utf8.count <= 32, v[1].isEmpty || (8...63).contains(v[1].count) else { app.show("Name up to 32 characters, password 8 to 63"); return }
            if names.count == 1 && v[0] == first && v[1].isEmpty { return }
            app.act("WiFi saved") {
                for n in nets {
                    var b: [String: Any] = ["id": n["id"].string, "ssid": v[0]]
                    if !v[1].isEmpty { b["key"] = v[1] }
                    try await app.api.change("wifi_set", b)
                }
            }
        }
    }
}
