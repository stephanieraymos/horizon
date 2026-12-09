import XCTest
import BiometricAuth
@testable import Horizon

/// The kit tests its own sign-in rules; these pin what Horizon passes it.
final class BiometricAdoptionTests: XCTestCase {
    /// Changing any of these strands the item already in the keychain.
    func testConfigurationReadsTheExistingKeychainItem() {
        let config = AuthStore.biometricConfiguration
        XCTAssertEqual(config.service, "com.stephanieraymos.horizon.biometric-signin")
        XCTAssertEqual(config.layout, .accountIsEmailJSON)
        XCTAssertEqual(config.protection, .biometryCurrentSet)
        XCTAssertEqual(config.declineMemory, .none)
        XCTAssertFalse(config.supportsMac)
    }

    func testOfferShowsOnlyForTheSignedInAccount() {
        XCTAssertTrue(AuthStore.offerBelongs("A@B.c ", to: "a@b.c"))
        XCTAssertFalse(AuthStore.offerBelongs("a@b.c", to: "other@b.c"))
        XCTAssertFalse(AuthStore.offerBelongs("a@b.c", to: nil))
        XCTAssertFalse(AuthStore.offerBelongs(nil, to: "a@b.c"))
    }
}
