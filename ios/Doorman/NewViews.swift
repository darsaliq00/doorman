import SwiftUI
import UIKit

// Pages of 4.11.0: internet only for a new device, casting between networks, and the house sheet.

private let since = "4.11.0"

// MARK: - Internet only

/// A new device can be tried without letting it near the others (router: only.uc).
enum OnlyNet {
    static let note = "It gets the internet, but can't reach your other devices or the router's settings, and they can't reach it. Good for a gadget you don't trust yet."
    static let limit = "Devices on the same switch or on another access point can still reach each other: that traffic never passes the router."
}

extension Device {
    /// Internet only, kept away from the other devices.
    var only: Bool { j["only"].bool }
    /// The router can do that (4.11.0 or newer).
    var canOnly: Bool { j.has("only") }
}

extension AppState {
    /// A waiting device: internet only from the start.
    func tryOnly(_ d: Device, _ ui: Popups) {
        ui.ask("Try \(d.label) with internet only?", OnlyNet.note, "Internet only") {
            self.setOnly("approve", ["mac": d.mac, "only": true], "\(d.label): internet only", ui)
        }
    }

    func askOnly(_ d: Device, _ ui: Popups) {
        ui.ask("Internet only for \(d.label)?", OnlyNet.note + "\n\n" + OnlyNet.limit, "Internet only") {
            self.setOnly("device_set", ["mac": d.mac, "only": true], "\(d.label): internet only", ui)
        }
    }

    func liftOnly(_ d: Device, _ ui: Popups) {
        ui.ask("Let \(d.label) reach your other devices?", "It becomes a normal device of your home network.", "Allow everything") {
            self.act("\(d.label) reaches your other devices") { try await self.api.post("device_set", ["mac": d.mac, "only": false]) }
        }
    }

    private func setOnly(_ action: String, _ body: [String: Any], _ done: String, _ ui: Popups) {
        act(done) {
            let r = try await self.api.post(action, body)
            if r["wifi"].exists && !r["wifi"].bool { self.onlyWifi(ui) }
        }
    }

    /// The WiFi passes packets between its devices by itself: one setting changes that.
    func onlyWifi(_ ui: Popups) {
        guard can("wifi") else {
            ui.info("One step is missing", "Devices on the same WiFi can still reach it. Someone who may change the WiFi can close that on the device's page.")
            return
        }
        ui.ask("Restart the WiFi once?", "Devices on the same WiFi can still reach it, because the WiFi passes their packets on by itself. With one setting they all go through the router's firewall. The WiFi is gone for about 10 seconds. This is needed only once, and the router undoes it if the app can't reach it afterwards.", "Restart WiFi") {
            self.act("Done: it's kept apart on the WiFi too") { _ = try await self.api.change("only_wifi", [:]) }
        }
    }
}

// MARK: - Cast between networks

/// Chromecasts, speakers and printers of a separate network, found from the main one (router: cast.uc).
struct CastView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("cast", since: since) }) { d in
            let nets = d["networks"].array, on = nets.filter { $0["on"].bool }.map { $0["name"].string }
            List {
                if !d["can"].bool {
                    Section { Text("Not possible here").subtitle(d["why"].string == "behind" ? "This router is an access point. Set it on your main router." : "This needs OpenWrt 22.03 or newer.") }
                } else if nets.isEmpty {
                    Section(footer: Text("This page is for homes that keep TVs, speakers or printers in a network of their own.")) {
                        Text("Everything is in one network here, so casting works already.")
                        LinkRow("Networks", "Keep IoT, cameras, guests apart") { NetworksView() }
                    }
                } else {
                    Section(header: Text("Find devices in"), footer: Text(Self.about)) {
                        ForEach(nets.indices, id: \.self) { i in
                            let n = nets[i], name = n["name"].string
                            SwitchRow(n["guest"].bool ? "Guest WiFi" : name, n["ssid"].text.map { "WiFi \"\($0)\"" } ?? "No WiFi of its own", on: n["on"].bool) { v in
                                ask(name, v ? on + [name] : on.filter { $0 != name }, v, d)
                            }.disabled(!app.can("internet"))
                        }
                    }
                    if !on.isEmpty && !d["running"].bool {
                        Section { DotRow(.orange, "The helper program doesn't run", "Turn a network off and on again. If that doesn't help, look at Router, Programs for \(d["package"].string).") }
                    }
                }
            }
        }
        .page("Cast between networks", ui)
    }

    private static let about = "Phones and computers in your main network then find and use what is there: Chromecast, AirPlay speakers, printers, TVs. The devices there still can't open anything in your main network. Their names are visible in both networks.\n\nA video that lies on the phone itself may not play on a TV in another network, because the TV would have to fetch it from the phone."

    private func ask(_ name: String, _ nets: [String], _ on: Bool, _ d: J) {
        if !on { save(nets, "Off"); return }
        let pkg = d["package"].string, there = d["installed"].bool
        ui.ask("Cast to \(name)?", "Your main network may then reach the devices in \(name)." + (there ? "" : "\n\nThe router first installs a small program from OpenWrt, \(pkg) (about 15 KB)."), "Turn on") {
            let done = "Casting is on. Give it a minute, then look in the app you cast from"
            if there { save(nets, done) }
            else if !app.can("software") { app.show("Someone who may install software has to add \(pkg) first") }
            else { PkgQueue.shared.run(app, "pkg_install", [pkg], done: "Installed") { save(nets, done) } }
        }
    }

    private func save(_ nets: [String], _ done: String) {
        app.act(done) { _ = try await app.api.change("cast_set", ["networks": nets]) }
    }

    static func summary(_ on: J) -> String? {
        let l = on.strings
        return l.isEmpty ? nil : "On for " + l.joined(separator: ", ")
    }
}

