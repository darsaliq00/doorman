import AppIntents
import SwiftUI

// Siri and the Shortcuts app: pause the kids, guest WiFi, game mode. They work
// on the router that is open in Doorman, also while the app is closed.

private enum Quick {
    /// The router, or why nothing can be done.
    @MainActor static func api() throws -> Api {
        // The lock would have to ask here, where nothing can be shown.
        if Lock.shared.mode != .off { throw AppError("Doorman is locked. Open the app to do this.") }
        let all = AppState.stored(), id = UserDefaults.standard.string(forKey: "current")
        guard let r = all.first(where: { $0.id == id }) ?? all.first else { throw AppError("Set up a router in Doorman first.") }
        return Api(router: r, demo: false)
    }

    /// What Siri says: the sentence, or what went wrong.
    static func say(_ work: (Api) async throws -> String) async -> IntentDialog {
        do { let s = try await work(try await api()); return IntentDialog(stringLiteral: s) }
        catch { return IntentDialog(stringLiteral: "That didn't work. " + error.localizedDescription) }
    }

    static func kids(_ api: Api, paused: Bool) async throws -> String {
        let all = try await api.need("family")["profiles"].array
        if all.isEmpty { throw AppError("There are no family profiles yet. Make one in Doorman, under Devices, Family.") }
        for p in all where p["paused"].bool != paused {
            try await api.post("family_set", ["id": p["id"].string, "set": ["paused": paused] as [String: Any]])
        }
        return paused ? "The kids' internet is paused." : "The kids are back online."
    }

    static func guest(_ api: Api, on: Bool) async throws -> String {
        let g = try await api.need("wifi")["guest"]
        if !g["exists"].bool { throw AppError("There is no guest WiFi yet. Set it up in Doorman, under WiFi.") }
        if g["enabled"].bool == on { return on ? "The guest WiFi is on already." : "The guest WiFi is off already." }
        _ = try await api.change("guest_enable", ["on": on])
        return on ? "The guest WiFi is on." : "The guest WiFi is off."
    }

    static func game(_ api: Api, on: Bool) async throws -> String {
        try await api.post("game_set", ["on": on])
        return on ? "Game mode is on." : "Game mode is off."
    }
}

struct PauseKidsIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause the kids"
    static var description = IntentDescription("No internet for every family profile, until you resume them.")
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await Quick.say { try await Quick.kids($0, paused: true) }) }
}

struct ResumeKidsIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume the kids"
    static var description = IntentDescription("Ends the pause of every family profile.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await Quick.say { try await Quick.kids($0, paused: false) }) }
}

struct GuestOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn on the guest WiFi"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await Quick.say { try await Quick.guest($0, on: true) }) }
}

struct GuestOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn off the guest WiFi"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await Quick.say { try await Quick.guest($0, on: false) }) }
}

struct GameOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn on game mode"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await Quick.say { try await Quick.game($0, on: true) }) }
}

struct GameOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn off game mode"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await Quick.say { try await Quick.game($0, on: false) }) }
}

/// The sentences Siri knows without any setup. Apple wants the app's name in each.
struct DoormanShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PauseKidsIntent(), phrases: ["Pause the kids with \(.applicationName)", "\(.applicationName), pause the kids"], shortTitle: "Pause the kids", systemImageName: "pause.circle")
        AppShortcut(intent: ResumeKidsIntent(), phrases: ["Resume the kids with \(.applicationName)", "\(.applicationName), resume the kids"], shortTitle: "Resume the kids", systemImageName: "play.circle")
        AppShortcut(intent: GuestOnIntent(), phrases: ["Turn on the guest WiFi with \(.applicationName)", "\(.applicationName), guest WiFi on"], shortTitle: "Guest WiFi on", systemImageName: "wifi")
        AppShortcut(intent: GuestOffIntent(), phrases: ["Turn off the guest WiFi with \(.applicationName)", "\(.applicationName), guest WiFi off"], shortTitle: "Guest WiFi off", systemImageName: "wifi.slash")
        AppShortcut(intent: GameOnIntent(), phrases: ["Turn on game mode with \(.applicationName)", "\(.applicationName), game mode on"], shortTitle: "Game mode on", systemImageName: "gamecontroller")
        AppShortcut(intent: GameOffIntent(), phrases: ["Turn off game mode with \(.applicationName)", "\(.applicationName), game mode off"], shortTitle: "Game mode off", systemImageName: "gamecontroller")
    }
}

/// Router, This app: what Siri understands, and the way to Shortcuts.
struct SiriView: View {
    var body: some View {
        List {
            Section(header: Text("Say to Siri"), footer: Text("They work on the router that is open in Doorman, also away from home. The phone has to be unlocked, except for pausing the kids. With the app lock on, Siri asks you to open Doorman.")) {
                ForEach(["Pause the kids with Doorman", "Resume the kids with Doorman", "Turn on the guest WiFi with Doorman", "Turn off the guest WiFi with Doorman",
                         "Turn on game mode with Doorman", "Turn off game mode with Doorman"], id: \.self) { Text("\u{201C}\($0)\u{201D}") }
            }
            Section(footer: Text("In the Shortcuts app you can put them on the Home Screen or the Action button, or run them by themselves, for example every evening at 9.")) {
                ShortcutsLink()
            }
        }
        .navigationTitle("Siri and Shortcuts").navigationBarTitleDisplayMode(.inline)
    }
}
