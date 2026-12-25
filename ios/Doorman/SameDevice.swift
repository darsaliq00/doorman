import SwiftUI

extension Device {
    /// The device a new one probably was before it changed its MAC.
    var sameAs: String { j["same_as"].string }
    /// The router can move a device to its new MAC (4.4.0 or newer).
    var canMove: Bool { j.has("same_as") }
}

/// A phone that came back with another MAC address, and so as a new device.
/// The router moves everything the old entry had to the new one; it only
/// suggests which one that is, a person decides.
struct SameDeviceForm: View {
    @EnvironmentObject var app: AppState
    let dev: Device
    let choices: [Device]
    @State private var old: String

    static let keep = "To keep its MAC the same on your WiFi:\n\n" +
        "iPhone and iPad: Settings, Wi-Fi, the (i) next to your network, Private Wi-Fi Address, then Fixed (iOS 18 and newer).\n\n" +
        "Android: Settings, Wi-Fi, your network, Privacy. A random MAC normally stays the same for your network until you forget it there; the phone's own MAC never changes."

    init(dev: Device, all: [Device]) {
        self.dev = dev
        choices = SameDeviceForm.choices(dev, all)
        _old = State(initialValue: dev.sameAs)
    }

    /// Entries it could have been: known and not here now, the last seen first.
    static func choices(_ dev: Device, _ all: [Device]) -> [Device] {
        all.filter { $0.mac != dev.mac && !$0.online && $0.state != "pending" }.sorted { $0.lastSeen > $1.lastSeen }
    }

    private var chosen: Device? { choices.first { $0.mac == old } }

    var body: some View {
        Form {
            Section(header: Text("Which device was it before?"), footer: Text(explain)) {
                ForEach(choices) { d in choice(d) }
            }
            if dev.privateMac {
                Section { Text(SameDeviceForm.keep).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .formBar("Same device", ok: chosen != nil, button: "Move") {
            guard let o = chosen else { return false }
            move(o)
            return true
        }
    }

    private var explain: String {
        var t = "The new MAC \(dev.mac) gets all the old one had: approval, name, limits, bedtime, family profile, fixed address and data use. "
        t += "The old entry goes away. The activity log can undo it."
        if let o = chosen, o.state == "blocked" { t += "\n\n\(o.label) is blocked, so this one will be blocked too." }
        t += "\n\nAny phone can use the same name, so only do this if you know it's the same one."
        return t
    }

    private func choice(_ d: Device) -> some View {
        let seen: String = d.lastSeen > 0 ? " · " + Clock.seen(d.lastSeen) : ""
        return Button { old = d.mac } label: {
            HStack {
                Text(d.label).foregroundStyle(Color.primary).subtitle(d.mac + seen)
                Spacer()
                if d.mac == old { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
    }

    private func move(_ o: Device) {
        let to = dev.mac
        app.act {
            let r = try await app.api.post("device_move", ["from": o.mac, "to": to])
            let ip = r["fixed_address"].string, problem = r["fixed_error"].string
            if !problem.isEmpty { app.show("Moved, but its fixed address stayed with the old MAC: " + problem) }
            else if !ip.isEmpty { app.show("Moved. It gets \(ip) when it joins the WiFi again.") }
            else { app.show("Moved to the new MAC") }
        }
    }
}
