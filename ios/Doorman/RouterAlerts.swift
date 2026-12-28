import SwiftUI

/// Router, Alerts sent by the router: straight from the router to ntfy,
/// Telegram, Discord or any other address, also while the phone sleeps.
struct RouterAlertsView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("push", since: "4.6.0") }) { d in
            let services = d["services"].array
            let now = services.first { $0["id"].string == d["service"].string }
            List {
                if let now { sending(d, services, now); events(d) } else {
                    Section {
                        Text("Where should they go?").subtitle("The router can send its alerts itself, to an app or chat you already use. They arrive while this phone sleeps, and on phones without Doorman.")
                        TapRow("Choose a service") { pick(services, d) }
                    }
                }
                Section { Note("They go straight from your router to the service you choose, not through Doorman. That service can read them, with device names in them. What children do online is never sent.") }
            }
        }
        .page("Alerts sent by the router", ui)
    }

    @ViewBuilder private func sending(_ d: J, _ services: [J], _ now: J) -> some View {
        Section {
            SwitchRow("Send alerts", "The address and your choices stay when this is off", on: d["on"].bool) { on in
                set(on ? "The router sends alerts" : "Off. Your settings stay", ["on": on])
            }
            TapRow(now["title"].string, [d["where"].string, "Change where alerts go"].filter { !$0.isEmpty }.joined(separator: "\n")) { pick(services, d) }
            TapRow("Send a test alert", "Goes out right now, also while alerts are off") {
                app.act("Sent. Look for it in \(now["title"].string)") { try await app.api.post("push_test") }
            }
        }
        if let problem = d["error"].text {
            let waiting = d["waiting"].int
            let more = waiting > 0 ? " \(waiting) waiting: the router tries again." : ""
            Section { DotRow(.red, "The last alert didn't arrive", problem.capitalizedFirst + "." + more) }
        }
    }

    private func events(_ d: J) -> some View {
        let list = d["events"].array
        return Section(header: Text("Which alerts"), footer: Text("Every alert starts with the router's name. The same alert comes at most every 5 minutes. While the internet is down nothing can be sent: you hear about it, and how long it took, when it is back.")) {
            ForEach(list, id: \.["id"].string) { e in
                SwitchRow(e["title"].string, e["note"].string.isEmpty ? nil : e["note"].string, on: e["on"].bool) { on in
                    let id = e["id"].string
                    let ids = list.filter { $0["id"].string == id ? on : $0["on"].bool }.map { $0["id"].string }
                    set("Saved", ["events": ids])
                }
            }
        }
    }

    private func set(_ done: String, _ v: [String: Any]) {
        app.act(done) { try await app.api.post("push_set", ["set": v]) }
    }

    private func pick(_ services: [J], _ d: J) {
        let about = ["ntfy": "Free app, no account. Also your own server", "telegram": "Through a bot you make in a minute",
                     "discord": "Into a channel of your server", "webhook": "Any address that takes a POST with JSON"]
        ui.choose("Send alerts to", services.map { Option($0["title"].string, about[$0["id"].string]) }, now: services.firstIndex { $0["id"].string == d["service"].string }) { i in
            form(services[i], d)
        }
    }

    private static func help(_ id: String) -> String {
        switch id {
        case "ntfy": return "1. Install the ntfy app and tap + to subscribe to a topic.\n2. Give the topic a long name nobody can guess: whoever knows it can read your alerts.\n3. Type its address here, for example https://ntfy.sh/home-x7k2m9q4. The token is only for servers with a login."
        case "telegram": return "1. In Telegram, write to @BotFather: /newbot. It answers with the bot's token.\n2. Open your new bot and tap Start.\n3. Write to @userinfobot: it tells you your chat ID, a number."
        case "discord": return "In Discord on a computer: Edit channel, Integrations, Webhooks, New webhook, Copy webhook URL."
        default: return "The router sends a POST with JSON: router, event, title, text, urgent and time. The token goes along as \"Authorization: Bearer\"."
        }
    }

    private func form(_ s: J, _ d: J) {
        let id = s["id"].string, same = d["service"].string == id
        let names = s["needs"].strings + s["optional"].strings, needed = s["needs"].strings
        let fields: [Field] = names.map { k in
            let has = same && d["has_" + k].bool, hint = has ? "Empty keeps the one you have" : ""
            switch k {
            case "url": return Field(id == "ntfy" ? "Topic address" : id == "discord" ? "Webhook URL" : "Address", "", .address, hint: hint, needed: !has)
            case "token": return Field(id == "telegram" ? "Bot token" : "Token (optional)", "", .secret, hint: hint, needed: needed.contains(k) && !has)
            default: return Field("Chat ID", "", .address, hint: hint, needed: !has)
            }
        }
        ui.form(s["title"].string, fields, note: RouterAlertsView.help(id)) { v in
            var out: [String: Any] = ["on": true, "service": id]
            for (i, k) in names.enumerated() { out[k] = v[i].trimmed }
            set("Saved. Send a test to see if it arrives", out)
        }
    }
}
