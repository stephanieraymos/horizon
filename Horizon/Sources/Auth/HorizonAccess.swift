import Foundation

/// How much of Horizon an account gets. Only a family admin gets the app; everyone else (a child, no
/// role, a role this build doesn't know) gets their packing lists.
enum HorizonAccess: Equatable {
    case unknown, full, limited

    static func of(_ role: FamilyRole) -> HorizonAccess { role == .admin ? .full : .limited }

    /// The role just read, when it is this account's row; otherwise the role this device remembers for
    /// the account. `member` can still be the previous account's row right after a switch.
    static func decide(userID: UUID?, member: FamilyMember?, cached: FamilyRole?) -> HorizonAccess {
        guard let userID else { return .unknown }
        if let member, member.userID == userID { return of(member.role) }
        return cached.map(of) ?? .unknown
    }

    /// Trips, events, notes and Trip Mode load only for the full app.
    var loadsPlans: Bool { self == .full }
}

/// The last role read for each account, on this device, so an admin's launch doesn't wait for it.
@MainActor
enum AccessCache {
    static var defaults = UserDefaults.standard
    private static func key(_ userID: UUID) -> String { "access.role.\(userID.uuidString)" }

    static func role(for userID: UUID?) -> FamilyRole? {
        userID.flatMap { defaults.string(forKey: key($0)) }.flatMap(FamilyRole.init(rawValue:))
    }

    static func save(_ role: FamilyRole, for userID: UUID) {
        defaults.set(role.rawValue, forKey: key(userID))
    }
}
