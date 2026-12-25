import SwiftUI

/// The router's lights, and USB drives shared at home.
struct LightsView: View {
    struct Snap { let leds: J; let usb: J; let host: String }
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { api in
            async let u = api.get("usb")
            async let l = api.get("lan")
            let leds = try await api.need("leds")
            return Snap(leds: leds, usb: (try? await u) ?? J(nil), host: (try? await l)?["ipaddr"].text ?? "192.168.1.1")
        }) { d in
            List {
                lights(d.leds)
                if d.usb["ports"].bool { usb(d.usb, d.host) }
            }
        }
        .page("Lights and USB", ui)
    }

    static func pretty(_ n: String) -> String {
        n.replacingOccurrences(of: "[:_-]", with: " ", options: .regularExpression).capitalizedFirst + " light"
    }

    // MARK: Lights

    @ViewBuilder private func lights(_ d: J) -> some View {
        let list = d["leds"].array, groups = d["rgb"]["groups"].array
        // A colour light is a red, a green and a blue LED: shown as one.
        let inGroups = Set(groups.flatMap { g in ["red", "green", "blue"].map { $0 + ":" + g["name"].string } })
        let single = list.filter { !$0["port"].bool && !inGroups.contains($0["name"].string) }
        let ports = list.filter { $0["port"].bool }
        Section("Lights") {
            if app.can("restart") {
                TapRow("All lights on") { app.act("Lights on") { try await app.api.post("lights", ["on": true]) } }
                TapRow("All lights off") { app.act("Lights off") { try await app.api.post("lights", ["on": false]) } }
            }
            ForEach(groups.indices, id: \.self) { i in
                let g = groups[i]
                LinkRow(LightsView.pretty(g["name"].string) + " colour", LightsView.now(g)) { LightColorView(group: g, rgb: d["rgb"]) }.disabled(!app.can("restart"))
            }
            ForEach(single.indices, id: \.self) { i in
                let l = single[i]
                SwitchRow(LightsView.pretty(l["name"].string), "Now: " + l["trigger"].string, on: l["brightness"].int > 0) { on in
                    app.act { try await app.api.post("led_set", ["name": l["name"].string, "brightness": on ? max(1, l["max"].int) : 0]) }
                }.disabled(!app.can("restart"))
            }
        }
        Section(footer: Text(ports.isEmpty ? "This router's Ethernet port lights are wired to the switch chip and can't be switched by software." : "")) {
            if !ports.isEmpty && app.can("restart") {
                TapRow("Port lights on") { app.act("Port lights on") { try await app.api.post("port_lights", ["on": true]) } }
                TapRow("Port lights off") { app.act("Port lights off") { try await app.api.post("port_lights", ["on": false]) } }
            }
        }
    }

    static func now(_ g: J) -> String {
        switch g["mode"].string {
        case "auto": return "Automatic (showing \(g["showing"].string))"
        case "status": return "Internet status (now \(g["showing"].string))"
        default: return g["mode"].string.capitalizedFirst + (g["blink"].bool ? ", blinking" : "")
        }
    }

    // MARK: USB

    @ViewBuilder private func usb(_ u: J, _ host: String) -> some View {
        let drives = u["drives"].array, smb = u["smb"]["installed"].bool, tv = u["dlna"]["installed"].bool
        ForEach(drives.indices, id: \.self) { i in drive(drives[i], u, host) }
        Section(header: Text("USB"), footer: Text(!u["support"].bool ? "This router has USB, but can't read drives yet."
                                                  : drives.isEmpty ? "Plug a USB drive into the router to share it with computers, phones and TVs at home." : "")) {
            if app.can("software") {
                if !u["support"].bool {
                    TapRow("Install USB drive support") {
                        ui.ask("Install USB drive support?", "Installs the drivers for USB drives (FAT, exFAT, NTFS, ext4) and turns on automatic mounting. Then plug the drive in.", "Install") {
                            PkgQueue.shared.run(app, "pkg_install", ["kmod-usb-storage", "block-mount", "kmod-fs-vfat", "kmod-fs-exfat", "kmod-fs-ntfs3", "kmod-fs-ext4"], done: "USB drive support installed")
                        }
                    }
                } else {
                    if !smb {
                        TapRow("Install file sharing") {
                            install("ksmbd-server", "file sharing (ksmbd)", "Lets computers and phones at home open the drive like a shared folder (Windows, Mac, Android, the Files app on iPhone).")
                        }
                    }
                    if !tv {
                        TapRow("Install media for TVs") {
                            install("minidlna", "media for TVs (minidlna)", "Lets smart TVs and media players find and play the drive's videos, music and photos (DLNA).")
                        }
                    }
                }
            }
        }
    }

    private func install(_ pkg: String, _ what: String, _ why: String) {
        ui.ask("Install \(what)?", why + " Only devices on your home network can reach it.", "Install") {
            PkgQueue.shared.run(app, "pkg_install", [pkg], done: "Installed. Turn it on for a drive.")
        }
    }

    @ViewBuilder private func drive(_ d: J, _ u: J, _ host: String) -> some View {
        let path = d["path"].string, name = path.split(separator: "/").last.map(String.init) ?? path
        let size = d["size_kb"].exists ? "\(formatBytes(d["free_kb"].double * 1024)) free of \(formatBytes(d["size_kb"].double * 1024)) · " : ""
        let share = d["share_name"].text ?? name
        Section("USB drive") {
            Text(name).subtitle(size + d["fs"].string + (d["read_only"].bool ? " · read-only" : ""))
            if u["smb"]["installed"].bool && app.can("system") {
                SwitchRow("File sharing", d["shared"].bool ? "Files app: Connect to Server, smb://\(host)/\(share)\nWindows: \\\\\(host)\\\(share)" : "Share this drive with computers and phones at home", on: d["shared"].bool) { on in
                    app.act(on ? "Shared" : "Not shared") { try await app.api.post("usb_share", ["path": path, "on": on]) }
                }
            }
            if u["dlna"]["installed"].bool && app.can("system") {
                SwitchRow("Media for TVs", d["tv"].bool ? "TVs find it as \"\(u["dlna"]["name"].string)\" (DLNA)" : "Let smart TVs play videos, music and photos from this drive", on: d["tv"].bool) { on in
                    app.act(on ? "On for TVs" : "Off for TVs") { try await app.api.post("usb_tv", ["path": path, "on": on]) }
                }
            }
        }
    }
}

