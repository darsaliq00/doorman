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
            .page(guest ? "Visitor cards" : "Passwords per person", ui)
    }

    private func page(_ s: J) -> some View {
        let list = s["list"].array.sorted { guest ? $0["until"].int < $1["until"].int : $0["made"].int < $1["made"].int }
        let why = s["why"].string
        return List {
            Section(footer: Text(about(s))) {
                if guest && why.hasPrefix("set up guest WiFi") { Text("You have no guest WiFi yet").subtitle("Visitor cards are for the guest WiFi. Set it up under WiFi, Guest WiFi.") }
                else if !why.isEmpty { Text("Not possible here").subtitle(why.capitalizedFirst + ".") }
                else if guest && !s["enabled"].bool { Text("Guest WiFi is off").subtitle("Turn it on to make a pass.") }
                else if change { TapRow(guest ? "New visitor card" : "Add person") { if guest { newPass(s) } else { which(s, nil) { newPerson(s, $0) } } } }
            }
            if why.isEmpty {
                if !list.isEmpty {
                    Section(guest ? "Cards that work now" : "People") {
                        ForEach(list, id: \.["id"].string) { k in
                            if change { TapRow(name(k), text(k)) { pick(k, s) } } else { Text(name(k)).subtitle(text(k)) }
                        }
                    }
                }
                if guest && !s["past"].array.isEmpty { earlier(s["past"].array) }
                Section(footer: Text(note(s))) {
                    if s["on"].bool && change {
                        TapRow(guest ? "Turn off visitor cards" : "Turn off passwords per person", "Only the usual password works then", danger: true) {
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

    private func earlier(_ past: [J]) -> some View {
        Section(header: Text("Earlier visitors"), footer: Text("Kept on the router for 30 days. Only the owner sees it, and people who may look after the guest WiFi.")) {
            ForEach(Array(past.prefix(30).enumerated()), id: \.offset) { _, v in
                Text(name(v)).subtitle(([at(v["came"].int) + " to " + at(v["left"].int)] + v["devices"].strings).joined(separator: " · "))
            }
            TapRow("Clear this list") {
                ui.ask("Clear the earlier visitors?", "The router forgets who came and when. Cards that work now stay.", "Clear", danger: true) {
                    app.act("Cleared") { try await app.api.post("visits_clear") }
                }
            }
        }
    }
    /// The time, with the day unless it is today.
    private func at(_ t: Int) -> String {
        let d = Date(timeIntervalSince1970: Double(t))
        return Calendar.current.isDateInToday(d) ? Clock.time(t) : d.formatted(date: .abbreviated, time: .shortened)
    }
    private func long(_ h: Int) -> String { h == 168 ? "1 week" : h == 24 ? "1 day" : h % 24 == 0 ? "\(h / 24) days" : plural(h, "hour") }

    private func about(_ s: J) -> String {
        guest ? "A card for one visitor, for \"\(s["ssid"].text ?? "your guest WiFi")\". They scan its QR code and are online, with nothing to type. It stops by itself" + (s["from_first"].bool ? ", and you see when they came and left." : ".")
            : "Everyone joins \"\(s["ssid"].string)\", each with a password of their own. Take one away and only that person's devices leave; nobody else has to do anything. The usual password keeps working."
    }
    private func note(_ s: J) -> String {
        if s["on"].bool {
            return "This WiFi uses WPA2 while this is on: WPA3 allows only one password." + (guest ? "" : " On a 6 GHz network, which is WPA3 only, just the usual password works.")
        }
        return (s["wpa3"].bool ? "The first one changes this WiFi from WPA3 to WPA2, because WPA3 allows only one password. " : "")
            + "WiFi restarts for a few seconds at the first one, and not for the ones after it."
    }
    private func name(_ k: J) -> String { k["name"].text ?? "Visitor" }
    private func text(_ k: J) -> String {
        let devices = k["devices"].array.map { $0["name"].string }
        let used = devices.isEmpty ? "Not used yet" : "Used by " + devices.joined(separator: ", ")
        if !guest { return (k["band"].text.map { "Only " + WifiCopy.band($0) + " · " } ?? "") + used }
        var parts: [String] = []
        let came = k["came"].int
        if k["here"].bool { parts.append("Here since " + at(came)) } else if came > 0 { parts.append("Came " + at(came) + ", last here " + at(k["seen"].int)) }
        if k["hours"].int > 0 { parts.append("Works for \(long(k["hours"].int)) from when they join") }
        else { parts.append(formatDuration(max(60, k["until"].int - Int(Date().timeIntervalSince1970))) + " left") }
        if came == 0 || !devices.isEmpty { parts.append(used) }
        return parts.joined(separator: " · ")
    }
    private func first(_ s: J) -> String? {
        s["on"].bool ? nil : "WiFi restarts for a few seconds" + (s["wpa3"].bool ? " and changes from WPA3 to WPA2, which more than one password needs." : ".")
    }

    /// The bands a password can be for: none to choose from with one band, or a router before 4.13.0.
    private func bands(_ s: J) -> [J] {
        var seen: Set<String> = []
        let l = s["bands"].array.filter { seen.insert($0["band"].string).inserted }
        return l.count > 1 ? l : []
    }

    /// Asks which WiFi a password works on, and hands over its band: "" for all.
    private func which(_ s: J, _ now: String?, _ then: @escaping (String) -> Void) {
        let l = bands(s)
        if l.isEmpty { then(""); return }
        let all = Option("All of them" + (now == "" ? " (now)" : ""), "The phone picks the best one")
        let each = l.map { b in
            Option("Only " + WifiCopy.band(b["band"].string) + (now == b["band"].string ? " (now)" : ""), b["ssid"].string + (b["enabled"].bool ? "" : ", off now"))
        }
        ui.choose("Which WiFi does it work on?", [all] + each) { i in
            if i == 0 { then(""); return }
            let name = l[i - 1]["ssid"].string, band = l[i - 1]["band"].string
            // One name for several bands: a phone can't tell them apart before it tries.
            if l.filter({ $0["ssid"].string == name }).count > 1 {
                ui.ask("Both have the same name", "A phone sees one WiFi called \"\(name)\". It can try the other band first and say that the password is wrong. Give the bands different names to avoid that.", "Use it anyway") { then(band) }
            } else { then(band) }
        }
    }

    private func newPerson(_ s: J, _ band: String) {
        ui.form("Add person", [Field("Name", "", hint: "Sara", needed: true), Field("Password (optional)", "", .secret, hint: "Empty: the router makes one up")], note: first(s), button: "Add") { v in
            if !v[1].isEmpty && !(8...63).contains(v[1].utf8.count) { app.show("The password needs 8 to 63 characters"); return }
            var b: [String: Any] = ["net": net, "name": v[0]]
            if !v[1].isEmpty { b["key"] = v[1] }
            if !band.isEmpty { b["band"] = band }
            add(b)
        }
    }

    private func newPass(_ s: J) {
        let hours = [2, 4, 12, 24, 72, 168]
        func who(_ h: Int, _ later: Bool) {
            ui.form("New visitor card", [Field("For whom? (optional)", "", hint: "Anna")], note: first(s), button: "Make card") { v in
                add(["net": net, "name": v[0], "hours": h, "from_first": later])
            }
        }
        ui.choose("How long does it work?", hours.map { Option(long($0)) }) { i in
            if !s["from_first"].bool { who(hours[i], false); return }
            ui.choose("\(long(hours[i])), from when?", [Option("From now"), Option("From when they join", "For a card you send before the visit")]) { w in who(hours[i], w == 1) }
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
        if guest { card(k, ssid); return }
        ui.open {
            QRView(title: name(k), payload: Wifi.qrText(ssid, k["key"].string, "psk2", false),
                   note: "Scan with a phone camera to join \"\(ssid)\".", secret: "Password: " + k["key"].string)
        }
    }

    /// The card to show on this phone or to send.
    private func card(_ k: J, _ ssid: String) {
        let works = k["hours"].int > 0 ? "Works for \(long(k["hours"].int)), from when you join"
            : "Works until " + Date(timeIntervalSince1970: k["until"].double).formatted(date: .abbreviated, time: .shortened)
        let c = VisitorCard(name: k["name"].string, ssid: ssid, key: k["key"].string, works: works)
        ui.open { VisitorCardView(card: c, title: name(k)) }
    }

    private func pick(_ k: J, _ s: J) {
        let id = k["id"].string, band = k["band"].string
        let more = guest || bands(s).isEmpty ? [] : [Option("Which WiFi it works on", "Now: " + (band.isEmpty ? "all of them" : "only " + WifiCopy.band(band)))]
        ui.choose(name(k), [guest ? Option("Show or send the card", "With the QR code") : Option("Show QR code", "And the password"),
                            Option("Remove", guest ? "Its devices leave the guest WiFi now" : "The devices that used this password leave the WiFi now")] + more) { i in
            if i == 2 {
                which(s, band) { b in
                    app.act("Saved") {
                        try await app.api.post("wifikey_set", ["id": id, "band": b])
                        await WifiCopy.after(app, ui)
                    }
                }
                return
            }
            if i == 0 {
                Task {
                    do {
                        let all = try await app.api.get("wifikeys", "reveal=1")[net]
                        guard let full = all["list"].array.first(where: { $0["id"].string == id }) else { throw AppError("this password is gone") }
                        qr(full, full["ssid"].text ?? all["ssid"].string)
                    } catch { app.show("Failed: " + error.localizedDescription) }
                }
                return
            }
            ui.ask("Remove \(name(k))?", (guest ? "This card" : "This password") + " stops working" + (guest ? "." : ". Everyone else stays connected."), "Remove", danger: true) {
                app.act("Removed") {
                    try await app.api.post("wifikey_del", ["id": id])
                    if !guest { await WifiCopy.after(app, ui) }
                }
            }
        }
    }
}

/// A visitor card as a picture: always dark on white, so every camera reads the code.
struct VisitorCard: View {
    let name: String
    let ssid: String
    let key: String
    let works: String

    var body: some View {
        VStack(spacing: 6) {
            Color(red: 0.12, green: 0.44, blue: 0.82).frame(height: 8)
            Text(name.isEmpty ? "Welcome" : "Welcome, \(name)").font(.title.bold()).padding(.top, 14)
            Text("Point your camera at the code to join the WiFi").font(.footnote).foregroundStyle(Color(white: 0.4))
            if let img = Wifi.qrImage(Wifi.qrText(ssid, key, "psk2", false)) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(width: 230, height: 230).padding(.vertical, 8)
            }
            Text("WiFi").font(.caption).foregroundStyle(Color(white: 0.4))
            Text(ssid).font(.title3.bold())
            Text("Password").font(.caption).foregroundStyle(Color(white: 0.4)).padding(.top, 4)
            Text(key).font(.title3.bold())
            Text(works).font(.footnote).foregroundStyle(Color(white: 0.4)).padding(.top, 8).padding(.bottom, 18)
        }
        .lineLimit(1).minimumScaleFactor(0.5).multilineTextAlignment(.center)
        .foregroundStyle(Color.black)
        .frame(width: 320).background(Color.white)
    }
}

struct VisitorCardView: View {
    let card: VisitorCard
    let title: String
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @StateObject private var ui = Popups()

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                card.clipShape(RoundedRectangle(cornerRadius: 18))
                Button("Send") { send() }.buttonStyle(.borderedProminent)
            }.padding().frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .popups(ui)
    }

    private func send() {
        let r = ImageRenderer(content: card)
        r.scale = 3
        guard let data = r.uiImage?.pngData(), let url = try? shareFile("Visitor card.png", data) else { app.show("The picture could not be made"); return }
        ui.sheetOnly { SheetShare(url: url) }
    }
}
