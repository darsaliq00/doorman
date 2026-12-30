import SwiftUI

/// A page of the app: for the Router tab's menu, the search and the favourites on Home.
struct Place: Identifiable {
    let id: String
    let sub: String
    let icon: String
    /// More words the search finds it by.
    let words: String
    /// Any one of these permissions opens it (Rights). "owner" is only the owner; none is everyone.
    let needs: [String]
    let page: @MainActor () -> AnyView

    init<V: View>(_ title: String, _ sub: String, _ icon: String, _ words: String = "", needs: [String] = [], @ViewBuilder page: @escaping @MainActor () -> V) {
        id = title; self.sub = sub; self.icon = icon; self.words = words; self.needs = needs
        self.page = { AnyView(page()) }
    }
}

@MainActor
enum Places {
    static let internet: [Place] = [
        Place("Internet connection", "Cable, PPPoE or WiFi", "globe", "wan pppoe dhcp static isp cable access point reconnect redial") { InternetView() },
        Place("Backup internet", "Takes over when the main one fails", "arrow.triangle.branch", "failover dual wan second usb modem phone hotspot 4g 5g lte") { FailoverView() },
        Place("VPN", "WireGuard for chosen devices", "lock.shield", "wireguard tunnel privacy country kill switch") { VpnView() },
        Place("Dynamic DNS", "A name that leads to your home", "at", "ddns duckdns no-ip name address public ip") { DdnsView() },
        Place("DNS", "Cloudflare, Google or AdGuard, encrypted", "text.magnifyingglass", "1.1.1.1 8.8.8.8 doh https private lookups names resolver provider") { DnsView() },
        Place("Speed tests", "Results over time, a test every night", "gauge.with.dots.needle.67percent", "speedtest history graph automatic isp slow results") { SpeedsView() },
        Place("Lag under load", "Bufferbloat test and SQM", "timer", "bufferbloat grade test ping games calls sqm smart queue cake qos speed") { LagView() },
        Place("Outages", "When the internet was down, to show your ISP", "bolt.slash", "history down offline power cut isp report") { OutagesView() },
    ]
    static let ports = Place("Ports and cables", "What is plugged in where, and how fast", "cable.connector.horizontal", "lan port socket ethernet speed 100 mbps errors loop switch vlan mirror trunk uplink turn off blink name limit cameras") { PortsView() }
    static let home: [Place] = [
        ports,
        Place("DHCP and addresses", "Router address, fixed addresses", "number", "ip lan 192.168 netmask subnet dhcp range pool lease static reserve fixed") { LanView() },
        Place("Port forwarding", "Open a port to a device at home", "arrow.left.arrow.right", "open port nat game server") { ForwardsView() },
        Place("Networks", "Keep IoT, cameras, guests apart", "square.3.layers.3d", "vlan iot cameras separate subnet") { NetworksView() },
        Place("Cast between networks", "Chromecast, speakers, printers in another network", "airplayvideo", "chromecast airplay printer tv speaker iot mdns ssdp bonjour avahi reflector") { CastView() },
        Place("Smart plugs and lights", "Tasmota, Shelly and WLED, without a cloud", "lightbulb.led", "tasmota shelly wled bulb lamp socket outlet switch timer smart home iot") { SmartView() },
        Place("Interfaces", "Ports, bridges and VLANs", "cable.connector", "wan lan bridge port network restart vlan") { InterfacesView() },
        Place("Network guard", "Strange uploads, a second router", "shield.lefthalf.filled", "strange upload camera hacked smart device second router dhcp server rogue security") { GuardView() },
        Place("Holiday mode", "Guests off, new devices blocked, daily report", "beach.umbrella", "vacation away travel trip absent house empty") { HolidayView() },
        Place("Ad blocking", "Block ads and trackers with AdGuard Home", "hand.raised", "adblock adguard home dns ads trackers filter") { AdGuardView() },
    ]
    static let tools: [Place] = [
        Place("Terminal", "Command line on the router", "terminal", "ssh shell command line root console", needs: ["terminal"]) { RouterTerminal() },
        Place("Router settings (LuCI)", "Full OpenWrt settings", "slider.horizontal.3", "openwrt web advanced", needs: ["terminal"]) { RouterWebView(page: .luci) },
        Place("Diagnostics", "Ping, speed test, router check", "waveform.path.ecg", "ping traceroute speed test doctor bug report problem help send") { DiagnosticsView() },
        Place("System log", "What the router notes, with a search", "doc.text.magnifyingglass", "syslog logread messages errors warnings kernel events", needs: ["logs"]) { SystemLogView() },
        Place("Open port check", "Risky services on your devices, and ports open to the internet", "exclamationmark.shield", "security risky telnet scan cameras vulnerable", needs: ["tests", "logs"]) { PortCheckView() },
        Place("Schedules", "Restart, guest WiFi, lag test", "calendar.badge.clock", "weekly restart timer night automatic") { SchedulesView() },
        Place("Downloads", "The router saves files on its USB drive", "arrow.down.circle", "usb disk drive file link save fetch iso", needs: ["system"]) { LoadsView() },
        Place("Programs", "What runs on the router: start, stop, restart", "gearshape.2", "services start stop restart daemon init.d", needs: ["system"]) { ProgramsView() },
        Place("House sheet", "To print: WiFi with QR, what to do without internet", "printer", "print pdf guests babysitter wifi qr instructions emergency") { HouseSheetView() },
        Place("Split the internet bill", "Who pays how much, by data use", "chart.pie", "share cost money flatmates roommates pay per person data use") { BillView() },
        Place("Weekly report", "Data, devices and outages", "chart.bar.doc.horizontal", "sunday summary data devices outages") { WeeklyView() },
        Place("Activity log", "Who changed what, with undo", "clock.arrow.circlepath", "history who changed undo") { ActivityView() },
    ]
    static let router: [Place] = [
        Place("Firmware and backup", "OpenWrt updates, save, restore", "square.and.arrow.down.on.square", "upgrade openwrt version owut sysupgrade save restore file configuration") { FirmwareView() },
        Place("Lights and USB", "Router lights, share a USB drive", "lightbulb", "led colour brightness night port drive disk file sharing samba media tv dlna") { LightsView() },
        Place("People", "Who can use the app here", "person.2", "users admin helper viewer invite family share access permission role", needs: ["owner"]) { PeopleView() },
        Place("Doorman on the router", "Browser version, package, remove", "shippingbox", "web app computer pc laptop doorman.lan apk ipk uninstall delete") { OnRouterView() },
        Place("Quick setup", "Internet and WiFi, step by step", "wand.and.stars", "wizard start guide", needs: ["internet"]) { QuickSetupView() },
    ]
    static let app: [Place] = [
        Place("Theme", "Light, dark, colours, snow", "paintpalette", "mode night day pitch black oled colours colors look appearance style winter christmas") { LookView() },
        Place("Alerts", "The router's news as notifications", "bell", "notifications sound mute background") { AlertsView() },
        Place("Alerts sent by the router", "To ntfy, Telegram or Discord, also while this phone sleeps", "paperplane", "push webhook bot channel notifications", needs: ["system"]) { RouterAlertsView() },
        Place("Siri and Shortcuts", "Pause the kids, guest WiFi, game mode: by voice", "mic", "voice hey siri automation action button quick") { SiriView() },
        Place("App lock", "Face ID, Touch ID or passcode", "faceid", "fingerprint face pin security") { LockView() },
        Place("Routers and Tailscale", "Switch, add or change a router", "wifi.router", "settings token address connection switch add another sign in") { SettingsView() },
        Place("Check for updates", "App and router, from GitHub", "arrow.triangle.2.circlepath", "doorman new version upgrade") { UpdatesView() },
        Place("Support Doorman", "Free and open source", "heart", "donate coffee upi telegram discord chat group community") { SupportView() },
        Place("About Doorman", "Version, licenses", "info.circle", "version licenses what's new") { AboutView() },
    ]
    /// In other tabs, for the search and the favourites.
    private static let elsewhere: [Place] = [
        Place("Router status", "Processor, memory, storage, temperature", "gauge", "cpu ram disk hot uptime load busy health") { StatusView() },
        Place("Game mode", "Gaming devices go first", "gamecontroller", "gaming priority ping lag") { GameView() },
        Place("Network map", "Your network as a picture", "point.3.filled.connected.trianglepath.dotted", "picture graph connected") { NetMapPage() },
        Place("Family", "Profiles for the kids: bedtimes, limits, blocked apps", "figure.2.and.child.holdinghands", "parental control children kids bedtime profile block sites screen time limit safe search adult timeline alerts") { FamilyView() },
        Place("Data use", "How much each device used", "chart.bar", "traffic month history gb usage") { DataView() },
        Place("Guest WiFi", "For visitors: internet only", "person.2.wave.2", "visitors friends timer isolate login page captive portal password qr") { GuestView() },
        Place("Visitor cards", "A QR code for one visitor, that ends by itself", "timer", "guest pass passes voucher temporary password hours expire visitors", needs: ["guest"]) { WifiKeysView(guest: true) },
        Place("Passwords per person", "An own WiFi password for everyone", "person.2", "each user remove one psk family", needs: ["wifi"]) { WifiKeysView(guest: false) },
        Place("Copy WiFi to access points", "Same names and passwords on all routers", "square.on.square", "sync ap roaming", needs: ["wifi"]) { WifiCopyView() },
        Place("WiFi doctor", "Signal of every device", "stethoscope", "signal weak slow") { WifiDoctorView() },
        Place("House map", "The rooms of the walk test as a picture", "map", "floor plan rooms heatmap coverage access point where") { HouseMapView() },
        Place("WiFi radar", "Your devices, the way to the router, and the networks around", "dot.radiowaves.left.and.right", "device signal weak far near find router direction compass neighbours networks nearby") { RadarPage() },
        Place("Room radar", "Which room a phone is in, and who a stranger on your WiFi is", "person.fill.questionmark", "which room phone where locate stranger unknown device who intruder neighbour find teach", needs: ["owner"]) { RoomRadarView() },
        Place("WiFi walk test", "Measure every room with this phone", "figure.walk", "room signal strength speed dead spot coverage weak access point where") { WalkView() },
        Place("Best channel", "A quieter WiFi channel", "dial.low", "scan quiet interference neighbours slow", needs: ["wifi"]) { ChannelView() },
        Place("Mesh WiFi", "More range with a second router", "point.3.connected.trianglepath.dotted", "second router extender repeater range 802.11s node coverage") { MeshView() },
    ]