/// Automatic, the internet's status, or one of the colours three LEDs can mix.
struct LightColorView: View {
    let group: J
    let rgb: J
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @State private var pick = ""
    @State private var blink = false
    @State private var status: [String: String] = [:]

    private static let states = [("ok", "Internet works", "green"), ("noinet", "Connected, but no internet", "yellow"), ("down", "No connection to the provider", "red")]
    private var colors: [String] {
        let c = rgb["colors"].strings
        return c.isEmpty ? ["off", "red", "green", "blue", "yellow", "purple", "cyan", "white"] : c
    }
    /// Routers with Doorman 4.0.2 and older don't say which colours can blink.
    private var canBlink: Bool {
        if ["auto", "status", "off", ""].contains(pick) { return false }
        return !rgb["blinks"].exists || rgb["blinks"].strings.contains(pick)
    }

    static func color(_ n: String) -> Color {
        ["red": Color.red, "green": .green, "blue": .blue, "yellow": .yellow, "purple": .purple, "cyan": .cyan, "white": Color(white: 0.9)][n] ?? Color(white: 0.2)
    }

    var body: some View {
        List {
            Section {
                choice("auto", rgb["auto_script"].bool ? "Automatic (router's status colours)" : "Automatic (router decides)", nil)
                choice("status", "Show the internet status", nil)
            }
            if pick == "status" {
                Section(footer: Text("The two problem states blink in red, green or blue. The other colours are mixed from two or three LEDs, which don't blink together, so they stay on.")) {
                    ForEach(LightColorView.states.indices, id: \.self) { i in
                        let s = LightColorView.states[i]
                        Picker(s.1, selection: Binding(get: { status[s.0] ?? s.2 }, set: { status[s.0] = $0 })) {
                            ForEach(colors, id: \.self) { Text($0.capitalizedFirst).tag($0) }
                        }
                    }
                }
            }
            Section("Colour") { ForEach(colors, id: \.self) { c in choice(c, c.capitalizedFirst, LightColorView.color(c)) } }
            if canBlink { Toggle("Blink", isOn: $blink) }
        }
        .navigationTitle("Light colour")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Set") { save() }.disabled(pick.isEmpty) } }
        .onAppear {
            if !pick.isEmpty { return }
            pick = group["mode"].string
            blink = group["blink"].bool
            for s in LightColorView.states { status[s.0] = group["status"][s.0].text ?? s.2 }
        }
    }

    private func choice(_ id: String, _ title: String, _ dot: Color?) -> some View {
        Button { pick = id } label: {
            HStack(spacing: 12) {
                if let dot { Circle().fill(dot).frame(width: 16, height: 16).overlay(Circle().stroke(Color.secondary.opacity(0.4))) }
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if pick == id { Image(systemName: "checkmark") }
            }
        }
    }

    private func save() {
        let name = group["name"].string, c = pick
        var body: [String: Any] = ["name": name, "color": c]
        if c == "status" { body["status"] = status } else { body["blink"] = blink && canBlink }
        app.act(c == "auto" ? "Light back to automatic" : c == "status" ? "The light now shows the internet status" : "Light set to \(c)") {
            try await app.api.post("rgb_set", body)
        }
        dismiss()
    }
}
