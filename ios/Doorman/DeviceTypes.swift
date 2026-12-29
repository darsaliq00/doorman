import Foundation

/// What kind of device something is, for its icon: from the name someone gave
/// it, what it calls itself, and what it asks the router for when it gets an
/// address (DHCP). The rules are the Android app's (devtypes.tsv), and nothing
/// is looked up on the internet. What a person picked always counts.
enum DeviceTypes {
    enum Kind: String, CaseIterable {
        case phone, tablet, laptop, desktop, tv, speaker, camera, printer, console, watch, iot, router, server, other
        var title: String {
            switch self {
            case .phone: return "Phone"
            case .tablet: return "Tablet"
            case .laptop: return "Laptop"
            case .desktop: return "Computer"
            case .tv: return "TV"
            case .speaker: return "Speaker"
            case .camera: return "Camera"
            case .printer: return "Printer"
            case .console: return "Game console"
            case .watch: return "Watch"
            case .iot: return "Smart home device"
            case .router: return "Router or access point"
            case .server: return "Server or storage"
            case .other: return "Something else"
            }
        }
        var icon: String {
            switch self {
            case .phone: return "iphone"
            case .tablet: return "ipad"
            case .laptop: return "laptopcomputer"
            case .desktop: return "desktopcomputer"
            case .tv: return "tv"
            case .speaker: return "hifispeaker"
            case .camera: return "video"
            case .printer: return "printer"
            case .console: return "gamecontroller"
            case .watch: return "applewatch"
            case .iot: return "lightbulb"
            case .router: return "wifi.router"
            case .server: return "externaldrive"
            case .other: return "questionmark.circle"
            }
        }
    }

    struct Guess {
        let kind: Kind
        /// More than the kind, like "Android".
        let detail: String
        /// What it was seen from.
        let why: String
        var text: String { kind.title + (detail.isEmpty ? "" : " · " + detail) }
    }

    private struct Rule { let points: Int; let place: String; let pattern: NSRegularExpression; let kind: Kind; let detail: String }
    private static let rules: [Rule] = {
        guard let url = Bundle.main.url(forResource: "devtypes", withExtension: "tsv"), let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line in
            let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 5, let points = Int(p[0]), let kind = Kind(rawValue: p[3]), let r = try? NSRegularExpression(pattern: p[2]) else { return nil }
            return Rule(points: points, place: p[1], pattern: r, kind: kind, detail: p[4])
        }
    }()
    private final class Box { let guess: Guess; init(_ g: Guess) { guess = g } }
    private static let known = NSCache<NSString, Box>()

    static func of(_ d: Device) -> Guess {
        let h = d.j["hints"]
        let key = [d.kind ?? "", d.name, d.hostname, h["host"].string, h["mud"].string, h["class"].string, h["opts"].string, d.j["said"]["kind"].string].joined(separator: "\u{1}") as NSString
        if let k = known.object(forKey: key) { return k.guess }
        let g = guess(d, h)
        known.setObject(Box(g), forKey: key)
        return g
    }

    private struct Hit { let rule: Rule; let points: Int; let from: String }
    private static func find(_ place: String, _ text: String, _ from: String, _ more: Int = 0) -> Hit? {
        let t = text.trimmed.lowercased()
        if t.isEmpty { return nil }
        let all = NSRange(t.startIndex..., in: t)
        return rules.first { $0.place == place && $0.pattern.firstMatch(in: t, range: all) != nil }.map { Hit(rule: $0, points: $0.points + more, from: from) }
    }
    private static func guess(_ d: Device, _ h: J) -> Guess {
        if let k = d.kind.flatMap(Kind.init(rawValue:)) { return Guess(kind: k, detail: "", why: "Picked by you") }
        let found: [Hit?] = [
            // The name someone gave it says more than anything else.
            find("name", d.name, "its name", 40), find("name", d.hostname.isEmpty ? h["host"].string : d.hostname, "what it calls itself"),
            find("mud", h["mud"].string, "DHCP"), find("class", h["class"].string, "DHCP"), find("opts", h["opts"].string, "DHCP"),
        ]
        let hits = found.compactMap { $0 }
        // The first one with the most points.
        var top = hits.first
        for x in hits where x.points > (top?.points ?? 0) { top = x }
        // A TV that offers itself for casting is a TV, whoever made it. Only a name from a person says more.
        if let k = Kind(rawValue: d.j["said"]["kind"].string), top?.from != "its name" { return Guess(kind: k, detail: "", why: "Seen from what it tells other devices") }
        guard let best = top else { return Guess(kind: .other, detail: "", why: "") }
        let agree = hits.filter { $0.rule.kind == best.rule.kind }
        let detail = !best.rule.detail.isEmpty ? best.rule.detail : agree.first { !$0.rule.detail.isEmpty }?.rule.detail ?? ""
        var from: [String] = []
        for x in agree where !from.contains(x.from) { from.append(x.from) }
        return Guess(kind: best.rule.kind, detail: detail, why: "Seen from " + from.joined(separator: " and "))
    }

    /// A device without any name is called after its kind, when that is known.
    static func label(_ d: Device) -> String {
        if !d.name.isEmpty || !d.hostname.isEmpty { return d.label }
        let g = of(d)
        if g.kind == .other { return d.label }
        return "Unnamed " + (g.kind == .tv ? "TV" : g.kind.title.lowercased()) + (g.detail.isEmpty ? "" : " (\(g.detail))")
    }
}

extension Device {
    /// What a person said it is, or nil to work it out.
    var kind: String? { j["kind"].text }
    /// "Samsung UE55": what it calls itself on the network (router: said.uc).
    var model: String? {
        let maker = j["said"]["maker"].string, model = j["said"]["model"].string
        let all = (model.lowercased().hasPrefix(maker.lowercased()) ? model : maker + " " + model).trimmed
        return all.isEmpty ? nil : all
    }
    /// The router can keep it (4.6.0 or newer).
    var canKind: Bool { (j.v as? [String: Any])?["kind"] != nil }
}
