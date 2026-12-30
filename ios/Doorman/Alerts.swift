import SwiftUI
import UserNotifications
import BackgroundTasks

/// The router's events as notifications. While the app is open it looks every
/// few seconds. While it's closed iOS lets it look now and then, when iOS
/// likes: instant alerts would need Apple's push service.
@MainActor
final class Alerts: ObservableObject {
    static let shared = Alerts()
    nonisolated static let task = "com.msinfotech.doorman.check"

    /// Alerts that can be turned off, with their titles.
    static let kinds: [(String, String)] = [
        ("new_device", "New device wants to join"),
        ("wan_down", "Internet down / back"),
        ("failover", "Switched to backup internet / back"),
        ("isp_loss", "ISP dropping packets"),
        ("unexpected_reboot", "Power cuts and unexpected restarts"),
        ("time_request", "A child asks for more time"),
        ("time_used", "A child's time is used up"),
        ("new_app", "A child uses a new app"),
        ("night_use", "A child is online late"),
        ("vpn_likely", "A child may be going around the rules"),
        ("presence", "A device came home or left"),
        ("weekly_report", "Weekly report on Sundays"),
        ("guest_password", "New guest WiFi password"),
        ("ddns", "Dynamic DNS changed"),
        ("temp_high", "Router running hot"),
        ("wan_ip", "Internet address changed"),
        ("login", "New SSH or LuCI login"),
        ("flash_low", "Router storage almost full"),
        ("firmware_available", "Firmware update available"),
        ("reverted", "Settings change undone"),
        ("guest_off", "Guest WiFi timer ended"),
        ("data_80", "Device used 80% of its data"),
        ("data_limit", "Device reached its data limit"),
        ("data_day_80", "Device used 80% of its daily data"),
        ("data_day_limit", "Device reached its daily data limit"),
        ("port_slow", "A cable or port got slow"),
        ("port_errors", "Cable errors"),
        ("port_drops", "A port keeps losing its link"),
        ("port_loop", "Loop on the switch"),
        ("dns_plain", "Encrypted DNS stopped / works again"),
        ("odd_upload", "A camera or smart device uploads far more than usual"),
        ("second_dhcp", "A second router hands out addresses"),
        ("port_closed", "A port that was open for a while closed"),
        ("download", "A download to the USB drive is done or failed"),
        ("visitor", "A visitor with a card came"),
        ("channel_moved", "WiFi moved to a quieter channel at night"),
        ("schedule", "Scheduled action ran"),
        ("selfcheck", "Problem found after an update"),
    ]

    @Published private(set) var on = UserDefaults.standard.bool(forKey: "alerts_on")
    @Published private(set) var muted = Set(UserDefaults.standard.stringArray(forKey: "alerts_muted") ?? [])

    func set(_ v: Bool, _ app: AppState) {
        if !v { on = false; UserDefaults.standard.set(false, forKey: "alerts_on"); return }
        Task {
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            if !ok { app.show("Allow notifications for Doorman in the iPhone's Settings first"); return }
            on = true
            UserDefaults.standard.set(true, forKey: "alerts_on")
            Alerts.plan()
        }
    }
    func mute(_ kind: String, _ off: Bool) {
        if off { muted.insert(kind) } else { muted.remove(kind) }
        UserDefaults.standard.set(Array(muted), forKey: "alerts_muted")
    }

    /// Kinds muted together with their "all clear" follow-up.
    static func key(_ kind: String) -> String {
        ["wan_up": "wan_down", "failback": "failover", "isp_ok": "isp_loss", "temp_ok": "temp_high", "dns_encrypted": "dns_plain", "came_home": "presence", "left_home": "presence", "app_used": "time_used"][kind] ?? kind
    }

    /// What happened since the last look. The first look only remembers where the list ends.
    func news(_ api: Api, _ router: String) async -> [(String, String, String)] {
        let store = "alerts_seen_" + router, seen = UserDefaults.standard.object(forKey: store) as? Int
        guard let r = try? await api.get("events", "since=\(seen ?? 0)"), r["seq"].exists else { return [] }
        let now = r["seq"].int
        if now != seen { UserDefaults.standard.set(now, forKey: store) }
        // A smaller number: the router started counting again.
        guard let seen, now > seen else { return [] }
        return r["events"].array.suffix(10).compactMap { e in
            let kind = e["kind"].string
            if muted.contains(Alerts.key(kind)) { return nil }
            return Alerts.describe(kind, e["data"]).map { (kind, $0.0, $0.1) }
        }
    }

