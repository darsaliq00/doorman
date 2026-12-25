import SwiftUI

/// Made-up router answers for `-demo` (screenshots, and trying the app
/// without a router). Nothing here talks to a network.
enum Demo {
    static let kid = "5c:aa:fd:43:dd:04"

    static func answer(_ action: String, _ body: [String: Any]?) -> J {
        let now = Int(Date().timeIntervalSince1970)
        switch action {
        case "info":
            return J(["model": "OpenWrt One", "hostname": "OpenWrt", "firmware": "OpenWrt 25.12.6", "version": "25.12.6",
                      "uptime": 412_800, "temperature": 46,
                      "memory": ["total": 1_073_741_824, "available": 690_000_000],
                      "wan": ["up": true, "proto": "pppoe", "ip": "203.0.113.24", "uptime": 412_700],
                      "lan_ip": ["192.168.1.1/24"], "tailscale_ip": "100.64.0.1", "lights_on": true] as [String: Any])
        case "list":
            func d(_ mac: String, _ name: String, _ state: String, _ online: Bool, ip: String = "", paused: Bool = false) -> [String: Any] {
                var o: [String: Any] = ["mac": mac, "name": name, "hostname": "", "state": state, "online": online, "ip": ip, "paused": paused,
                                        "paused_now": paused, "last_seen": online ? now : now - 7200, "first_seen": now - 900_000,
                                        "speed": NSNull(), "presence": false, "blocks": ["apps": [String](), "sites": [String]()]]
                if mac == kid {
                    o["speed"] = ["down": 5000, "up": 2000, "on": true, "until": 0,
                                  "schedule": ["from": "20:00", "to": "23:00", "days": "1234567"]] as [String: Any]
                    o["day_limit"] = ["mb": 2048, "action": "pause"] as [String: Any]
                    o["profile"] = "p_1"; o["profile_name"] = "Sara"
                    o["blocks"] = ["apps": ["tiktok", "games"], "sites": ["reddit.com"]]
                }
                return o
            }
            return J(["enforce": true, "wifi_block": false, "offloading": false, "devices": [
                d("3c:22:fb:10:aa:01", "Ayaan's iPhone", "approved", true, ip: "192.168.1.120"),
                d("a4:83:e7:21:bb:02", "Living room TV", "approved", true, ip: "192.168.1.131"),
                d("f0:18:98:32:cc:03", "Work laptop", "approved", true, ip: "192.168.1.140"),
                d(kid, "Kids' tablet", "approved", true, ip: "192.168.1.152", paused: true),
                d("b8:27:eb:54:ee:05", "Printer", "approved", false),
                d("da:a1:19:65:ff:06", "", "pending", true, ip: "192.168.1.177"),
                d("00:1a:2b:76:00:07", "Old camera", "blocked", false),
            ]] as [String: Any])
        case "speed":
            return J(["bps": ["3c:22:fb:10:aa:01": ["down": 18_400_000, "up": 1_200_000],
                              "a4:83:e7:21:bb:02": ["down": 42_000_000, "up": 300_000]]])
        case "health":
            return J(["summary": ["isp_loss_pct": 0.2, "net_loss_pct": 0.4, "avg_ping": 18.6, "bad_minutes": 0, "alerting": false]])
        case "wifi":
            let c = (0..<5).map { _ in ["signal": -55] }
            return J(["radios": [["id": "radio0", "band": "2g", "channel": "6", "htmode": "HE20", "enabled": true],
                                 ["id": "radio1", "band": "5g", "channel": "36", "htmode": "HE80", "enabled": true]],
                      "networks": [["id": "default_radio0", "ssid": "Home", "radio": "radio0", "enabled": true, "clients": c, "encryption": "sae-mixed"],
                                   ["id": "default_radio1", "ssid": "Home-5G", "radio": "radio1", "enabled": true, "clients": c, "encryption": "sae-mixed"]],
                      "guest": ["exists": true, "enabled": false, "networks": [["id": "guest_radio0", "ssid": "Home-Guest", "clients": []]]]] as [String: Any])
        case "history":
            func point(_ t: Int, _ i: Int, _ size: Double) -> [String: Any] {
                let v = size * (0.25 + abs(sin(Double(i) * 0.7)) + (i % 5 == 0 ? 0.6 : 0))
                return ["t": t, "down": v, "up": v * 0.12]
            }
            let hour = now / 3600 * 3600
            let hours = (0..<24).map { point(hour - (23 - $0) * 3600, $0, 110_000_000) }
            let days = (0..<30).map { point(now - (29 - $0) * 86400, $0, 2_600_000_000) }
            func use(_ mac: String, _ down: Int) -> [String: Any] { ["mac": mac, "down": down, "up": down / 9] }
            let top = [use("a4:83:e7:21:bb:02", 2_950_000_000), use("3c:22:fb:10:aa:01", 1_100_000_000), use(kid, 640_000_000), use("f0:18:98:32:cc:03", 210_000_000)]
            func site(_ name: String, _ down: Int) -> [String: Any] { ["name": name, "down": down, "up": down / 20] }
            let sites = [site("YouTube", 402_000_000), site("Netflix", 131_000_000), site("Roblox", 58_000_000), site("Other", 24_000_000)]
            return J(["available": true, "hours": hours, "days": days, "since": "2026-11-20", "top_today": top, "top_month": top,
                      "sites": ["allowed": true, "on": true, "today": sites, "week": sites] as [String: Any]] as [String: Any])
        case "online":
            let days: [[String: Any]] = (0..<7).map { d in
                let hours: [Int] = (0..<24).map { h in
                    if d == 6 && h > 17 { return 0 }
                    return h >= 15 && h <= 20 ? 25 + (h * 7 + d * 13) % 36 : h == 7 ? 20 : 0
                }
                return ["t": now - (6 - d) * 86400, "hours": hours]
            }
            return J(["days": days])
        case "usage":
            return J(["available": true, "bytes": [kid: ["down": 11_800_000_000, "up": 900_000_000]]] as [String: Any])
        case "today":
            return J(["available": true, "devices": [kid: 704_000_000]] as [String: Any])
        case "family":
            let sara: [String: Any] = ["id": "p_1", "name": "Sara", "macs": [kid], "paused": true, "paused_now": true, "bonus_until": 0,
                                       "schedule": ["from": "21:30", "to": "07:00", "days": "12345"],
                                       "speed": ["down": 10000, "up": 10000, "on": true, "until": 0] as [String: Any],
                                       "blocks": ["apps": ["tiktok"], "sites": [String]()]]
            let ayaan: [String: Any] = ["id": "p_2", "name": "Ayaan", "macs": ["3c:22:fb:10:aa:01"], "paused": false, "paused_now": false, "bonus_until": 0,
                                        "schedule": NSNull(), "speed": NSNull(), "blocks": ["apps": [String](), "sites": [String]()]]
            return J(["profiles": [sara, ayaan], "ask": true, "requests": [["mac": kid, "minutes": 30, "time": now - 240] as [String: Any]],
                      "apps": ["youtube": "YouTube", "tiktok": "TikTok", "instagram": "Instagram", "games": "Games"]] as [String: Any])
        case "vpn":
            return J(["profiles": [["id": "dmvpn1", "name": "Netherlands", "on": true, "connected": true] as [String: Any]]])
        case "whoami":
            return J(["role": "owner", "name": "Owner", "router": "Home"])
        default:
            return J(["ok": true])
        }
    }
}

/// `-demo -page family` opens one page by itself, for screenshots.
struct DemoPage: View {
    let name: String

    nonisolated static var asked: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-page"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    var body: some View {
        switch name {
        case "device": DeviceDetail(mac: Demo.kid)
        case "usage": DemoUsage()
        case "family": FamilyView()
        case "profile": ProfileView(id: "p_1")
        case "data": DataView()
        case "speed": SpeedLimitForm(who: "Kids' tablet", now: SpeedCap(down: 5000, up: 2000, schedule: Schedule(from: "20:00", to: "23:00"))) { _, _ in }
        case "blocks": BlocksForm(who: "Sara", now: Blocks(apps: ["tiktok", "games"], sites: ["reddit.com"]),
                                  apps: Demo.answer("family", nil)["apps"]) { _ in }
        default: Text("No page called \(name)")
        }
    }
}

/// The lower half of a device's page, which a screenshot of the whole page doesn't reach.
private struct DemoUsage: View {
    @State private var daily = true
    var body: some View {
        List {
            UsageSection(history: Demo.answer("history", nil), daily: $daily)
            HoursSection(days: Demo.answer("online", nil)["days"].array)
            SitesSection(sites: Demo.answer("history", nil)["sites"])
        }
    }
}
