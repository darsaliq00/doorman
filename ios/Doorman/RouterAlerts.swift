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

    /// The two services with a bot of your own, and what people call them.
    private static func botApp(_ id: String) -> String { id == "telegram" ? "Telegram" : id == "discordbot" ? "Discord" : "" }

    @ViewBuilder private func sending(_ d: J, _ services: [J], _ now: J) -> some View {
        let bot = RouterAlertsView.botApp(now["id"].string)
        Section {
            SwitchRow("Send alerts", "The address and your choices stay when this is off", on: d["on"].bool) { on in
                set(on ? "The router sends alerts" : "Off. Your settings stay", ["on": on])
            }
            TapRow(now["title"].string, [d["where"].string, "Change where alerts go"].filter { !$0.isEmpty }.joined(separator: "\n")) { pick(services, d) }
            TapRow("Send a test alert", "Goes out right now, also while alerts are off") {
                app.act("Sent. Look for it in \(now["title"].string)") { try await app.api.post("push_test") }
            }
            // Newer than 4.8.4. They decide about devices, so only for who may do that.
            if !bot.isEmpty && d.has("buttons") && app.can("devices") {
                if d["buttons_ok"].bool {
                    SwitchRow("Buttons under new devices", "Approve, allow for 24 hours or block a device right in \(bot)", on: d["buttons"].bool) { on in
                        if !on { set("Buttons are off", ["buttons": false]) } else {
                            ui.ask("Decide in \(bot)?", RouterAlertsView.buttons(bot), "Turn on") { set("The next new device comes with buttons", ["buttons": true]) }
                        }
                    }
                } else {
                    Text("Buttons under new devices").subtitle("Only in a private chat with the bot: the \(bot == "Discord" ? "user ID" : "chat ID") must be your own number, not a group or channel")
                }
            }
            // Newer than 4.8.4 too. It can do a bit of everything, so only the owner hands it out.
            if !bot.isEmpty && d.has("menu") && app.isOwner {
                if d["buttons_ok"].bool {
                    SwitchRow("Menu in \(bot)", "Send /menu to your bot: devices, family, ping, guest WiFi and more", on: d["menu"].bool) { on in
                        if !on { set("The menu is off", ["menu": false]) } else {
                            ui.ask("Turn on the menu?", RouterAlertsView.menu(bot), "Turn on") { set("On. Send /menu to your bot in a few seconds", ["menu": true]) }
                        }
                    }
                }
                if d["menu"].bool {
                    SwitchRow("Restarting from the menu", "Reconnect the internet, restart the WiFi or the router. It asks a second time", on: d["big"].bool) { on in
                        if !on { set("Off", ["big": false]) } else {
                            ui.ask("Allow restarting?", "Whoever can open your \(bot) can then cut everyone off for a few minutes. After a restart or a reconnect the bot is back by itself.", "Turn on") { set("On. Send /menu again", ["big": true]) }
                        }
                    }
                }
                TapRow("Give the bot Doorman's picture", "And a short description. Its name stays as you chose it") {
                    app.act {
                        let r = try await app.api.post(bot == "Discord" ? "discord_look" : "telegram_look")
                        app.show(r["photo"].bool ? "Done. \(bot) may show the old picture for a while" : "The text is set, but \(bot) didn't take the picture")
                    }
                }
            }
        }
        if let stuck = d["buttons_error"].text {
            Section { DotRow(.red, "Buttons and menu don't work right now", stuck.capitalizedFirst + ".") }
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
                     "discord": "Into a channel of your server. Alerts only", "discordbot": "Your own bot, with buttons and a menu", "webhook": "Any address that takes a POST with JSON"]
        ui.choose("Send alerts to", services.map { Option($0["title"].string, about[$0["id"].string]) }, now: services.firstIndex { $0["id"].string == d["service"].string }) { i in
            if services[i]["id"].string == "telegram" && d.has("menu") && app.isOwner {
                ui.open { TelegramLinkView(byHand: { form(services[i], d) }) }
            } else if services[i]["id"].string == "discordbot" && app.isOwner {
                ui.open { DiscordLinkView(needs: d["discord_needs"].strings, byHand: { form(services[i], d) }) }
            } else { form(services[i], d) }
        }
    }

    private static func buttons(_ bot: String) -> String { "Alerts about new devices get the buttons Approve, 24 hours and Block, and Undo for 5 minutes afterwards. This works with protection on.\n\nWhoever can open your \(bot) can then let devices into your network, so protect it with a passcode and two-step verification. Only taps from your own account count.\n\nThe router asks \(bot) whether you tapped, only while an alert waits for an answer. Nothing is opened to the internet.\n\nUse a bot that is for this router alone." }

    private static func menu(_ bot: String) -> String { "Send /menu to your bot and it answers with buttons: who is online and who is home, ping, speed test, pausing a child's devices, extra time, guest WiFi, ad blocking, blocking a website, lights, reports and more.\n\nAlerts get buttons too: when a child asks for more time (turn that alert on above), you answer right there.\n\nWhoever can open your \(bot) can then do these things, so protect it with a passcode and two-step verification. Only your own account counts.\n\nThe router stays in touch with \(bot) all the time for this: a few MB of memory, and " + (bot == "Discord" ? "a little data" : "about 10 MB of data a day") + ". Names of your devices go through \(bot)." }

    private static func help(_ id: String) -> String {
        switch id {
        case "ntfy": return "1. Install the ntfy app and tap + to subscribe to a topic.\n2. Give the topic a long name nobody can guess: whoever knows it can read your alerts.\n3. Type its address here, for example https://ntfy.sh/home-x7k2m9q4. The token is only for servers with a login."
        case "telegram": return "1. In Telegram, write to @BotFather: /newbot. It answers with the bot's token.\n2. Open your new bot and tap Start.\n3. Write to @userinfobot: it tells you your chat ID, a number."
        case "discordbot": return "1. The token: discord.com/developers/applications, your application, Bot, Reset Token.\n2. Add the bot to a server that you are in.\n3. Your user ID: in Discord turn on Settings, Advanced, Developer Mode. Then open your profile, the three dots, Copy User ID."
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
            case "token": return Field(!RouterAlertsView.botApp(id).isEmpty ? "Bot token" : "Token (optional)", "", .secret, hint: hint, needed: needed.contains(k) && !has)
            default: return Field(id == "discordbot" ? "Your user ID" : "Chat ID", "", .address, hint: hint, needed: !has)
            }
        }
        ui.form(s["title"].string, fields, note: RouterAlertsView.help(id)) { v in
            var out: [String: Any] = ["on": true, "service": id]
            for (i, k) in names.enumerated() { out[k] = v[i].trimmed }
            set("Saved. Send a test to see if it arrives", out)
        }
    }
}

