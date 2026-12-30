import Foundation

// MARK: - Times

enum Clock {
    /// "23:00" as a time today, for time pickers.
    static func date(_ hm: String) -> Date {
        let p = hm.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: p.first ?? 0, minute: p.count > 1 ? p[1] : 0, second: 0, of: Date()) ?? Date()
    }
    static func hm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
    /// A router time (seconds since 1970) as the phone writes it, "21:30".
    static func time(_ t: Int) -> String {
        Date(timeIntervalSince1970: Double(t)).formatted(date: .omitted, time: .shortened)
    }
    /// "21:30" the way this phone writes times: "9:30 PM" with a 12-hour clock.
    static func show(_ hm: String) -> String { date(hm).formatted(date: .omitted, time: .shortened) }
    /// "just now", "3 hours ago".
    static func ago(_ t: Int) -> String {
        let then = Date(timeIntervalSince1970: Double(t))
        return abs(then.timeIntervalSinceNow) < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(for: then, relativeTo: Date())
    }
    static func seen(_ t: Int) -> String {
        let then = Date(timeIntervalSince1970: Double(t))
        // The router's clock and the phone's can differ by a few seconds.
        if abs(then.timeIntervalSinceNow) < 60 { return "Seen just now" }
        return "Seen " + RelativeDateTimeFormatter().localizedString(for: then, relativeTo: Date())
    }
}

/// From one time to another on some days of the week: "1" is Monday, "7" Sunday.
struct Schedule: Equatable {
    var from: String
    var to: String
    var days: String

    static let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    init(from: String, to: String, days: String = "1234567") { self.from = from; self.to = to; self.days = days }
    init?(_ j: J) {
        guard j.exists else { return nil }
        let d = j["days"].string
        self.init(from: j["from"].string, to: j["to"].string, days: d.isEmpty ? "1234567" : d)
    }
    var json: [String: Any] { ["from": from, "to": to, "days": days] }
    var daysText: String {
        if days.count == 7 { return "every day" }
        let on = days.compactMap { $0.wholeNumberValue }.filter { (1...7).contains($0) }.sorted()
        // Three or more in a row: "Mon to Fri".
        if on.count > 2, on[on.count - 1] - on[0] == on.count - 1 { return Schedule.names[on[0] - 1] + " to " + Schedule.names[on[on.count - 1] - 1] }
        return on.map { Schedule.names[$0 - 1] }.joined(separator: ", ")
    }
    var times: String { Clock.show(from) + " to " + Clock.show(to) }
    var text: String { times + ", " + daysText }
}

/// JSON null for a setting that is removed.
func orNull(_ v: [String: Any]?) -> Any {
    if let v { return v }
    return NSNull()
}

// MARK: - Limits

/// Internet speed limit in kbit/s; 0 is no limit that way (router: slow.uc).
struct SpeedCap: Equatable {
    var down: Int
    var up: Int
    /// false: kept, but not used.
    var on: Bool
    /// When it ends by itself, or 0.
    var until: Int = 0
    /// It only counts between these times.
    var schedule: Schedule?

    init(down: Int, up: Int, on: Bool = true, until: Int = 0, schedule: Schedule? = nil) {
        self.down = down; self.up = up; self.on = on; self.until = until; self.schedule = schedule
    }
    init?(_ j: J) {
        guard j.exists else { return nil }
        self.init(down: j["down"].int, up: j["up"].int, on: j["on"].exists ? j["on"].bool : true,
                  until: j["until"].int, schedule: Schedule(j["schedule"]))
    }

    /// 1500 -> "1.5"
    static func mbps(_ kbit: Int) -> String {
        var s = String(format: "%.3f", Double(kbit) / 1000)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
    /// Mbps as typed, in kbit/s; 0 when empty, nil when it's no usable number.
    static func kbit(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty { return 0 }
        guard let v = Double(t), v.isFinite, v > 0, v <= 10_000 else { return nil }
        let k = Int((v * 1000).rounded())
        return k >= 64 ? k : nil
    }
    var numbers: String {
        if down == up { return SpeedCap.mbps(down) + " Mbps" }
        if up == 0 { return "↓ \(SpeedCap.mbps(down)) Mbps" }
        if down == 0 { return "↑ \(SpeedCap.mbps(up)) Mbps" }
        return "↓ \(SpeedCap.mbps(down)) ↑ \(SpeedCap.mbps(up)) Mbps"
    }
    var text: String {
        var s = numbers
        if let t = schedule { s += ", " + t.times + (t.days.count == 7 ? "" : " " + t.daysText) }
        if !on { s += " (off)" } else if until > 0 { s += " until " + Clock.time(until) }
        return s
    }
}

/// A data limit in MB; the router alerts, or also pauses the device.
struct DataCap: Equatable {
    var mb: Int
    var pause: Bool

