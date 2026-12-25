import SwiftUI

/// How the app looks: light or dark, its colour, and snow in winter.
@MainActor
final class Look: ObservableObject {
    enum Mode: String, CaseIterable {
        case system, light, dark
        var title: String { ["system": "Follow the phone", "light": "Light", "dark": "Dark"][rawValue] ?? "" }
        var style: UIUserInterfaceStyle { self == .light ? .light : self == .dark ? .dark : .unspecified }
    }
    struct Style: Identifiable {
        let id: String
        let title: String
        let color: Color
        /// The status card on Home, from corner to corner.
        let from: Color
        let to: Color
    }

    static let shared = Look()
    static let styles = [
        Style(id: "blue", title: "Blue", color: Look.rgb(0x1E6FD9), from: Look.rgb(0x1E6FD9), to: Look.rgb(0x0B4AA0)),
        Style(id: "teal", title: "Teal", color: Look.rgb(0x00897B), from: Look.rgb(0x00897B), to: Look.rgb(0x005B52)),
        Style(id: "green", title: "Green", color: Look.rgb(0x2E8B3D), from: Look.rgb(0x2E8B3D), to: Look.rgb(0x17602A)),
        Style(id: "violet", title: "Violet", color: Look.rgb(0x7E57C2), from: Look.rgb(0x7E57C2), to: Look.rgb(0x4B2E91)),
        Style(id: "rose", title: "Rose", color: Look.rgb(0xD0406F), from: Look.rgb(0xD0406F), to: Look.rgb(0x94224A)),
        Style(id: "graphite", title: "Grey", color: Look.rgb(0x66727F), from: Look.rgb(0x5B6672), to: Look.rgb(0x343C45)),
    ]
    private static func rgb(_ v: Int) -> Color {
        let r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255
        return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }

    @Published var mode: Mode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: "look_mode"); apply() } }
    @Published var style: Style { didSet { UserDefaults.standard.set(style.id, forKey: "look_style") } }
    /// nil: by itself, in December and the first days of January.
    @Published private var snowChoice: Bool? { didSet { UserDefaults.standard.set(snowChoice, forKey: "look_snow") } }

    private init() {
        let u = UserDefaults.standard
        mode = Mode(rawValue: u.string(forKey: "look_mode") ?? "") ?? .system
        style = Look.styles.first { $0.id == u.string(forKey: "look_style") } ?? Look.styles[0]
        snowChoice = u.object(forKey: "look_snow") as? Bool
    }

    /// For every window, so that sheets change with the rest.
    func apply() {
        for scene in UIApplication.shared.connectedScenes {
            for w in (scene as? UIWindowScene)?.windows ?? [] { w.overrideUserInterfaceStyle = mode.style }
        }
    }

    private static var season: Bool {
        let d = Calendar.current.dateComponents([.month, .day], from: Date())
        return d.month == 12 || (d.month == 1 && (d.day ?? 31) <= 6)
    }
    var snow: Bool { snowChoice ?? Look.season }
    var snowBySeason: Bool { snowChoice == nil && Look.season }
    /// The same as without a choice: then it also ends by itself after the season.
    func setSnow(_ on: Bool) { snowChoice = on == Look.season ? nil : on }

    var text: String { mode.title + " · " + style.title.lowercased() }
}

struct LookView: View {
    @ObservedObject private var look = Look.shared

    var body: some View {
        List {
            Section(header: Text("Light or dark"), footer: Text("Dark is pitch black on iPhone: black pixels are off on an OLED screen, which saves battery.")) {
                Picker("Light or dark", selection: $look.mode) { ForEach(Look.Mode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            }
            Section(header: Text("Colour"), footer: Text("Green, orange and red for devices and warnings stay the same in every colour.")) {
                ForEach(Look.styles) { s in
                    Button { look.style = s } label: {
                        HStack(spacing: 12) {
                            Circle().fill(LinearGradient(colors: [s.from, s.to], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 26, height: 26)
                            Text(s.title).foregroundStyle(Color.primary)
                            Spacer()
                            if look.style.id == s.id { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            Section(header: Text("Winter"), footer: Text((look.snowBySeason ? "Ends by itself after 6 January. " : "") + "No snow in Low Power Mode, or with Reduce Motion.")) {
                SwitchRow("Snow", "Falls over the app and gathers on the bar at the bottom", on: look.snow) { look.setSnow($0) }
            }
        }
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Falls in front of everything and takes no touches.
struct SnowView: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @State private var start = Date()
    private static let flakes = 60

    /// Always the same numbers for the same flake, between 0 and 1.
    private static func chance(_ i: Int, _ k: Int) -> Double {
        let n: Int = i * 127 + k * 311
        let x: Double = sin(Double(n) + 0.5) * 43758.5453
        return x - x.rounded(.down)
    }

    var body: some View {
        if !still && !ProcessInfo.processInfo.isLowPowerModeEnabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
                Canvas { ctx, size in draw(&ctx, size, tl.date.timeIntervalSince(start)) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ t: Double) {
        let ground = Double(size.height) - 49, width = Double(size.width)
        // White on white can't be seen: a little blue in light mode.
        let color = scheme == .dark ? Color.white.opacity(0.75) : Color(red: 0.62, green: 0.74, blue: 0.9).opacity(0.85)
        for i in 0..<SnowView.flakes {
            let speed: Double = 22 + 34 * SnowView.chance(i, 1), r: Double = 1.2 + 2.2 * SnowView.chance(i, 2)
            let way: Double = SnowView.chance(i, 3) * ground + t * speed
            let y = way.truncatingRemainder(dividingBy: ground)
            let sway: Double = 0.4 + SnowView.chance(i, 5)
            let x: Double = SnowView.chance(i, 4) * width + sin(t * sway + Double(i)) * 14
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color))
        }
        // What fell lies on the tab bar: up to 7 points after three minutes.
        let deep = min(1, t / 180) * 7
        var p = Path()
        p.move(to: CGPoint(x: 0, y: ground))
        for x in stride(from: 0.0, through: width + 8, by: 8) {
            let long: Double = 0.25 * sin(x / 31), short: Double = 0.2 * sin(x / 13 + 2)
            let h: Double = deep * (0.55 + long + short)
            p.addLine(to: CGPoint(x: x, y: ground - h))
        }
        p.addLine(to: CGPoint(x: width + 8, y: ground))
        p.closeSubpath()
        ctx.fill(p, with: .color(color))
    }
}
