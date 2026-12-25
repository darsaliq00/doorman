import SwiftUI

/// What the person using this app may do on a router, from the router's
/// "whoami". The router checks every change itself; this only decides what to
/// show. The permissions are listed in router/doorman/users.uc.
struct Rights: Equatable {
    private var role = "owner"
    private var perms: Set<String> = []

    /// A router with Doorman 4.3 or older knows only owner, admin and viewer.
    private static let oldAdmin: Set<String> = ["devices", "limits", "guest", "tests", "wifi", "restart", "adblock", "internet",
                                                "logs", "software", "system", "terminal"]

    /// The owner, until the router says who this is.
    init() {}
    init(_ who: J) {
        role = who["role"].string.isEmpty ? "owner" : who["role"].string
        perms = who["perms"].exists ? Set(who["perms"].strings) : role == "admin" ? Rights.oldAdmin : []
    }

    /// The one who manages people. May do everything.
    var owner: Bool { role == "owner" }
    /// Can only look.
    var none: Bool { !owner && perms.isEmpty }
    /// Any one of these permissions is enough.
    func can(_ any: [String]) -> Bool { owner || any.contains { perms.contains($0) } }
}

extension AppState {
    func can(_ any: String...) -> Bool { rights.can(any) }
    var isOwner: Bool { rights.owner }

    func askRights() async {
        let id = currentId
        if let w = try? await api.get("whoami"), !w["error"].exists, id == currentId { rights = Rights(w) }
    }
}
