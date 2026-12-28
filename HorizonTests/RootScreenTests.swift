import XCTest
@testable import Horizon

final class RootScreenTests: XCTestCase {
    private func screen(signedIn: Bool = false, access: HorizonAccess = .full, resolved: Bool = true,
                        unavailable: Bool = false, stored: Bool = false) -> RootScreen {
        RootScreen.decide(signedIn: signedIn, access: access, authResolved: resolved,
                          storedSessionUnavailable: unavailable, hadStoredSessionAtLaunch: stored)
    }

    func testOfflineLaunchWithStoredSessionNeverShowsSignIn() {
        XCTAssertEqual(screen(resolved: false, stored: true), .restoring)
        XCTAssertEqual(screen(unavailable: true, stored: true), .offline)
    }

    func testRecoveredSessionShowsTheApp() {
        XCTAssertEqual(screen(signedIn: true, stored: true), .app)
    }

    /// Only an admin gets the app; an unknown role never does.
    func testTheRoleDecidesTheScreen() throws {
        XCTAssertEqual(screen(signedIn: true, access: .limited), .limited)
        XCTAssertEqual(screen(signedIn: true, access: .unknown), .resolvingAccess)
        XCTAssertEqual(screen(access: .full), .signIn)
        XCTAssertEqual(HorizonAccess.of(.admin), .full)
        XCTAssertEqual(HorizonAccess.of(.child), .limited)
        XCTAssertEqual(HorizonAccess.of(.none), .limited)
        XCTAssertTrue(HorizonAccess.full.loadsPlans)
        XCTAssertFalse(HorizonAccess.limited.loadsPlans || HorizonAccess.unknown.loadsPlans)
    }

    func testAccessUsesThisAccountsRowThenTheRememberedRole() throws {
        let me = UUID(), other = UUID()
        func row(_ user: UUID, _ role: String) throws -> FamilyMember {
            let json = #"{"id":"\#(UUID())","family_id":"\#(UUID())","user_id":"\#(user)","name":"A","role":"\#(role)","created_at":0}"#
            return try JSONDecoder().decode(FamilyMember.self, from: Data(json.utf8))
        }
        XCTAssertEqual(HorizonAccess.decide(userID: me, member: nil, cached: nil), .unknown)
        XCTAssertEqual(HorizonAccess.decide(userID: me, member: nil, cached: .admin), .full)
        XCTAssertEqual(HorizonAccess.decide(userID: me, member: try row(me, "child"), cached: .admin), .limited)
        XCTAssertEqual(HorizonAccess.decide(userID: me, member: try row(me, "wizard"), cached: nil), .limited)
        // Right after a switch the store still holds the previous account's row.
        XCTAssertEqual(HorizonAccess.decide(userID: me, member: try row(other, "admin"), cached: nil), .unknown)
        XCTAssertEqual(HorizonAccess.decide(userID: me, member: try row(other, "admin"), cached: .child), .limited)
        XCTAssertEqual(HorizonAccess.decide(userID: nil, member: try row(me, "admin"), cached: .admin), .unknown)
    }

    /// Sign-out, a dead refresh token and a wrong password all resolve with nothing stored.
    func testSignedOutShowsSignIn() {
        XCTAssertEqual(screen(), .signIn)
        XCTAssertEqual(screen(resolved: false), .signIn)
        XCTAssertEqual(screen(stored: true), .signIn)   // signed out after launch
    }
}
