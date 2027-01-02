import SwiftUI

/// Made-up router answers for `-demo` (screenshots, and trying the app
/// without a router). Nothing here talks to a network.
enum Demo {
    static let kid = "5c:aa:fd:43:dd:04"
    /// A phone that changed its MAC, and its entry from before.
    static let newPhone = "da:a1:19:65:ff:06"
    static let oldPhone = "7a:0c:4e:18:d2:91"
    static let rooms = [WalkRoom(name: "Living room", signal: -48, band: "5 GHz", mbps: 612), WalkRoom(name: "Kitchen", signal: -63, band: "5 GHz", mbps: 288, before: "-71 dBm · 74 Mbps · 5 GHz", beforeSignal: -71),
                        WalkRoom(name: "Bedroom", signal: -78, band: "2.4 GHz", mbps: 11)]
    static let plan = HousePlan(boxes: ["Living room": PlanBox(x: 0, y: 0, w: 4, h: 3), "Kitchen": PlanBox(x: 0, y: 3, w: 3, h: 3), "Bedroom": PlanBox(x: 3, y: 3, w: 3, h: 3)], routerX: 3.2, routerY: 1.9)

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
                                        "speed": NSNull(), "kind": NSNull(), "hints": NSNull(), "presence": false, "only": false, "same_as": NSNull(), "blocks": ["apps": [String](), "sites": [String]()]]
                if mac == newPhone {
                    o["hostname"] = "Galaxy-A54"; o["same_as"] = oldPhone; o["first_seen"] = now - 600
                }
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
                d(newPhone, "", "pending", true, ip: "192.168.1.177"),
                d(oldPhone, "Sara's phone", "approved", false),
                d("00:1a:2b:76:00:07", "Old camera", "blocked", false),
            ]] as [String: Any])
        case "speed":
            return J(["bps": ["3c:22:fb:10:aa:01": ["down": 18_400_000, "up": 1_200_000],
                              "a4:83:e7:21:bb:02": ["down": 42_000_000, "up": 300_000]]])
        case "health":
            let minutes: [[String: Any]] = (0..<180).map { i in
                let wave: Double = 3 * abs(sin(Double(i) * 0.31)), jump: Double = i % 47 == 0 ? 22 : 0
                let ping: Double = 17 + wave + jump, lost: Int = i == 71 || i == 72 ? 5 : 0
                return ["time": now - (180 - i) * 60, "net": ["avg": ping, "max": ping * 1.6, "lost": lost] as [String: Any], "isp": ["lost": lost]]
            }
            return J(["minutes": minutes, "summary": ["minutes": 1440, "isp_minutes": 1440, "net_minutes": 1440, "isp_loss_pct": 0.2, "net_loss_pct": 0.4, "avg_ping": 18.6,
                                                      "bad_minutes": 2, "alerting": false] as [String: Any]] as [String: Any])
        case "wifi":
            let c = (0..<5).map { _ in ["signal": -55] }
            return J(["radios": [["id": "radio0", "band": "2g", "channel": "6", "htmode": "HE20", "enabled": true],
                                 ["id": "radio1", "band": "5g", "channel": "36", "htmode": "HE80", "enabled": true]],
                      "networks": [["id": "default_radio0", "ssid": "Home", "radio": "radio0", "enabled": true, "clients": c, "encryption": "sae-mixed"],
                                   ["id": "default_radio1", "ssid": "Home-5G", "radio": "radio1", "enabled": true, "clients": c, "encryption": "sae-mixed"]],
                      "guest": ["exists": true, "enabled": false, "networks": [["id": "guest_radio0", "ssid": "Home-Guest", "clients": []]]], "stamp": "a1"] as [String: Any])
        case "history":
            func point(_ t: Int, _ i: Int, _ size: Double) -> [String: Any] {
                let wave: Double = abs(sin(Double(i) * 0.7)), peak: Double = i % 5 == 0 ? 0.6 : 0
                let v: Double = size * (0.25 + wave + peak)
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
                    if h >= 15 && h <= 20 { return 25 + (h * 7 + d * 13) % 36 }
                    return h == 7 ? 20 : 0
                }
                return ["t": now - (6 - d) * 86400, "hours": hours]
            }
            return J(["days": days])
        case "usage":
            return J(["available": true, "bytes": [kid: ["down": 11_800_000_000, "up": 900_000_000]]] as [String: Any])
        case "wifikeys":
            func key(_ id: String, _ name: String, _ hours: Int, _ devices: [String]) -> [String: Any] {
                ["id": id, "name": name, "until": hours > 0 ? now + hours * 3600 : 0, "made": now - 86_400, "key": "maple-river-42", "devices": devices.map { ["name": $0] }]
            }
            let plumber = key("k3", "Plumber", 4, ["Plumber's phone"]).merging(["hours": 0, "came": now - 2700, "seen": now, "here": true] as [String: Any]) { $1 }
            let anna = key("k4", "Anna", 0, []).merging(["hours": 24, "came": 0, "seen": 0, "here": false] as [String: Any]) { $1 }
            let past: [[String: Any]] = [["id": "k0", "name": "Grandma", "came": now - 180_000, "left": now - 160_000, "devices": ["iPad"]]]
            return J(["home": ["on": true, "why": "", "ssid": "Home", "enabled": true, "wpa3": false, "bands": [["band": "2g", "ssid": "Home", "enabled": true] as [String: Any], ["band": "5g", "ssid": "Home-5G", "enabled": true] as [String: Any]], "list": [key("k1", "Sara", 0, ["Sara's phone"]), key("k2", "Sam", 0, [])]] as [String: Any],
                      "guest": ["on": true, "why": "", "ssid": "Home-Guest", "enabled": true, "wpa3": false, "list": [plumber, anna], "from_first": true, "past": past] as [String: Any]] as [String: Any])
        case "wifi_profile":
            return J(["networks": [["band": "2g", "ssid": "Home"], ["band": "5g", "ssid": "Home-5G"]], "people": NSNull(), "stamp": "a1"] as [String: Any])
        case "today":
            return J(["available": true, "total": 5_120_000_000, "devices": [kid: 704_000_000]] as [String: Any])
        case "family":
            let sara: [String: Any] = ["id": "p_1", "name": "Sara", "macs": [kid], "paused": true, "paused_now": true, "bonus_until": 0, "homework_until": 0, "homework_youtube": false,
                                       "schedule": ["from": "21:30", "to": "07:00", "days": "12345"],
                                       "speed": ["down": 10000, "up": 10000, "on": true, "until": 0] as [String: Any],
                                       "time": ["minutes": 180, "apps": [["what": "youtube", "title": "YouTube", "minutes": 60, "used": 42] as [String: Any]], "watch": true, "from": "22:00", "to": "06:00"] as [String: Any],
                                       "used": 95, "safe": true, "adult": true, "timeline": true, "over": ["time": false, "apps": [String]()] as [String: Any],
                                       "blocks": ["apps": ["tiktok"], "sites": [String]()] as [String: Any]]
            let ayaan: [String: Any] = ["id": "p_2", "name": "Ayaan", "macs": ["3c:22:fb:10:aa:01"], "paused": false, "paused_now": false, "bonus_until": 0,
                                        "schedule": NSNull(), "speed": NSNull(), "blocks": ["apps": [String](), "sites": [String]()]]
            return J(["profiles": [sara, ayaan], "ask": true, "requests": [["mac": kid, "minutes": 30, "time": now - 240] as [String: Any]],
                      "apps": ["youtube": "YouTube", "tiktok": "TikTok", "instagram": "Instagram", "games": "Games"]] as [String: Any])
        case "vpn":
            return J(["installed": true, "mode": "devices",
                      "profiles": [["id": "dmvpn1", "name": "Netherlands", "server": "nl.example.net:51820", "devices": 1, "on": true, "connected": true,
                                    "down": 1_800_000_000, "up": 120_000_000] as [String: Any]]] as [String: Any])
        case "whoami":
            return J(["role": "owner", "name": "Owner", "router": "Home"])
        default:
            return J(more(action, now) ?? ["ok": true])
        }
    }
}