    static func all(_ app: AppState) -> [Place] {
        [internet, home, tools, router, Places.app, elsewhere].flatMap { $0 }.filter { mine($0, app) }
    }
    static func mine(_ p: Place, _ app: AppState) -> Bool { p.needs.isEmpty || app.rights.can(p.needs) }

    /// "Wi-Fi" and "WiFi" are the same. Words match from their start ("port" isn't in "report").
    private static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "wi-fi", with: "wifi").split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init)
    }
    static func find(_ q: String, _ app: AppState) -> [Place] {
        let asked = words(q)
        func hit(_ text: String) -> Bool { let hay = words(text); return asked.allSatisfy { w in hay.contains { $0.hasPrefix(w) } } }
        let found = all(app).filter { hit($0.id + " " + $0.sub + " " + $0.words) }
        return found.filter { hit($0.id) } + found.filter { !hit($0.id) }
    }
}

struct PlaceRow: View {
    let place: Place
    var sub: String?
    var body: some View { LinkRow(place.id, sub ?? place.sub, icon: place.icon) { place.page() } }
}

/// The Router tab: a menu, each line with how it stands now.
struct RouterView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var look = Look.shared
    @ObservedObject private var lock = Lock.shared
    @ObservedObject private var alerts = Alerts.shared
    @StateObject private var ui = Popups()
    @State private var query = ""
    @State private var status: J?
    @State private var lan: J?
    @State private var ads: J?
    @State private var lag: J?

    var body: some View {
        List {
            if query.trimmed.isEmpty { menu } else {
                let found = Places.find(query, app)
                if found.isEmpty { Text("Nothing found").subtitle("Try another word, such as \"password\" or \"port\".") }
                ForEach(found) { PlaceRow(place: $0) }
            }
        }
        .searchable(text: $query, prompt: "Search settings")
        .navigationTitle("Router")
        .popups(ui)
        .refreshable { await load() }
        .task(id: "\(app.currentId)-\(app.reload)") { await load() }
    }

    private func load() async {
        let api = app.api
        async let s = optional(api, "router_status")
        async let l = optional(api, "lan")
        async let a = optional(api, "adguard")
        async let b = optional(api, "bloat")
        (status, lan, ads, lag) = await (s, l, a, b)
        if let mode = status?["features"]["ports"]["mode"].text { app.isSwitch = mode == "switch" }
    }
    private func optional(_ api: Api, _ action: String) async -> J? {
        guard let r = try? await api.get(action), !r["error"].exists || r["installed"].exists else { return nil }
        return r
    }

    @ViewBuilder private var menu: some View {
        if let s = status { Section { NavigationLink { StatusView() } label: { StatusCard(s: s) } } }
        if app.isSwitch {
            group("This switch", [Places.ports])
            group("Tools", Places.tools.filter { $0.id != "Weekly report" })
            group("This router", Places.router.filter { $0.id != "Quick setup" })
        } else {
            group("Internet", Places.internet)
            group("Home network", Places.home)
            group("Tools", Places.tools)
            group("This router", Places.router)
        }
        if app.can("restart") {
            Section {
                TapRow("Restart the router", "The internet is off for about a minute", danger: true) { app.askReboot(ui) }
            }
        }
        group("This app", Places.app)
        CommunitySection()
    }

    private func group(_ title: String, _ list: [Place]) -> some View {
        Section(title) { ForEach(list.filter { Places.mine($0, app) }) { PlaceRow(place: $0, sub: now($0.id)) } }
    }

    /// How it stands now, or nil for the usual line.
    private func now(_ id: String) -> String? {
        let on = status?["features"]
        switch id {
        case "Internet connection":
            guard let w = status?["wan"], w.exists else { return nil }
            return w["up"].bool ? "\(protocolName(w["proto"].string)) · up \(formatDuration(w["uptime"].int))" : "No connection"
        case "Backup internet":
            guard let f = on?["failover"], f.exists else { return nil }
            if !f["on"].bool { return "Off" }
            return f["active"].string == "backup" ? "In use now: the main one is down" : f["ready"].bool ? "On, ready" : "On, but it doesn't answer"
        case "VPN":
            guard let v = on?["vpn"], v.exists else { return nil }
            if v["count"].int == 0 { return "None" }
            if v["on"].int == 0 { return "Off" }
            return v["devices"].int == 0 ? "On, no devices use it" : plural(v["devices"].int, "device") + (v["connected"].int == 0 ? " · not connected" : "")
        case "Dynamic DNS":
            guard let d = on?["ddns"], d.exists else { return nil }
            return !d["on"].bool ? "Off" : d["error"].exists ? "Problem: tap to see it" : d["host"].text ?? "On"
        case "DNS":
            guard let d = on?["dns"], d.exists else { return nil }
            return DnsView.summary(d)
        case "Speed tests":
            guard let t = on?["speed_test"], t.exists else { return nil }
            return SpeedsView.summary(t)
        case "Ports and cables":
            guard let p = on?["ports"], p.exists else { return nil }
            return PortsView.summary(p)
        case "Lag under load":
            guard let b = lag else { return nil }
            let sqm = b["sqm"]["configured"].bool && b["sqm"]["enabled"].bool
            return (b["none"].bool ? "Not tested yet" : "Grade " + b["grade"].string) + (sqm ? " · SQM on" : " · SQM off")
        case "DHCP and addresses": return lan.map { "\($0["ipaddr"].string) · \($0["fixed"].array.count) fixed" }
        case "Port forwarding":
            guard let f = lan?["forwards"].array else { return nil }
            return f.isEmpty ? "No open ports" : "\(f.filter { $0["enabled"].bool }.count) of \(plural(f.count, "rule")) on"
        case "Networks":
            guard let n = on?["networks"], n.exists else { return nil }
            return n.int <= 1 ? "One, for everything" : "\(n.int), kept apart"
        case "Ad blocking": return ads.map { AdGuardView.summary($0) }
        case "Schedules":
            guard let n = on?["schedules"], n.exists else { return nil }
            return n.int == 0 ? "None on" : "\(n.int) on"
        case "Network guard": return on.flatMap { $0["watch"].exists ? GuardView.summary($0["watch"]) : nil }
        case "Cast between networks": return on.flatMap { CastView.summary($0["cast"]) }
        case "Holiday mode": return on.flatMap { HolidayView.summary($0["holiday"]) }
        case "People":
            guard let n = on?["people"], n.exists else { return nil }
            return n.int == 0 ? "Only you use the app here" : "You and \(n.int) more"
        case "Theme": return look.text
        case "Alerts": return alerts.on ? "On" : "Only when you open the app"
        case "App lock": return lock.mode.short
        default: return nil
        }
    }

    private func protocolName(_ p: String) -> String { ["pppoe": "PPPoE", "dhcp": "DHCP", "static": "Fixed address"][p] ?? (p.isEmpty ? "Connected" : p) }
}

