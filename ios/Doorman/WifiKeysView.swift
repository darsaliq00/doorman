import SwiftUI

// More than one password on one WiFi (router: wifikeys.uc). At home one per
// person, so one can be taken away without a new password for everyone. On the
// guest WiFi a pass that stops working after some hours.

struct WifiKeysView: View {
    let guest: Bool
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    private var net: String { guest ? "guest" : "home" }
    private var change: Bool { app.can(guest ? "guest" : "wifi") }

    var body: some View {
        Loader(load: { try await $0.need("wifikeys", since: "4.8.0") }) { d in page(d[net]) }
            .page(guest ? "Guest passes" : "Passwords per person", ui)
    }

    private func page(_ s: J) -> some View {
        let list = s["list"].array.sorted { guest ? $0["until"].int < $1["until"].int : $0["made"].int < $1["made"].int }
        let why = s["why"].string
        return List {
            Section(footer: Text(about(s))) {
                if !why.isEmpty { Text("Not possible here").subtitle(why.capitalizedFirst + ".") }
                else if guest && !s["enabled"].bool { Text("Guest WiFi is off").subtitle("Turn it on to make a pass.") }
                else if change { TapRow(guest ? "New guest pass" : "Add person") { if guest { newPass(s) } else { newPerson(s) } } }
            }
            if why.isEmpty {
                if !list.isEmpty {
                    Section(guest ? "Passes that work now" : "People") {
                        ForEach(list, id: \.["id"].string) { k in
                            if change { TapRow(name(k), text(k)) { pick(k) } } else { Text(name(k)).subtitle(text(k)) }
                        }
                    }
                }
                Section(footer: Text(note(s))) {
                    if s["on"].bool && change {
                        TapRow(guest ? "Turn off guest passes" : "Turn off passwords per person", "Only the usual password works then", danger: true) {
                            ui.ask("Turn off?", (list.isEmpty ? "" : "\(plural(list.count, "password")) will stop working. ") + "WiFi restarts for a few seconds.", "Turn off", danger: true) {
                                app.act("Turned off") {
                                    try await app.api.change("wifikeys_set", ["net": net, "on": false])
                                    if !guest { await WifiCopy.after(app, ui) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func about(_ s: J) -> String {
        guest ? "A guest pass is a password for \"\(s["ssid"].text ?? "your guest WiFi")\" that stops working after some hours. Guests scan its QR code and are online, with nothing to type."
            : "Everyone joins \"\(s["ssid"].string)\", each with a password of their own. Take one away and only that person's devices leave; nobody else has to do anything. The usual password keeps working."
    }
    private func note(_ s: J) -> String {
        if s["on"].bool {
            return "This WiFi uses WPA2 while this is on: WPA3 allows only one password." + (guest ? "" : " On a 6 GHz network, which is WPA3 only, just the usual password works.")
        }
        return (s["wpa3"].bool ? "The first one changes this WiFi from WPA3 to WPA2, because WPA3 allows only one password. " : "")
            + "WiFi restarts for a few seconds at the first one, and not for the ones after it."
    }
    private func name(_ k: J) -> String { k["name"].text ?? "Guest pass" }
    private func text(_ k: J) -> String {
        let devices = k["devices"].array.map { $0["name"].string }
        let used = devices.isEmpty ? "Not used yet" : "Used by " + devices.joined(separator: ", ")
        if !guest { return used }
        return formatDuration(max(60, k["until"].int - Int(Date().timeIntervalSince1970))) + " left · " + used
    }
    private func first(_ s: J) -> String? {
        s["on"].bool ? nil : "WiFi restarts for a few seconds" + (s["wpa3"].bool ? " and changes from WPA3 to WPA2, which more than one password needs." : ".")
    }

    private func newPerson(_ s: J) {
        ui.form("Add person", [Field("Name", "", hint: "Sara", needed: true), Field("Password (optional)", "", .secret, hint: "Empty: the router makes one up")], note: first(s), button: "Add") { v in
            if !v[1].isEmpty && !(8...63).contains(v[1].utf8.count) { app.show("The password needs 8 to 63 characters"); return }
            var b: [String: Any] = ["net": net, "name": v[0]]
            if !v[1].isEmpty { b["key"] = v[1] }
            add(b)
        }
    }

    private func newPass(_ s: J) {
        let hours = [2, 4, 12, 24, 72, 168]
        ui.choose("How long does it work?", [Option("2 hours"), Option("4 hours"), Option("12 hours"), Option("1 day"), Option("3 days"), Option("1 week")]) { i in
            ui.form("New guest pass", [Field("For whom? (optional)")], note: first(s), button: "Make pass") { v in
                add(["net": net, "name": v[0], "hours": hours[i]])
            }
        }
    }

    private func add(_ body: [String: Any]) {
        app.act {
            let k = try await app.api.change("wifikey_add", body)
            qr(k, k["ssid"].string)
            if !guest { await WifiCopy.after(app, ui) }
        }
    }

    private func qr(_ k: J, _ ssid: String) {
        let until = guest ? "\nWorks until " + Date(timeIntervalSince1970: k["until"].double).formatted(date: .abbreviated, time: .shortened) + "." : ""
        ui.open {
            QRView(title: name(k), payload: Wifi.qrText(ssid, k["key"].string, "psk2", false),
                   note: "Scan with a phone camera to join \"\(ssid)\"." + until, secret: "Password: " + k["key"].string)
        }
    }

    private func pick(_ k: J) {
        let id = k["id"].string
        ui.choose(name(k), [Option("Show QR code", "And the password"),
                            Option("Remove", guest ? "Its devices leave the guest WiFi now" : "The devices that used this password leave the WiFi now")]) { i in
            if i == 0 {
                Task {
                    do {
                        let all = try await app.api.get("wifikeys", "reveal=1")[net]
                        guard let full = all["list"].array.first(where: { $0["id"].string == id }) else { throw AppError("this password is gone") }
                        qr(full, all["ssid"].string)
                    } catch { app.show("Failed: " + error.localizedDescription) }
                }
                return
            }
            ui.ask("Remove \(name(k))?", "This password stops working" + (guest ? "." : ". Everyone else stays connected."), "Remove", danger: true) {
                app.act("Removed") {
                    try await app.api.post("wifikey_del", ["id": id])
                    if !guest { await WifiCopy.after(app, ui) }
                }
            }
        }
    }
}