    /// Ask iOS to wake the app in a while.
    nonisolated static func plan() {
        guard UserDefaults.standard.bool(forKey: "alerts_on") else { return }
        let r = BGAppRefreshTaskRequest(identifier: task)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Woken by iOS: look at every router, and say what's new.
    func background() async {
        Alerts.plan()
        guard on else { return }
        let routers = AppState.stored()
        for r in routers where !r.isPaused {
            for (kind, title, text) in await news(Api(router: r, demo: false), r.id) {
                let c = UNMutableNotificationContent()
                c.title = routers.count > 1 ? r.name + ": " + title : title
                c.body = text
                c.sound = .default
                c.threadIdentifier = Alerts.key(kind)
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            }
        }
    }

    // MARK: What the events say

    private static func port(_ d: J) -> String { d["name"].text ?? NetMap.portName(d["port"].string) }
    private static func who(_ d: J) -> String { d["name"].text ?? d["hostname"].text ?? d["mac"].string }
    private static func used(_ d: J, _ when: String) -> String { "\(formatBytes(d["used"].double)) of \(formatBytes(d["cap"].double)) \(when)." }

    /// Title and text for an event, or nil when it isn't an alert.
    static func describe(_ kind: String, _ d: J) -> (String, String)? {
        switch kind {
        case "new_device": return ("New device: " + who(d), "It waits for your OK, if your network is protected.")
        case "temp_over": return (who(d) + " waits again", "Its time was over. It has no internet until you approve it.")
        case "wan_down": return ("Internet is down", "Your router lost its internet connection.")
        case "wan_up": return ("Internet is back", "Your router is online again.")
        case "failover": return ("Using the backup internet", "The main connection has no internet, so the router switched over.")
        case "failback": return ("Back on the main internet", "The main connection works again.")
        case "isp_loss": return ("Your ISP is dropping packets", "\(max(d["isp_lost"].int, d["net_lost"].int)) of 60 pings lost in the last minute. Games and calls may stutter.")
        case "isp_ok": return ("Connection back to normal", "No more packet loss to your ISP.")
        case "selfcheck":
            let fixed = d["fixed"].strings, failed = d["failed"].strings
            let text = fixed.map { "Fixed: \($0)." } + failed.map { "Still wrong: \($0). Send diagnostics from Router, Diagnostics." }
            return (failed.isEmpty ? "Router fixed a problem after the update" : "Problem after the update", text.joined(separator: " "))
        case "reverted": return ("Settings change undone", "The router undid a change because the app couldn't confirm it.")
        case "guest_off": return ("Guest WiFi turned off", "Its timer ran out.")
        case "unexpected_reboot":
            if d["off"].int > 0 { return ("Router was off for about " + Clock.length(d["off"].int), Clock.span(d["from"].int, d["to"].int) + ". Probably a power cut, or someone pulled the plug.") }
            return ("Router restarted unexpectedly", "It started again without being told to: a short power cut, or it crashed.")
        case "time_request": return (who(d) + " asks for more time", "\(d["minutes"].int) more minutes of internet.")
        case "time_used": return (d["profile"].string + "'s time is used up", ScreenTime.text(d["minutes"].int) + " of internet today. Paused until midnight, unless you give extra time.")
        case "app_used": return (d["profile"].string + ": no more " + d["app"].string + " today", ScreenTime.text(d["minutes"].int) + " are used up. Blocked until midnight, unless you give extra time.")
        case "new_app": return (d["profile"].string + " uses " + d["app"].string, "For the first time since the alerts are on, on " + who(d) + ".")
        case "night_use": return (d["profile"].string + " is online late", who(d) + " is being used.")
        case "vpn_likely": return (d["profile"].string + " may be going around the rules", who(d) + (d["why"].string == "dns" ? " uses private DNS" : " seems to use a VPN") + ", so limits and blocked sites may not work on it.")
        case "came_home": return (who(d) + " came home", "Joined the network at \(Clock.time(d["at"].int)).")
        case "visitor": return ((d["name"].text ?? "A visitor") + (d["back"].bool ? " is back" : " is here"), "They joined the guest WiFi with their visitor card.")
        case "left_home": return (who(d) + " left", "Last seen on the network at \(Clock.time(d["at"].int)).")
        case "weekly_report": return ("Your network this week", "Open Router, Weekly report to see it.")
        case "guest_password": return ("Guest WiFi has a new password", "Open WiFi, Guest WiFi to show it to guests.")
        case "ddns": return (d["host"].string + " points to the new address", "Your internet address is now \(d["ip"].string).")
        case "temp_high": return ("Router is running hot", "\(d["celsius"].int) °C for 5 minutes. Make sure it has air around it.")
        case "temp_ok": return ("Router cooled down", "Temperature is back to normal (\(d["celsius"].int) °C).")
        case "wan_ip": return ("Internet address changed", "From \(d["old"].string) to \(d["new"].string)")
        case "login": return ("New \(d["via"].string == "luci" ? "LuCI" : "SSH") login", "\(d["user"].string) logged in from \(d["from"].string). If that wasn't you, change the router password.")
        case "flash_low": return ("Router storage almost full", "Only \(d["free_kb"].int) KB free. Remove packages you don't use.")
        case "firmware_available": return ("Firmware update available", "OpenWrt \(d["latest"].string) is out (you have \(d["current"].string)). Upgrade from Router, Firmware and backup.")
        case "data_80": return (who(d) + " used 80% of its data", used(d, "this month"))
        case "data_limit": return (who(d) + " reached its data limit", used(d, "this month") + (d["paused"].bool ? " Its internet is paused until next month (or until you resume it)." : ""))
        case "data_day_80": return (who(d) + " used 80% of today's data", used(d, "today"))
        case "data_day_limit": return (who(d) + " reached its daily data limit", used(d, "today") + (d["paused"].bool ? " Its internet is paused until midnight (or until you resume it)." : ""))
        case "port_slow": return ("\(port(d)) is only \(NetMap.speedName(d["speed"].int))", "It can do \(NetMap.speedName(d["could"].exists ? d["could"].int : 1000)). Often a bad cable or a loose plug.")
        case "port_errors": return ("Cable errors on " + port(d), "\(d["errors"].int) damaged packets in the last hour. Try another cable.")
        case "port_drops": return ("\(port(d)) keeps losing its link", "\(d["times"].int) times in \(d["minutes"].int) min. Often a loose plug or a bad cable.")
        case "port_loop": return ("Loop on " + port(d), "A cable leads back to the switch. Unplug it, or the whole network gets slow.")
        case "dns_plain": return ("Encrypted DNS doesn't answer", "The router asks \(d["provider"].string) without encryption until it is back.")
        case "dns_encrypted": return ("Encrypted DNS works again", "Lookups through \(d["provider"].string) are encrypted again.")
        case "odd_upload": return (who(d) + " uploads far more than usual", "\(formatBytes(d["used"].double)) today. Its biggest day in two weeks was \(formatBytes(d["usual"].double)). If that isn't you, block it and change its password.")
        case "download": return (d["ok"].bool ? "Download finished" : "Download failed", d["name"].string + (d["ok"].bool ? " is on the USB drive, in Downloads." : ": \(d["error"].string)."))
        case "port_closed": return ("Port \(d["port"].string) is closed again", "\(d["name"].text ?? "The port forward") was open for a while and closed by itself.")
        case "second_dhcp": return ("A second router hands out addresses", "\(d["name"].text ?? d["ip"].string) (\(d["mac"].string))" + (d["port"].text.map { " on " + $0 } ?? "") + ". Devices that join may get no internet. Unplug it, or see Router, Network guard.")
        case "channel_moved": return ("WiFi moved to channel \(d["to"].int)", "\(bandName(d["band"].string)): channel \(d["from"].int) had too many neighbours tonight.")
        case "channel_back": return ("WiFi stayed on its channel", "Channel \(d["to"].int) looked better, but the WiFi didn't come back there, so the router went back to \(d["from"].int).")
        case "schedule": return ("Scheduled: " + d["title"].string, "Done by the router's schedule.")
        default: return nil
        }
    }

    /// One line for "Recent" on Home.
    static func line(_ e: J) -> String {
        let kind = e["kind"].string, d = e["data"]
        switch kind {
        case "device_approved": return "Approved " + who(d)
        case "device_blocked": return "Blocked " + who(d)
        case "boot": return "Doorman started on the router"
        case "reboot": return "Router restart from the app"
        case "applied": return "Settings changed"
        case "confirmed": return "Settings change kept"
        case "protection": return d["on"].bool ? "Protection turned on" : "Protection turned off"
        case "speedtest": return "Speed test: \(formatBits(d["down_bps"].double)) down"
        case "daily_summary": return "Morning summary sent"
        case "taken_back": return "The router took back a change it tried"
        case "holiday": return d["on"].bool ? "Holiday mode turned on" : d["by_itself"].bool ? "Holiday mode is over" : "Holiday mode turned off"
        case "visitor": return (d["name"].text ?? "A visitor") + (d["back"].bool ? " came back" : " came, with a visitor card")
        case "holiday_blocked": return "Holiday mode blocked " + (d["hostname"].text ?? d["mac"].string)
        case "service": return "Program \(d["name"].string): \(d["action"].string)"
        case "lights": return d["on"].bool ? "Lights on" : "Lights off"
        case "wake": return "Woke " + who(d)
        case "bufferbloat": return "Lag test: grade " + d["grade"].string
        case "gamemode": return d["on"].bool ? "Game mode on" : "Game mode off"
        case "data_reset": return "New month: data count reset for " + who(d)
        default: return describe(kind, d)?.0 ?? kind.replacingOccurrences(of: "_", with: " ").capitalizedFirst
        }
    }
}

struct AlertsView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var alerts = Alerts.shared

    var body: some View {
        List {
            Section(footer: Text("iPhones don't let an app keep watching while it's closed. iOS wakes Doorman now and then, so an alert can come late, sometimes hours, and not at all after you swipe the app away. While Doorman is open it shows what happens right away. Routers you paused in Settings are left out.")) {
                SwitchRow("Alerts on this phone", "The router's news as notifications", on: alerts.on) { alerts.set($0, app) }
            }
            Section("Tell me about") {
                ForEach(Alerts.kinds.indices, id: \.self) { i in
                    let k = Alerts.kinds[i]
                    SwitchRow(k.1, on: !alerts.muted.contains(k.0)) { alerts.mute(k.0, !$0) }
                }
            }
        }
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
    }
}
