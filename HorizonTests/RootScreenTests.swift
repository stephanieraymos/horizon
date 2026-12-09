import XCTest
@testable import Horizon

final class RootScreenTests: XCTestCase {
    private func screen(signedIn: Bool = false, resolved: Bool = true,
                        unavailable: Bool = false, stored: Bool = false) -> RootScreen {
        RootScreen.decide(signedIn: signedIn, authResolved: resolved,
                          storedSessionUnavailable: unavailable, hadStoredSessionAtLaunch: stored)
    }

    func testOfflineLaunchWithStoredSessionNeverShowsSignIn() {
        XCTAssertEqual(screen(resolved: false, stored: true), .restoring)
        XCTAssertEqual(screen(unavailable: true, stored: true), .offline)
    }

    func testRecoveredSessionShowsTheApp() {
        XCTAssertEqual(screen(signedIn: true, stored: true), .app)
    }

    /// Sign-out, a dead refresh token and a wrong password all resolve with nothing stored.
    func testSignedOutShowsSignIn() {
        XCTAssertEqual(screen(), .signIn)
        XCTAssertEqual(screen(resolved: false), .signIn)
        XCTAssertEqual(screen(stored: true), .signIn)   // signed out after launch
    }
}
