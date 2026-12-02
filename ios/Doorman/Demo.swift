import Foundation

/// Made-up router answers for `-demo` (screenshots, and trying the app
/// without a router). Nothing here talks to a network.
enum Demo {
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
                ["mac": mac, "name": name, "hostname": "", "state": state, "online": online, "ip": ip, "paused": paused,
                 "paused_now": paused, "last_seen": online ? now : now - 7200, "first_seen": now - 900_000]
            }
            return J(["enforce": true, "wifi_block": false, "devices": [
                d("3c:22:fb:10:aa:01", "Ayaan's iPhone", "approved", true, ip: "192.168.1.120"),
                d("a4:83:e7:21:bb:02", "Living room TV", "approved", true, ip: "192.168.1.131"),
                d("f0:18:98:32:cc:03", "Work laptop", "approved", true, ip: "192.168.1.140"),
                d("5c:aa:fd:43:dd:04", "Kids' tablet", "approved", true, ip: "192.168.1.152", paused: true),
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
        case "whoami":
            return J(["role": "owner", "name": "Owner", "router": "Home"])
        default:
            return J(["ok": true])
        }
    }
}
