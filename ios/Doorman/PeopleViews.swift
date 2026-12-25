import SwiftUI

/// Who may use the app on this router, and what they may do. Only the owner gets here.
struct PeopleView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var ui = Popups()

    var body: some View {
        Loader(load: { try await $0.need("users") }) { d in
            let access = Access(d)
            List {
                Section(footer: Text("Everyone also needs a way to reach the router over Tailscale: invite them to your tailnet, or share just the router with them from the Tailscale admin page (Share node).")) {
                    ForEach(d["users"].array, id: \.["id"].string) { u in row(u, access) }
                }
                Section(footer: Text(access.old ? Access.needs440 : "")) {
                    LinkRow("Invite someone", "Choose what they can do, then show them a QR code", icon: "person.badge.plus") { AccessView(access: access, person: nil) }
                }
            }
        }
        .page("People", ui)
    }

    @ViewBuilder private func row(_ u: J, _ access: Access) -> some View {
        let id = u["id"].string, name = u["name"].string
        if id == "owner" {
            Text("You (owner)").subtitle("Everything, including people")
        } else {
            LinkRow(name, access.text(u), icon: "person") { AccessView(access: access, person: u) }
                .swipeActions {
                    Button("Remove", role: .destructive) { AccessView.remove(u, app, ui) }
                }
        }
    }
}

/// What the owner can allow, as the router lists it: every permission, and ready-made sets of them.
struct Access {
    /// strong: with it someone can take over the whole router.
    struct Perm: Identifiable { let id, title, text: String; let strong: Bool }
    struct Ready: Identifiable { let id, title, text: String; let perms: Set<String> }

    let perms: [Perm]
    let sets: [Ready]
    /// Doorman 4.3 and older knows only viewers and admins.
    let old: Bool
    static let needs440 = "Single permissions and the Helper role need Doorman 4.4.0 on the router: Router, Check for updates."

    init(_ d: J) {
        let list = d["permissions"].array.map { Perm(id: $0["id"].string, title: $0["title"].string, text: $0["text"].string, strong: $0["strong"].bool) }
        let ready = d["roles"].array.map { Ready(id: $0["id"].string, title: $0["title"].string, text: $0["text"].string, perms: Set($0["perms"].strings)) }
        old = list.isEmpty || ready.isEmpty
        perms = old ? [] : list
        sets = !old ? ready : [Ready(id: "viewer", title: "Viewer", text: "Can look, can't change anything", perms: []),
                               Ready(id: "admin", title: "Admin", text: "Everything except managing people", perms: ["admin"])]
    }

    /// One line about someone.
    func text(_ u: J) -> String {
        if let s = sets.first(where: { $0.id == u["role"].string }) {
            let text = String(s.text.prefix(1)).lowercased() + String(s.text.dropFirst())
            return "\(s.title): \(text)"
        }
        let mine = Set(u["perms"].strings)
        return mine.isEmpty ? "Can only look" : perms.filter { mine.contains($0.id) }.map(\.title).joined(separator: ", ")
    }
}

/// What one person may do: the ready-made sets, and every permission to turn on. Without a person it invites a new one.
struct AccessView: View {
    let access: Access
    let person: J?
    private let before: Set<String>
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui = Popups()
    @State private var on: Set<String>

    // Someone new starts with nothing but looking.
    init(access: Access, person: J?) {
        let mine = Set(person?["perms"].strings ?? [])
        self.access = access
        self.person = person
        before = mine
        _on = State(initialValue: mine)
    }

    private var ready: Access.Ready? { access.sets.first { $0.perms == on } }

    var body: some View {
        List {
            // An older router can't change someone, only remove them.
            if person == nil || !access.old { readyMade }
            if !access.old { permissions }
            if person == nil || !access.old {
                Section { TapRow(person == nil ? "Next: their name" : "Save") { check() } }
            }
            if let person { manage(person) }
        }
        .page(person?["name"].string ?? "Invite someone", ui)
    }

    private var readyMade: some View {
        Section("Ready-made") {
            ForEach(access.sets) { s in
                Button { on = s.perms } label: { choice(s.title, s.text, s.id == ready?.id) }
            }
            if ready == nil { choice("Custom", "Just what is on below", true) }
        }
    }

    private func choice(_ title: String, _ text: String, _ chosen: Bool) -> some View {
        HStack {
            Text(title).foregroundStyle(Color.primary).subtitle(text)
            Spacer()
            if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor) }
        }
    }

    private var permissions: some View {
        Section(header: Text("Permissions"),
                footer: Text("Everyone can look at devices, WiFi names and the router's health. Inviting and removing people, permissions, and removing Doorman stay yours alone.")) {
            ForEach(access.perms) { p in
                SwitchRow(p.title, p.text + (p.strong ? "\nFull control of the router: only for someone you trust completely" : ""), on: on.contains(p.id)) { yes in
                    if yes { on.insert(p.id) } else { on.remove(p.id) }
                }
            }
        }
    }

    @ViewBuilder private func manage(_ u: J) -> some View {
        Section(footer: Text(access.old ? Access.needs440 : "")) {
            if !access.old {
                TapRow("Rename") {
                    ui.form("Rename", [Field("Name", u["name"].string, needed: true)]) { v in
                        app.act("Renamed") { try await app.api.post("user_set", ["id": u["id"].string, "name": v[0]]) }
                        dismiss()
                    }
                }
            }
            TapRow("Remove \(u["name"].string)", "Their app stops working with this router", danger: true) { AccessView.remove(u, app, ui) { dismiss() } }
        }
    }

    @MainActor static func remove(_ u: J, _ app: AppState, _ ui: Popups, then: @escaping () -> Void = {}) {
        ui.ask("Remove \(u["name"].string)?", "Their Doorman app stops working with this router at once.", "Remove", danger: true) {
            app.act("Removed") { try await app.api.post("user_del", ["id": u["id"].string]) }
            then()
        }
    }

    /// Asks once more before someone gets full control.
    private func check() {
        let strong = access.perms.filter { $0.strong && on.contains($0.id) && !before.contains($0.id) }.map { "\"" + $0.title + "\"" }
        if strong.isEmpty { save(); return }
        ui.ask("Give full control?", "With \(strong.joined(separator: " and ")) a person can change everything on this router, read its passwords, and get around the other permissions. Give it only to someone you trust completely.", "Give it", danger: true) { save() }
    }

    private func save() {
        var body: [String: Any] = ["role": ready?.id ?? "custom"]
        if ready == nil { body["perms"] = Array(on) }
        if let person {
            body["id"] = person["id"].string
            let set = body
            app.act("Saved. It counts at once") { try await app.api.post("user_set", set) }
            dismiss()
            return
        }
        let access = body
        ui.form("Their name", [Field("Name", needed: true)], button: "Invite") { v in
            var add = access
            add["name"] = v[0]
            let new = add
            Task {
                do {
                    let r = try await app.api.post("user_add", new)
                    ui.open { QRView(title: "Invite " + r["name"].string, payload: r["pair_url"].string,
                                     note: "In their Doorman app: Routers, Add a router, Scan the router's QR code.\nThis code is their own key to your router: only show it to them.") }
                } catch { app.show("Failed: " + error.localizedDescription) }
                app.reload += 1
            }
        }
    }
}