extension AppState {
    func askReboot(_ ui: Popups) {
        ui.ask("Restart the router?", "The internet and WiFi are off for about a minute.", "Restart", danger: true) {
            self.act("The router is restarting") { try await self.api.post("reboot") }
        }
    }
}

/// The router in one look, on top of its tab.
struct StatusCard: View {
    let s: J
    var body: some View {
        let found = s["problems"].array, mem = s["memory"], disk = s["storage"]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(found.isEmpty ? Color.green : found.contains { $0["level"].string == "bad" } ? Color.red : Color.orange).frame(width: 12, height: 12)
                Text(found.isEmpty ? "All good" : found.count == 1 ? found[0]["title"].string : "\(found.count) things need a look").font(.headline)
            }
            HStack(alignment: .top, spacing: 14) {
                small("Processor", "\(s["cpu"].int)%", s["cpu"].double / 100)
                if mem["total"].double > 0 { small("Memory", "\(formatBytes(mem["available"].double)) free", 1 - mem["available"].double / mem["total"].double) }
                if disk["total"].double > 0 { small("Storage", "\(formatBytes(disk["free"].double)) free", 1 - disk["free"].double / disk["total"].double) }
            }
        }.padding(.vertical, 6)
    }
    private func small(_ name: String, _ value: String, _ part: Double) -> some View {
        let p = min(1, max(0.02, part))
        return VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            ProgressView(value: p).tint(p > 0.92 ? Color.red : p > 0.8 ? Color.orange : Color.accentColor)
            Text(value).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