extension Demo {
    /// The answers for the Home, Store and Router tabs' pages.
    private static func more(_ action: String, _ now: Int) -> [String: Any]? {
        let phone = "3c:22:fb:10:aa:01", tv = "a4:83:e7:21:bb:02", laptop = "f0:18:98:32:cc:03", new = "da:a1:19:65:ff:06"
        switch action {
        case "netmap":
            func wifi(_ band: String, _ signal: Int) -> [String: Any] { ["via": "wifi", "band": band, "signal": signal] }
            let links: [String: Any] = [phone: wifi("5g", -48), tv: ["via": "wired", "port": "lan2"], laptop: ["via": "wifi", "band": "5g", "signal": -57, "under": "02:00:00:00:00:22"] as [String: Any],
                                        kid: ["via": "mesh", "node": "02:00:00:00:00:11"], new: wifi("2g", -66)]
            let upstairs: [String: Any] = ["mac": "02:00:00:00:00:11", "name": "Upstairs", "ip": "192.168.1.2", "linked": true, "signal": -61]
            let office: [String: Any] = ["mac": "02:00:00:00:00:22", "name": "Office", "kind": "ap", "linked": true, "port": "lan3", "speed": 1000]
            return ["links": links, "nodes": [upstairs, office], "ports": ["lan2": ["speed": 1000], "lan3": ["speed": 1000]], "mode": "router"]
        case "jacks":
            func jack(_ id: String, _ title: String, _ speed: Int, _ more: [String: Any] = [:]) -> [String: Any] {
                let base: [String: Any] = ["id": id, "title": title, "name": "", "on": true, "up": speed > 0, "speed": speed, "rx": 310_000_000, "tx": 5_200_000_000, "errors": 0, "drops": 0, "job": "lan", "can_blink": true, "devices": [String]()]
                return base.merging(more) { _, b in b }
            }
            let slow: [String: Any] = ["level": "warn", "title": "Only 100 Mbps", "text": "Both ends can do 1000 Mbps. Often a bad cable or a loose plug."]
            func job(_ id: String, _ title: String, _ text: String) -> [String: Any] { ["id": id, "title": title, "text": text] }
            return ["kind": "dsa", "mode": "router", "can": ["off": true, "restart": true, "blink": true, "jobs": true], "uplink": "wan", "time": now, "switch": NSNull(),
                    "jobs": [job("lan", "Home", "The same network as your other devices"), job("guest", "Guest", "Internet only, not your other devices"), job("cameras", "Cameras, no internet", "You can watch them at home, but they cannot reach the internet")],
                    "ports": [jack("wan", "WAN", 2500, ["wan": true, "uplink": true, "job": NSNull()]), jack("lan1", "LAN 1", 0), jack("lan2", "TV", 1000, ["name": "TV", "devices": [tv]]),
                              jack("lan3", "LAN 3", 100, ["trouble": slow, "errors": 214]), jack("lan4", "Camera", 1000, ["name": "Camera", "job": "cameras"])]]
        case "dns":
            func dns(_ id: String, _ title: String, _ text: String) -> [String: Any] { ["id": id, "title": title, "text": text] }
            return ["via": "router", "provider": "cloudflare", "encrypted": true, "installed": true, "fallback": false, "isp": ["203.0.113.53"],
                    "providers": [dns("cloudflare", "Cloudflare", "Fast, keeps little"), dns("google", "Google", "Fast, everywhere"), dns("adguard", "AdGuard", "Also blocks ads and trackers")]]
        case "speeds":
            let tests: [[String: Any]] = (0..<24).map { i in
                let wave = sin(Double(i) * 1.3) * 40_000_000, dip = i == 15 ? 150_000_000.0 : 0
                return ["time": now - (24 - i) * 86_400, "down": 250_000_000 + wave - dip, "up": 92_000_000 + wave / 5, "ping": 12 + i % 4, "auto": true]
            }
            return ["on": true, "time": "04:10", "entries": tests, "megabytes": 33, "can": true, "upload_needs": NSNull()]
        case "push":
            let titles: [(String, String, Bool)] = [("internet", "Internet was down", true), ("new_device", "New device", true), ("reboot", "Power cuts and unexpected restarts", true),
                                                    ("temp", "Router running hot", true), ("login", "SSH or LuCI login", true), ("loss", "ISP dropping packets", false), ("presence", "A device came home or left", false)]
            let events: [[String: Any]] = titles.map { ["id": $0.0, "title": $0.1, "on": $0.2] }
            func service(_ id: String, _ title: String, _ needs: [String], _ optional: [String]) -> [String: Any] { ["id": id, "title": title, "needs": needs, "optional": optional] }
            let services = [service("ntfy", "ntfy", ["url"], ["token"]), service("telegram", "Telegram", ["token", "chat"], []),
                            service("discordbot", "Discord bot", ["token", "chat"], []), service("discord", "Discord", ["url"], []), service("webhook", "Another service (webhook)", ["url"], ["token"])]
            return ["on": true, "service": "ntfy", "has_url": true, "has_token": false, "has_chat": false, "where": "ntfy.sh", "events": events, "services": services,
                      "error": NSNull(), "waiting": 0, "last_ok": now - 3600]
        case "events":
            func e(_ ago: Int, _ kind: String, _ data: [String: Any]) -> [String: Any] { ["time": now - ago, "kind": kind, "data": data] }
            return ["seq": 41, "events": [e(9000, "speedtest", ["down_bps": 287_000_000]), e(5400, "isp_loss", ["isp_lost": 5, "net_lost": 5]),
                                          e(600, "new_device", ["name": "", "hostname": "Galaxy-A54", "mac": new])]]
        case "cast":
            return ["can": true, "why": NSNull(), "installed": true, "package": "udp-broadcast-relay-redux", "running": true,
                    "networks": [["name": "iot", "ssid": "Home-IoT", "guest": false, "on": true] as [String: Any], ["name": "guest", "ssid": "Home-Guest", "guest": true, "on": false] as [String: Any]]] as [String: Any]
        case "holiday":
            return ["on": true, "since": now - 190_000, "until": now + 500_000, "report": true, "guest": false, "stopped": [["mac": "7a:10:55:01:02:03", "name": "Galaxy-A54", "time": now - 40_000] as [String: Any]]]
        case "watch":
            let camera: [String: Any] = ["days": 14, "usual": 210_000_000, "today": 1_900_000_000, "odd": true], tv: [String: Any] = ["days": 14, "usual": 90_000_000, "today": 31_000_000, "odd": false]
            return ["odd": ["can": true, "small": false, "on": true, "need": 3, "macs": ["b8:27:eb:54:ee:05", "a4:83:e7:21:bb:02"], "devices": ["b8:27:eb:54:ee:05": camera, "a4:83:e7:21:bb:02": tv]] as [String: Any],
                    "dhcp": ["can": true, "why": NSNull(), "on": true, "time": now - 400, "error": NSNull(),
                             "found": [["mac": "c0:06:c3:11:22:33", "ip": "192.168.0.1", "name": "TP-Link", "port": "LAN 2", "ok": false] as [String: Any]]] as [String: Any]]
        case "services":
            func one(_ id: String, _ title: String, _ text: String, _ needed: Bool, _ runs: Bool) -> [String: Any] {
                ["id": id, "title": title, "text": text, "running": runs, "start": runs, "needed": needed, "warn": NSNull()]
            }
            return ["services": [one("adguardhome", "AdGuard Home", "Blocks ads", false, true), one("tailscale", "Tailscale", "Reaching the router from away", false, true),
                                 one("minidlna", "miniDLNA", "Films for the TV", false, false), one("dnsmasq", "dnsmasq", "Names and addresses", true, true), one("network", "Network", "Internet, ports and WiFi", true, true)]]
        case "night_channel": return ["on": true, "hour": 4, "looked": now - 30_000, "moves": [["time": now - 30_000, "band": "2g", "from": 1, "to": 11, "ok": true] as [String: Any]], "stay": [String]()]
        case "walk": return ["ip": "192.168.1.1", "code": "demo", "port": 8099]
        case "game": return ["on": true, "gamers": [laptop], "download_priority": true, "needs_sqm": ""]
        case "game_ping": return ["ping_ms": 19.4, "jitter_ms": 1.2, "lost": 0]
        case "router_status":
            let features: [String: Any] = ["failover": ["on": true, "ready": true, "active": "main"] as [String: Any], "vpn": ["count": 1, "on": 1, "devices": 1, "connected": 1],
                                           "ddns": ["on": true, "host": "home.example.org"] as [String: Any], "networks": 2, "schedules": 2, "people": 1,
                                           "ports": ["mode": "router", "count": 5, "up": 4, "trouble": 1] as [String: Any], "dns": ["via": "router", "provider": "cloudflare", "encrypted": true] as [String: Any],
                                           "speed_test": ["on": true, "last": ["down": 261_000_000]] as [String: Any]]
            func program(_ name: String, _ cpu: Double, _ memory: Double) -> [String: Any] { ["name": name, "cpu": cpu, "memory": memory] }
            let programs: [String: Any] = ["cpu": [program("uhttpd", 3.1, 9_000_000), program("tailscaled", 1.4, 48_000_000)], "memory": [program("tailscaled", 1.4, 48_000_000), program("uhttpd", 3.1, 9_000_000)]]
            return ["problems": [[String: Any]](), "model": "OpenWrt One", "firmware": "OpenWrt 25.12.6", "uptime": 412_800, "loads": [0.18, 0.12, 0.09], "cores": 2, "cpu": 7,
                    "memory": ["total": 1_073_741_824, "available": 690_000_000], "storage": ["total": 230_000_000, "free": 171_000_000], "connections": ["now": 640, "max": 65536],
                    "temperature": 46, "programs": programs, "features": features, "wan": ["up": true, "proto": "pppoe", "uptime": 412_700] as [String: Any]]
        case "internet":
            return ["online": true, "how": "cable", "wan": ["proto": "pppoe", "up": true, "address": "203.0.113.24", "via": "eth0"] as [String: Any], "wifi": ["on": false], "can_reconnect": true]
        case "lan":
            func rule(_ id: String, _ name: String, _ proto: String, _ ext: String, _ ip: String, _ port: String, _ on: Bool) -> [String: Any] {
                ["id": id, "name": name, "proto": proto, "ext_port": ext, "ip": ip, "port": port, "enabled": on, "until": id == "r1" ? now + 7000 : 0]
            }
            return ["open_for": true, "ipaddr": "192.168.1.1", "netmask": "255.255.255.0", "dhcp": ["enabled": true, "start": 100, "limit": 150, "leasetime": "12h"] as [String: Any],
                    "fixed": [["id": "f1", "name": "Printer", "mac": "b8:27:eb:54:ee:05", "ip": "192.168.1.10"]],
                    "forwards": [rule("r1", "Minecraft", "tcp udp", "25565", "192.168.1.140", "25565", true), rule("r2", "Camera", "tcp", "8443", "192.168.1.60", "443", false)]]
        case "bloat":
            func side(_ ms: Double, _ more: Double, _ bps: Double) -> [String: Any] { ["ms": ms, "increase_ms": more, "grade": "A", "bps": bps] }
            return ["grade": "A", "time": now - 86400, "idle_ms": 17.2, "down": side(24, 6.8, 287_000_000), "up": side(29, 11.8, 94_000_000), "note": "",
                    "sqm": ["installed": true, "configured": true, "enabled": true, "running": true, "interface": "pppoe-wan", "interface_ok": true, "download": 270_000, "upload": 88_000,
                            "missing": [String]()] as [String: Any]]
        case "bloat_history":
            func test(_ days: Int, _ grade: String, _ down: Double) -> [String: Any] { ["time": now - days * 86400, "grade": grade, "idle_ms": 17.0, "down_ms": down, "up_ms": down + 6] }
            return ["tests": [test(1, "A", 24), test(8, "B", 61), test(15, "D", 220)]]
        case "adguard":
            func count(_ name: String, _ n: Int) -> [String: Any] { ["name": name, "count": n] }
            return ["installed": true, "running": true, "connected": true, "wired": true, "login": true, "protection": true, "queries": 18_420, "blocked": 3_377, "dns_port": 5353,
                    "top_blocked": [count("ads.example.com", 812), count("metrics.example.net", 401)], "top_clients": [count("Living room TV", 6120), count("Ayaan's iPhone", 4210)],
                    "filters": [["name": "AdGuard DNS filter", "url": "https://example.com/filter.txt", "rules": 61_204, "enabled": true] as [String: Any]]]
        case "outages":
            func out(_ ago: Int, _ minutes: Int, _ cause: String) -> [String: Any] { ["start": now - ago, "end": now - ago + minutes * 60, "cause": cause] }
            let week: [String: Any] = ["count": 1, "seconds": 840, "off_count": 1, "off_seconds": 2400], month: [String: Any] = ["count": 3, "seconds": 5040, "off_count": 1, "off_seconds": 2400]
            let cycle: [String: Any] = ["every": 86_400, "count": 6, "last": now - 30_000, "next": now + 56_400, "scheduled": false]
            return ["on": true, "cycle": cycle, "week": week, "month": month, "entries": [out(90_000, 14, "isp"), out(260_000, 40, "power"), out(900_000, 38, "isp")]]
        case "weekly":
            func top(_ name: String, _ bytes: Double) -> [String: Any] { ["name": name, "bytes": bytes] }
            return ["counted": true, "down": 71_000_000_000, "up": 8_200_000_000, "top": [top("Living room TV", 38_000_000_000), top("Ayaan's iPhone", 14_000_000_000)],
                    "outages": ["on": true, "count": 1, "off_count": 1, "seconds": 840] as [String: Any], "new_devices": ["Galaxy-A54"], "avg_ping": 18.6,
                    "children": [["name": "Sara", "minutes": 840, "before": 960, "busiest": 19, "apps": [["name": "YouTube", "minutes": 310] as [String: Any]]] as [String: Any]]]
        case "timeline":
            func use(_ site: String, _ ago: Int, _ minutes: Int, _ mb: Double) -> [String: Any] {
                ["mac": kid, "site": site, "start": now - ago * 60, "end": now - (ago - minutes) * 60, "down": mb * 1_000_000, "up": mb * 40_000]
            }
            return ["on": true, "all": true, "small": false, "day": "2026-12-28", "today": "2026-12-28", "days": ["2026-12-28", "2026-12-27", "2026-12-25"], "more": false,
                    "items": [use("YouTube", 50, 42, 610), use("Instagram", 85, 20, 140), use("wikipedia.org", 120, 5, 3), use("Roblox", 200, 35, 88)]]
        case "ports":
            func port(_ n: Int, _ name: String, _ high: Bool, _ why: String) -> [String: Any] { ["port": n, "name": name, "high": high, "why": why] }
            return ["time": now - 3600, "checked": 6, "forwards": [["port": "25565", "device": "Work laptop"]],
                    "devices": [["name": "Old camera", "ip": "192.168.1.60", "ports": [port(23, "Telnet", true, "Passwords travel unencrypted. Turn Telnet off in the camera's settings.")]] as [String: Any]]]
        case "log":
            func did(_ id: Int, _ ago: Int, _ who: String, _ text: String, _ undo: Bool) -> [String: Any] { ["id": id, "time": now - ago, "who": who, "text": text, "can_undo": undo, "undone": false] }
            return ["entries": [did(3, 700, "Owner", "Approved Ayaan's iPhone", true), did(2, 5000, "Sam", "Paused Kids' tablet", true), did(1, 90_000, "Owner", "Restarted WiFi", false)]]
        case "firmware":
            return ["available": true, "current": "25.12.5", "latest": "25.12.6", "up_to_date": false, "kept_count": 14, "kept": ["tailscale", "luci-app-sqm"], "outside": [[String: Any]]()]
        case "agent_version": return ["installed": "4.3.1", "update": false]
        case "leds":
            func led(_ name: String, _ trigger: String, _ on: Int) -> [String: Any] { ["name": name, "trigger": trigger, "brightness": on, "max": 255] }
            return ["leds": [led("green:status", "heartbeat", 255), led("white:wan", "netdev", 255)]]
        case "usb":
            return ["support": true, "ports": true, "smb": ["installed": true], "dlna": ["installed": false],
                    "drives": [["path": "/mnt/sda1", "share_name": "Movies", "fs": "ext4", "size_kb": 976_000_000, "free_kb": 412_000_000, "shared": true, "tv": false, "read_only": false] as [String: Any]]]
        case "users": return people
        case "networks":
            func access(_ net: Bool, _ router: Bool, _ reach: [String]) -> [String: Any] { ["internet": net, "router": router, "reach": reach] }
            let main: [String: Any] = ["name": "lan", "zone": "lan", "main": true, "address": "192.168.1.1/24", "ssids": [["ssid": "Home", "enabled": true] as [String: Any]], "access": access(true, true, [])]
            let iot: [String: Any] = ["name": "iot", "zone": "iot", "main": false, "address": "192.168.30.1/24", "vlan": 30, "ssids": [["ssid": "Home-IoT", "enabled": true] as [String: Any]], "access": access(true, false, [])]
            return ["networks": [main, iot.merging(["vpn": "dmvpn1", "vpn_by_hand": false] as [String: Any]) { $1 }], "vpns": [["id": "dmvpn1", "name": "Netherlands", "on": true] as [String: Any]]]
        case "bill":
            func who(_ name: String, _ gb: Double, _ cents: Int, _ macs: [String]) -> [String: Any] { ["name": name, "used": gb * 1_073_741_824, "cents": cents, "macs": macs] }
            let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
            let to = Date(), from = to.addingTimeInterval(-20 * 86_400)
            return ["available": true, "small": false, "cents": 4990, "currency": "€", "day": 1, "same": 50, "back": 0, "from": day.string(from: from), "to": day.string(from: to), "since": NSNull(),
                    "people": [who("Sara", 122.4, 1998, ["02:00:00:00:01:04", "3c:22:fb:10:aa:01"]), who("Ayaan", 84.1, 1631, ["f0:18:98:32:cc:03"]), who("Mia", 55.3, 1361, ["02:00:00:00:01:02"])],
                    "others": [["mac": "02:00:00:00:01:01", "name": "Camera", "used": 9.2 * 1_073_741_824] as [String: Any]]]
        case "wifi_scan":
            let channels: [[String: Any]] = [1, 6, 11].map { c in ["channel": c, "score": c == 11 ? 12.0 : c == 6 ? 71.0 : 38.0, "networks": c == 11 ? 2 : 7] }
            func net(_ ssid: String, _ signal: Int, _ channel: Int, _ own: Bool = false) -> [String: Any] { ["ssid": ssid, "signal": signal, "channel": channel, "own": own] }
            let nets: [[String: Any]] = [net("Home", -47, 6, true), net("Maple 12", -63, 6), net("CoffeeCorner", -70, 1), net("SkyNet", -72, 11), net("Flat 9", -80, 11), net("", -86, 1)]
            return ["radios": [["radio": "radio0", "band": "2g", "ssid": "Home", "current": 6, "best": 11, "better": true, "neighbours": 16, "channels": channels, "nets": nets] as [String: Any]]]
        case "rooms":
            func room(_ name: String, _ signal: Int, _ mixed: [String]) -> [String: Any] { ["name": name, "time": now - 7200, "signal": signal, "level": signal - 4, "mixed": mixed, "bands": ["2g", "5g"]] }
            func at(_ mac: String, _ name: String, _ signal: Int, _ band: String, _ room: String?, likely: Bool = true, or: String? = nil, stranger: Bool = false) -> [String: Any] {
                ["mac": mac, "name": name, "signal": signal, "band": band, "idle": 1, "stranger": stranger, "first_seen": now - 93_000, "room": room as Any? ?? NSNull(), "outside": room == nil, "likely": likely, "or": or as Any? ?? NSNull()]
            }
            return ["rooms": [room("Living room", -48, []), room("Kitchen", -63, ["Bedroom"]), room("Bedroom", -78, ["Kitchen"])],
                    "devices": [at("3c:22:fb:10:aa:01", "Phone", -48, "5g", "Living room"), at("02:00:00:00:01:04", "Sara's phone", -62, "5g", "Kitchen", likely: false, or: "Bedroom"),
                                at("f0:18:98:32:cc:03", "Laptop", -57, "5g", "Living room"), at("02:00:00:00:01:09", "", -84, "2g", nil, stranger: true)]]
        case "page_look": return ["ok": true, "ip": "192.168.1.60", "pages": [["port": 80, "https": false, "title": "HP LaserJet M110"] as [String: Any], ["port": 443, "https": true, "title": NSNull()] as [String: Any]]]
        case "smart":
            func part(_ id: String, _ type: String, _ on: Bool, watts: Any = NSNull(), level: Any = NSNull(), timer: Any = NSNull()) -> [String: Any] { ["id": id, "type": type, "on": on, "watts": watts, "level": level, "timer": timer] }
            func thing(_ mac: String, _ name: String, _ parts: [[String: Any]]) -> [String: Any] { ["mac": mac, "name": name, "online": !parts.isEmpty, "parts": parts] }
            return ["now": now, "devices": [thing("aa:00:00:00:00:02", "Desk light", [part("l0", "light", true, level: 50)]), thing("aa:00:00:00:00:01", "Heater", [part("s1", "switch", true, watts: 812, timer: ["on": false, "until": now + 1500] as [String: Any])])],
                    "rules": [["id": 1, "mac": "aa:00:00:00:00:02", "part": "l0", "on": true, "time": "18:30", "days": [Int]()] as [String: Any]]]
        case "loads":
            func file(_ id: Int, _ name: String, _ state: String, _ size: Any, _ total: Any) -> [String: Any] { ["id": id, "name": name, "from": "files.example.org", "state": state, "size": size, "total": total, "error": NSNull()] }
            return ["support": true, "ports": true, "drives": [["path": "/mnt/sda1", "free_kb": 412_000_000] as [String: Any]], "list": [file(2, "debian-13.iso", "stopped", NSNull(), 790_000_000), file(1, "holiday.zip", "done", 52_000_000, 52_000_000)]]
        case "room_find": return ["them": ["signal": -71, "band": "2g", "idle": 1] as [String: Any], "me": ["signal": -68, "band": "2g", "idle": 0] as [String: Any], "self": false, "alike": 78, "rough": false]
        case "wifi_clients":
            func one(_ mac: String, _ name: String, _ signal: Int, _ band: String) -> [String: Any] {
                ["mac": mac, "name": name, "signal": signal, "band": band, "channel": band == "5g" ? 36 : 6, "rating": signal < -73 ? "weak" : "good", "tx_mbps": 433.0, "rx_mbps": 390.0, "connected_s": 5400]
            }
            return ["clients": [one("02:00:00:00:01:01", "Camera", -81, "2g"), one("02:00:00:00:01:02", "Tablet", -70, "5g"), one("02:00:00:00:01:03", "Printer", -64, "2g"),
                                one("02:00:00:00:01:04", "Sara's phone", -62, "5g"), one("f0:18:98:32:cc:03", "Laptop", -57, "5g"), one("3c:22:fb:10:aa:01", "Phone", -48, "5g")]]
        case "mesh":
            return ["on": true, "up": true, "channel": "36", "routers": [["name": "Upstairs", "mac": "02:00:00:00:00:11", "ip": "192.168.1.2", "linked": true, "signal": -61, "tx_mbit": 866] as [String: Any]]]
        default: return store(action)
        }
    }