// MARK: - House sheet

/// One page to print and hang up: the WiFi with its QR code, and what to do when the internet is down.
struct HouseSheetView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()
    @State private var texts: [String: String] = [:]

    private static let none = "\u{0}none"
    private static let fields: [(key: String, title: String, hint: String)] = [
        ("router", "Where the router is", "For example: hall, white box on the shelf"),
        ("plug", "Which plug it is", "For example: the one with the blue tape"),
        ("modem", "Modem of the provider", "For example: black box next to it (empty = none)"),
        ("provider", "Provider and phone number", "Who to call when it stays down"),
        ("me", "Your phone number", "For questions"),
        ("more", "Anything else", "For example: TV remote, heating, bins on Tuesday"),
    ]
    private var key: String { "sheet_" + app.currentId }

    var body: some View {
        Loader(load: { api -> [J] in
            let w = try await api.need("wifi"), g = w["guest"]
            var seen = Set<String>()
            return ((g["exists"].bool ? g["networks"].array : []) + Wifi.own(w)).filter { seen.insert($0["ssid"].string).inserted }
        }) { nets in
            let net = picked(nets), guest = net.map { Self.isGuest($0) } ?? true
            List {
                Section(footer: Text("For guests, grandparents and babysitters. The texts stay on this phone.")) {
                    if app.can("wifi", "guest") {
                        TapRow("WiFi", net.map { $0["ssid"].string + (guest ? " (guest WiFi)" : " (home WiFi)") } ?? "None") { pick(nets) }
                    }
                    ForEach(Self.fields, id: \.key) { f in TapRow(f.title, text(f.key).isEmpty ? f.hint : text(f.key)) { edit(f.key, f.title, f.hint) } }
                }
                Section(footer: Text(guest ? "" : "This is your home WiFi: everyone who sees the sheet can join your home network. A guest WiFi is safer.")) {
                    TapRow("Print") { make(net, share: false) }
                    TapRow("Share as PDF") { make(net, share: true) }
                }
            }
        }
        .page("House sheet", ui)
        .onAppear { texts = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
    }

    private func text(_ k: String) -> String { texts[k] ?? "" }
    private func save(_ k: String, _ v: String) { texts[k] = v; UserDefaults.standard.set(texts, forKey: key) }
    private static func isGuest(_ n: J) -> Bool { n["guest"].bool || n["network"].string == "guest" || n["id"].string.hasPrefix("guest") }

    /// The one that was picked, else the guest WiFi. The home WiFi only if somebody picks it.
    private func picked(_ nets: [J]) -> J? {
        if text("wifi") == Self.none { return nil }
        return nets.first { $0["ssid"].string == text("wifi") } ?? nets.first { Self.isGuest($0) }
    }

    private func pick(_ nets: [J]) {
        ui.choose("Which WiFi?", nets.map { Option($0["ssid"].string, Self.isGuest($0) ? "Guest WiFi: internet only" : "Home WiFi") } + [Option("No WiFi on the sheet")]) { i in
            save("wifi", i < nets.count ? nets[i]["ssid"].string : Self.none)
        }
    }

    private func edit(_ k: String, _ title: String, _ hint: String) {
        ui.form(title, [Field(title, text(k), hint: hint)]) { v in save(k, String(v[0].trimmed.prefix(200))) }
    }

    @MainActor private func make(_ net: J?, share: Bool) {
        let name = app.current?.name ?? "Home", texts = self.texts, api = app.api
        Task {
            do {
                var ssid = "", pass = "", code: UIImage?
                if let net, app.can("wifi", "guest") {
                    let full = try await api.get("wifi", "reveal=1")
                    guard let n = (full["networks"].array + full["guest"]["networks"].array).first(where: { $0["id"].string == net["id"].string }) else { throw AppError("This WiFi is gone.") }
                    ssid = n["ssid"].string; pass = n["key"].string
                    code = Wifi.qrImage(Wifi.qrText(ssid, pass, n["encryption"].string, n["hidden"].bool))
                }
                guard let pdf = SheetPage(name: name, ssid: ssid, pass: pass, code: code, texts: texts).pdf() else { throw AppError("The page could not be drawn.") }
                if share {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("House sheet.pdf")
                    try pdf.write(to: url)
                    ui.sheetOnly { SheetShare(url: url) }
                } else {
                    let info = UIPrintInfo(dictionary: nil)
                    info.jobName = "House sheet"; info.outputType = .general
                    let c = UIPrintInteractionController.shared
                    c.printInfo = info; c.printingItem = pdf
                    c.present(animated: true)
                }
            } catch { app.show("Failed: " + error.localizedDescription) }
        }
    }
}