    init(mb: Int, pause: Bool) { self.mb = mb; self.pause = pause }
    init?(_ j: J) {
        guard j["mb"].int > 0 else { return nil }
        self.init(mb: j["mb"].int, pause: j["action"].string == "pause")
    }
    var json: [String: Any] { ["mb": mb, "action": pause ? "pause" : "alert"] }
    /// 1536 -> "1.5"
    static func gb(_ mb: Int) -> String {
        let g = Double(mb) / 1024
        return g == g.rounded() ? String(Int(g)) : String(format: "%.1f", g)
    }
    var text: String { mb >= 1024 ? DataCap.gb(mb) + " GB" : "\(mb) MB" }
}

/// Blocked sites and apps of a device or a family profile.
struct Blocks: Equatable {
    var apps: [String]
    var sites: [String]

    init(_ j: J) { apps = j["apps"].strings; sites = j["sites"].strings }
    init(apps: [String], sites: [String]) { self.apps = apps; self.sites = sites }
    var json: [String: Any] { ["apps": apps, "sites": sites] }
    /// "YouTube, Games, 2 sites", or that nothing is blocked. `names`: the router's app names by id.
    func text(_ names: J) -> String {
        var parts = apps.map { names[$0].string.isEmpty ? $0.capitalized : names[$0].string }
        if !sites.isEmpty { parts.append(sites.count == 1 ? "1 site" : "\(sites.count) sites") }
        return parts.isEmpty ? "Nothing blocked" : parts.joined(separator: ", ")
    }
    /// "https://www.Example.com/page" -> "example.com"; nil when it isn't a site.
    static func site(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let i = s.firstIndex(where: { "/:?#".contains($0) }) { s = String(s[..<i]) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        if s.hasSuffix(".") { s.removeLast() }
        return s.range(of: #"^([a-z0-9_-]+\.)+[a-z0-9-]*[a-z][a-z0-9-]*$"#, options: .regularExpression) == nil ? nil : s
    }
}

// MARK: - Devices and profiles

extension J {
    /// The router sent this key, even if its value is null.
    func has(_ k: String) -> Bool { (v as? [String: Any])?.keys.contains(k) ?? false }
}

extension Device {
    var schedule: Schedule? { Schedule(j["schedule"]) }
    var speed: SpeedCap? { SpeedCap(j["speed"]) }
    /// The router's Doorman can limit speed (4.3.0 or newer).
    var canLimitSpeed: Bool { j.has("speed") }
    var dayCap: DataCap? { DataCap(j["day_limit"]) }
    var monthCap: DataCap? { DataCap(j["limit"]) }
    var vpn: String { j["vpn"].exists ? j["vpn"].string : "" }
    var vpnName: String { j["vpn_name"].exists ? j["vpn_name"].string : "" }
    var profile: String { j["profile"].exists ? j["profile"].string : "" }
    var profileName: String { j["profile_name"].exists ? j["profile_name"].string : "" }
    /// Until when it has internet although paused, or 0.
    var bonusUntil: Int { j["bonus_until"].int }
    /// The router knows family profiles and blocked sites (4.1.0 or newer).
    var hasFamily: Bool { j.has("blocks") }
    /// The timeline is on; nil when the router's Doorman is older than 4.5.0.
    var timeline: Bool? { j.has("timeline") ? j["timeline"].bool : nil }
    var blocks: Blocks { Blocks(j["blocks"]) }
    /// Tell when it comes home or leaves; nil when the router is older than 4.3.0.
    var presence: Bool? { j.has("presence") ? j["presence"].bool : nil }

    func stateText(_ enforce: Bool) -> String {
        switch state {
        case "pending": return enforce ? "Waiting for approval" : "New, not approved yet"
        case "blocked": return "Blocked"
        default: return pausedNow ? "Paused" : "Approved"
        }
    }
}

/// A family profile: one child's devices as a group.
struct Profile: Identifiable {
    let j: J
    var id: String { j["id"].string }
    var name: String { j["name"].string }
    var macs: [String] { j["macs"].strings }
    var paused: Bool { j["paused"].bool }
    var pausedNow: Bool { j["paused_now"].bool }
    var bonusUntil: Int { j["bonus_until"].int }
    var schedule: Schedule? { Schedule(j["schedule"]) }
    var speed: SpeedCap? { SpeedCap(j["speed"]) }
    var canLimitSpeed: Bool { j.has("speed") }
    var blocks: Blocks { Blocks(j["blocks"]) }
    var stateText: String {
        if bonusUntil > 0 { return "Extra time until " + Clock.time(bonusUntil) }
        if paused { return j["pause_until"].int > 0 ? "Paused until " + Clock.time(j["pause_until"].int) : "Paused" }
        if j["over"]["time"].bool { return "Paused until midnight, today's time is used up" }
        if pausedNow { return "Paused by the schedule" }
        return homeworkUntil > 0 ? "Homework until \(Clock.time(homeworkUntil)): no games, videos or social media" : "Internet on"
    }
    var canHomework: Bool { j.has("homework_until") }
    var homeworkUntil: Int { j["homework_until"].int }
    var homeworkYoutube: Bool { j["homework_youtube"].bool }
    /// Apps that are blocked until midnight because their time is used up.
    var usedApps: [String] { j["over"]["apps"].strings }
    var devicesText: String { macs.count == 1 ? "1 device" : "\(macs.count) devices" }
}