/// Connecting a Telegram bot: paste what @BotFather wrote, open the bot, tap
/// Start. The router finds out by itself whose chat it is (telegram.uc).
struct TelegramLinkView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let byHand: () -> Void
    @State private var bot = ""
    @State private var link: URL?
    @State private var problem = ""
    @State private var busy = false

    var body: some View {
        List {
            if let link {
                Section(footer: Text("This closes by itself when it worked.")) {
                    Text("Open @\(bot) and tap Start at the bottom.")
                    Button("Open my bot") { openURL(link) }
                }
            } else {
                Section("1. Make a bot") {
                    Text("Send /newbot to BotFather. Choose any name; the second one has to end in \"bot\". You have a bot already? Send /mybots instead and pick it, then API Token. No other program or router may use the same bot.")
                    Button("Open BotFather") { openURL(URL(string: "https://t.me/BotFather?text=%2Fnewbot")!) }
                }
                Section("2. Paste its answer") {
                    Text("BotFather answers with a long message that has a token in it. Copy that message and come back.")
                    Button(busy ? "One moment…" : "Paste") { paste() }.disabled(busy)
                }
                Section(footer: Text("The router does the rest: your chat, the picture, the buttons and the menu. Whoever can open your Telegram can then let devices in and use the menu, so protect it with a passcode. Restarting from Telegram stays off.")) {
                    Button("Enter token and chat ID by hand") { byHand() }
                }
            }
            if !problem.isEmpty { Section { Text(problem).foregroundStyle(.red) } }
        }
        .navigationTitle("Connect Telegram").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancel() } } }
        .interactiveDismissDisabled(link != nil)
        .task(id: link) { if link != nil { await wait() } }
    }

    private func paste() {
        let text = UIPasteboard.general.string ?? ""
        guard let r = text.range(of: "[0-9]{5,15}:[A-Za-z0-9_-]{30,64}", options: .regularExpression) else {
            problem = "No token copied yet: copy BotFather's message first."
            return
        }
        let token = String(text[r])
        busy = true; problem = ""
        Task {
            do {
                let a = try await app.api.post("telegram_link", ["token": token, "buttons": true, "menu": true])
                // Only ever a page of Telegram.
                if let u = URL(string: a["link"].string), u.scheme == "https", u.host == "t.me" { bot = a["bot"].string; link = u } else { problem = "The router gave an odd link." }
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    private func wait() async {
        var missed = 0
        while !Task.isCancelled {
            do {
                let a = try await app.api.post("telegram_link", ["check": true], quiet: true)
                missed = 0
                if a["done"].bool {
                    let name = a["name"].string
                    dismiss()
                    app.act("Connected to \(name.isEmpty ? "your chat" : name). Send /menu to your bot") { _ = try? await app.api.post("telegram_look", quiet: true) }
                    return
                }
            } catch {
                if Task.isCancelled { return }
                // The phone may lose the router for a moment while Telegram is open.
                missed += 1
                if missed >= 5 { problem = error.localizedDescription; link = nil; return }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }

    private func cancel() {
        if link != nil { app.act { try await app.api.post("telegram_link", ["cancel": true], quiet: true) } }
        dismiss()
    }
}

/// Connecting a Discord bot: make it in the Developer Portal, paste its token,
/// add it to a server of one's own. Discord itself says whose bot it is, and
/// only that person counts (discord.uc).
struct DiscordLinkView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let needs: [String]
    let byHand: () -> Void
    @State private var installed = false
    @State private var bot = ""
    @State private var name = ""
    @State private var link: URL?
    @State private var hint = ""
    @State private var problem = ""
    @State private var busy = false

    var body: some View {
        List {
            if !needs.isEmpty && !installed {
                Section(footer: Text("Discord tells a bot about your taps over a connection that the router keeps open, and this router can't make one yet. No port is opened to the internet.")) {
                    Text("The router needs \(needs.joined(separator: " and ")) from OpenWrt first: 1 to 6 MB of storage.")
                    Button(busy ? "Installing…" : "Install") { install() }.disabled(busy)
                }
            } else if let link {
                Section(footer: Text("Only \(name) can use it: the Discord account that made it. This closes by itself when it worked.")) {
                    Text("Add \(bot) to a server that you are in. It asks for no rights there.")
                    Button("Add my bot") { openURL(link) }
                }
                if !hint.isEmpty { Section { Text(hint.capitalizedFirst + ".") } }
            } else {
                Section("1. Make a bot") {
                    Text("Sign in on Discord's page, tap New Application and give it a name. In its menu open Bot, tap Reset Token and copy the token. Treat it like a password. No other program or router may use the same bot.")
                    Button("Open Discord's page") { openURL(URL(string: "https://discord.com/developers/applications")!) }
                }
                Section("2. Paste its token") {
                    Button(busy ? "One moment…" : "Paste") { paste() }.disabled(busy)
                }
                Section(footer: Text("Next you add the bot to a server that you are in; an empty one of your own is fine. After that it writes to you in a private chat. Whoever can open your Discord can then let devices in and use the menu, so protect it with two-step verification. Restarting from Discord stays off.")) {
                    Button("Enter token and user ID by hand") { byHand() }
                }
            }
            if !problem.isEmpty { Section { Text(problem).foregroundStyle(.red) } }
        }
        .navigationTitle("Connect Discord").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancel() } } }
        .interactiveDismissDisabled(link != nil)
        .task(id: link) { if link != nil { await wait() } }
    }

    private func install() {
        busy = true; problem = ""
        Task {
            do {
                for p in needs { _ = try await app.api.post("install", ["package": p]) }
                installed = true
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    private func paste() {
        let text = UIPasteboard.general.string ?? ""
        guard let r = text.range(of: "[A-Za-z0-9_-]{18,40}\\.[A-Za-z0-9_-]{4,12}\\.[A-Za-z0-9_-]{20,90}", options: .regularExpression) else {
            problem = "No token copied yet: tap Reset Token, then Copy."
            return
        }
        let token = String(text[r])
        busy = true; problem = ""
        Task {
            do {
                let a = try await app.api.post("discord_link", ["token": token, "buttons": true, "menu": true])
                // Only ever Discord's own page for adding a bot.
                if let u = URL(string: a["link"].string), u.scheme == "https", u.host == "discord.com", u.path == "/oauth2/authorize" {
                    bot = a["bot"].string; name = a["name"].string; link = u
                } else { problem = "The router gave an odd link." }
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    private func wait() async {
        var missed = 0
        while !Task.isCancelled {
            do {
                let a = try await app.api.post("discord_link", ["check": true], quiet: true)
                missed = 0
                hint = a["hint"].string
                if a["done"].bool {
                    dismiss()
                    app.act("Connected. Send /menu to your bot in Discord") { _ = try? await app.api.post("discord_look", quiet: true) }
                    return
                }
            } catch {
                if Task.isCancelled { return }
                // The phone may lose the router for a moment while Discord is open.
                missed += 1
                if missed >= 5 { problem = error.localizedDescription; link = nil; return }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }

    private func cancel() {
        if link != nil { app.act { try await app.api.post("discord_link", ["cancel": true], quiet: true) } }
        dismiss()
    }
}