struct SheetShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

/// The printed page itself: A4, always black on white.
private struct SheetPage: View {
    let name: String, ssid: String, pass: String
    let code: UIImage?
    let texts: [String: String]

    private func t(_ k: String) -> String { texts[k] ?? "" }

    private var steps: [String] {
        let modem = t("modem"), place = t("router"), plug = t("plug")
        var s = ["Look whether other phones have the same problem. If not, turn WiFi off and on again on yours."]
        s.append("Pull the plug of the router" + (place.isEmpty ? "" : " (\(place))") + (plug.isEmpty ? "" : ". The plug: \(plug)") + "." + (modem.isEmpty ? "" : " Also the modem: \(modem)."))
        s.append("Wait 10 seconds" + (modem.isEmpty ? ", then plug it in again." : ", plug in the modem, wait 2 minutes, then plug in the router."))
        s.append("Wait 3 minutes. Don't press the small reset button: it deletes all settings.")
        if !t("provider").isEmpty { s.append("Still nothing? Call \(t("provider")).") }
        return s
    }

    private func head(_ s: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(s).font(.system(size: 20, weight: .bold)); Rectangle().fill(Color.gray).frame(height: 1) }.padding(.top, 18)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.system(size: 30, weight: .bold))
            if let code {
                head("WiFi")
                HStack(spacing: 20) {
                    Image(uiImage: code).interpolation(.none).resizable().frame(width: 165, height: 165)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Name").foregroundColor(.gray)
                        Text(ssid).font(.system(size: 22, weight: .bold))
                        if !pass.isEmpty {
                            Text("Password").foregroundColor(.gray).padding(.top, 8)
                            Text(pass).font(.system(size: 22, weight: .bold))
                        }
                        Text("Point the phone's camera at the square and tap the message.").foregroundColor(.gray).padding(.top, 8)
                    }
                }
            }
            head("No internet?")
            ForEach(steps.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 8) { Text("\(i + 1).").bold(); Text(steps[i]).fixedSize(horizontal: false, vertical: true) }
            }
            if !t("me").isEmpty || !t("more").isEmpty {
                head("Good to know")
                if !t("me").isEmpty { Text("Questions? Call \(t("me")).") }
                if !t("more").isEmpty { Text(t("more")).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 14))
        .foregroundColor(.black)
        .padding(42)
        .frame(width: 595, height: 842, alignment: .topLeading)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    @MainActor func pdf() -> Data? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let out = CGDataConsumer(data: data), let pdf = CGContext(consumer: out, mediaBox: &box, nil) else { return nil }
        ImageRenderer(content: self).render { _, draw in
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return data as Data
    }
}