    private static func store(_ action: String) -> [String: Any]? {
        func p(_ name: String, _ version: String, _ size: Int, _ text: String, _ installed: Bool = false) -> [String: Any] {
            ["name": name, "version": version, "size": size, "description": text, "installed": installed, "protected": false]
        }
        let sqm = p("luci-app-sqm", "25.12.1", 6_200, "Smart Queue Management: less lag while the line is busy", true)
        let ad = p("adguardhome", "0.107.69", 11_800_000, "Blocks ads and trackers for the whole home"), stats = p("luci-app-statistics", "25.12.1", 31_000, "Graphs of the router's load and traffic")
        switch action {
        case "pkg_home":
            func c(_ id: String, _ title: String, _ icon: String, _ n: Int) -> [String: Any] { ["id": id, "title": title, "icon": icon, "count": n] }
            return ["total": 11_240, "manager": "apk", "updates": [[String: Any]](), "updates_allowed": true, "top": [ad, sqm, stats],
                    "groups": [["title": "Good for games and calls", "packages": [sqm, stats]] as [String: Any]],
                    "categories": [c("net", "Network", "🌐", 1480), c("luci", "Router pages", "🧩", 420), c("utils", "Utilities", "🧰", 1290)],
                    "storage": ["total_kb": 224_000, "free_kb": 167_000, "used_kb": 57_000]]
        case "pkg_installed": return ["packages": [sqm]]
        case "pkg_info":
            return p("adguardhome", "0.107.69", 11_800_000, "Blocks ads and trackers for the whole home").merging(["license": "GPL-3.0-only", "url": "https://github.com/AdguardTeam/AdGuardHome", "depends": ["ca-bundle"],
                                                                                                                      "storage": ["total_kb": 224_000, "free_kb": 167_000]] as [String: Any]) { a, _ in a }
        default: return nil
        }
    }
}

