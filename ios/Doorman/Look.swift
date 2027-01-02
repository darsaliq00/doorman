import SwiftUI

/// How the app looks: light or dark, and its colour.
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

    private init() {
        let u = UserDefaults.standard
        mode = Mode(rawValue: u.string(forKey: "look_mode") ?? "") ?? .system
        style = Look.styles.first { $0.id == u.string(forKey: "look_style") } ?? Look.styles[0]
    }

    /// For every window, so that sheets change with the rest.
    func apply() {
        for scene in UIApplication.shared.connectedScenes {
            for w in (scene as? UIWindowScene)?.windows ?? [] { w.overrideUserInterfaceStyle = mode.style }
        }
    }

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
        }
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }
}