extension Demo {
    /// The same lists as in router/doorman/users.uc.
    static var people: [String: Any] {
        func p(_ id: String, _ title: String, _ text: String, _ strong: Bool = false) -> [String: Any] { ["id": id, "title": title, "text": text, "strong": strong] }
        func r(_ id: String, _ title: String, _ text: String, _ perms: [String]) -> [String: Any] { ["id": id, "title": title, "text": text, "perms": perms] }
        func u(_ id: String, _ name: String, _ role: String, _ perms: [String]) -> [String: Any] { ["id": id, "name": name, "role": role, "perms": perms] }
        let list: [[String: Any]] = [
            p("devices", "Approve and block devices", "Also rename, forget and wake them, and turn protection on or off"),
            p("limits", "Pause and limit devices", "Bedtimes, speed and data limits, blocked sites, family profiles, more time"),
            p("guest", "Guest WiFi", "On and off, timer, name, password and login page"),
            p("tests", "Tests", "Speed test, lag test, ping and open port check"),
            p("wifi", "WiFi settings", "Names, passwords, channels, mesh. A mistake can take every device offline"),
            p("restart", "Restart and lights", "Restart the router or its WiFi, turn its lights on or off"),
            p("adblock", "Ad blocking", "Set up, pause and change AdGuard Home"),
            p("internet", "Internet and home network", "Internet connection, VPN, ports, addresses, networks, SQM and game mode"),
            p("logs", "Logs", "System log, live connections and diagnostics"),
            p("sites", "Sites people use", "The top sites and apps of every device, and counting them on or off"),
            p("software", "Store", "Install, update and remove packages"),
            p("system", "Firmware and backups", "Also schedules, USB sharing, the outage log and alerts sent by the router. A backup holds every password", true),
            p("terminal", "Terminal and LuCI", "Root on the router", true),
            p("doorman", "Package files and web address", "Install a package from a file, allow package updates, open the web app away from home", true),
        ]
        let helper = ["devices", "limits", "guest", "tests"]
        let admin = list.compactMap { $0["id"] as? String }.filter { $0 != "sites" && $0 != "doorman" }
        return ["permissions": list,
                "roles": [r("viewer", "Viewer", "Can look, can't change anything", []), r("helper", "Helper", "Devices, limits, guest WiFi and tests", helper),
                          r("admin", "Admin", "Everything except people and the sites others use", admin)],
                "users": [u("owner", "Owner", "owner", []), u("u_1", "Sam", "admin", admin), u("u_2", "Meera", "helper", helper),
                          u("u_3", "Rohan", "custom", ["guest", "logs"]), u("u_4", "Grandma", "viewer", [])]]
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
        case "newmac": DeviceDetail(mac: Demo.newPhone)
        case "same": DemoSame()
        case "usage": DemoUsage()
        case "family": FamilyView()
        case "profile": ProfileView(id: "p_1")
        case "limits": NavigationStack { LimitsForm(now: Demo.answer("family", nil)["profiles"][0]["time"], apps: Demo.answer("family", nil)["apps"]) { _ in } }
        case "data": DataView()
        case "speed": SpeedLimitForm(who: "Kids' tablet", now: SpeedCap(down: 5000, up: 2000, schedule: Schedule(from: "20:00", to: "23:00"))) { _, _ in }
        case "blocks": BlocksForm(who: "Sara", now: Blocks(apps: ["tiktok", "games"], sites: ["reddit.com"]),
                                  apps: Demo.answer("family", nil)["apps"]) { _ in }
        default: more
        }
    }

    @ViewBuilder private var more: some View {
        switch name {
        case "timeline": UseTimeline(who: "Sara", query: "id=p_1", target: ["id": "p_1"])
        case "map": NetMapPage()
        case "people": WifiKeysView(guest: false)
        case "passes": WifiKeysView(guest: true)
        case "holiday": HolidayView()
        case "cast": CastView()
        case "siri": SiriView()
        case "sheet": HouseSheetView()
        case "guard": GuardView()
        case "programs": ProgramsView()
        case "walk": WalkView()
        case "housemap": HouseMapView()
        case "radar": RadarPage()
        case "rooms": RoomRadarView()
        case "pages": DevicePagesView(mac: "02:00:00:00:01:03", label: "Printer")
        case "smart": SmartView()
        case "loads": LoadsView()
        case "bill": BillView()
        case "stranger": StrangerView(mac: "02:00:00:00:01:09")
        case "find": FindView(mac: "02:00:00:00:01:09", label: "Unknown device")
        case "teach": TeachView()
        case "radarfind": RadarPage(part: .find)
        case "radararound": RadarPage(part: .around)
        case "copy": WifiCopyView()
        case "jacks": PortsView()
        case "dns": DnsView()
        case "speeds": SpeedsView()
        case "internet": InternetView()
        case "vpn": VpnView()
        case "lag": LagView()
        case "game": GameView()
        case "networks": NetworksView()
        case "forwards": ForwardsView()
        case "lan": LanView()
        case "adguard": AdGuardView()
        case "outages": OutagesView()
        case "weekly": WeeklyView()
        case "ports": PortCheckView()
        case "activity": ActivityView()
        case "status": StatusView()
        case "firmware": FirmwareView()
        case "lights": LightsView()
        case "people": PeopleView()
        case "access": NavigationStack { AccessView(access: Access(J(Demo.people)), person: J(["id": "u_3", "name": "Rohan", "role": "custom", "perms": ["guest", "logs"]] as [String: Any])) }
        case "guest": GuestView()
        default: rest
        }
    }

    @ViewBuilder private var rest: some View {
        switch name {
        case "channel": ChannelView()
        case "mesh": MeshView()
        case "package": PackageView(name: "adguardhome")
        case "theme": LookView()
        case "alerts": AlertsView()
        case "lock": LockView()
        case "push": RouterAlertsView()
        case "about": AboutView()
        case "terminal": RouterTerminal()
        case "setup": QuickSetupView()
        case "updates": UpdatesView()
        default: Text("No page called \(name)")
        }
    }
}

/// Which device a new one was before.
private struct DemoSame: View {
    var body: some View {
        let all = Demo.answer("list", nil)["devices"].array.map(Device.init)
        if let d = all.first(where: { $0.mac == Demo.newPhone }) { SameDeviceForm(dev: d, all: all) }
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
