import XCTest
import Security
import Supabase
@testable import Horizon

private final class FakeStore: BiometricCredentialStoring, @unchecked Sendable {
    var item: StoredCredential?
    var loadResult: BiometricLoadResult?
    var loads = 0
    func storedEmail() -> String? { item?.email }
    func save(_ c: StoredCredential) -> Bool { item = c; return true }
    func load() -> BiometricLoadResult {
        loads += 1
        if let loadResult { return loadResult }
        return item.map { .ok($0) } ?? .unavailable
    }
    func remove() { item = nil }
}

@MainActor
final class BiometricCredentialGateTests: XCTestCase {
    private let cred = StoredCredential(email: "a@b.c", password: "pw")

    func testOfferWhenNothingStored() {
        let s = FakeStore()
        XCTAssertTrue(BiometricCredentialGate(store: s, biometricsAvailable: true).shouldOfferSave(forEmail: "a@b.c"))
        XCTAssertFalse(BiometricCredentialGate(store: s, biometricsAvailable: false).shouldOfferSave(forEmail: "a@b.c"))
    }

    func testNoOfferWhenSameEmailStoredCaseInsensitive() {
        let s = FakeStore(); s.item = cred
        XCTAssertFalse(BiometricCredentialGate(store: s, biometricsAvailable: true).shouldOfferSave(forEmail: "A@B.c"))
    }

    func testOfferWhenDifferentEmailStored() {
        let s = FakeStore(); s.item = cred
        XCTAssertTrue(BiometricCredentialGate(store: s, biometricsAvailable: true).shouldOfferSave(forEmail: "other@b.c"))
    }

    func testButtonEmailOnlyWhenAvailableAndStored() {
        let s = FakeStore()
        XCTAssertNil(BiometricCredentialGate(store: s, biometricsAvailable: true).buttonEmail)
        s.item = cred
        XCTAssertEqual(BiometricCredentialGate(store: s, biometricsAvailable: true).buttonEmail, "a@b.c")
        XCTAssertNil(BiometricCredentialGate(store: s, biometricsAvailable: false).buttonEmail)
    }

    func testSaveStoresCredential() {
        let s = FakeStore()
        XCTAssertTrue(BiometricCredentialGate(store: s, biometricsAvailable: true).save(email: "a@b.c", password: "pw"))
        XCTAssertEqual(s.item, cred)
    }

    func testRejectedCredentialRemovesItem() async {
        let s = FakeStore(); s.item = cred
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { _ in .rejected }
        XCTAssertEqual(r, .rejected)
        XCTAssertNil(s.item)
    }

    func testTransientFailureKeepsItem() async {
        let s = FakeStore(); s.item = cred
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { _ in .transient }
        XCTAssertEqual(r, .transient)
        XCTAssertEqual(s.item, cred)
    }

    func testSuccessKeepsItemAndPassesCredential() async {
        let s = FakeStore(); s.item = cred
        var seen: StoredCredential?
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { seen = $0; return .success }
        XCTAssertEqual(r, .signedIn)
        XCTAssertEqual(seen, cred)
        XCTAssertEqual(s.item, cred)
    }

    func testCancelledKeepsItemAndSkipsAttempt() async {
        let s = FakeStore(); s.item = cred; s.loadResult = .cancelled
        var attempted = false
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { _ in attempted = true; return .success }
        XCTAssertEqual(r, .cancelled)
        XCTAssertFalse(attempted)
        XCTAssertEqual(s.item, cred)
    }

    func testNotRecognisedKeepsItem() async {
        let s = FakeStore(); s.item = cred; s.loadResult = .notRecognised
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { _ in .success }
        XCTAssertEqual(r, .notRecognised)
        XCTAssertEqual(s.item, cred)
    }

    func testRefreshIfSameEmailReplacesPassword() {
        let s = FakeStore(); s.item = cred
        let g = BiometricCredentialGate(store: s, biometricsAvailable: true)
        XCTAssertTrue(g.refreshIfSameEmail(email: "A@B.c", password: "new"))
        XCTAssertEqual(s.item?.password, "new")
        XCTAssertFalse(g.refreshIfSameEmail(email: "other@b.c", password: "x"))
        XCTAssertEqual(s.item?.password, "new")
        s.item = nil
        XCTAssertFalse(g.refreshIfSameEmail(email: "a@b.c", password: "x"))
        XCTAssertNil(s.item)
    }

    func testRefreshSameEmailNeverLoads() {
        let s = FakeStore(); s.item = cred
        XCTAssertTrue(BiometricCredentialGate(store: s, biometricsAvailable: true).refreshIfSameEmail(email: "a@b.c", password: "new"))
        XCTAssertEqual(s.loads, 0)
    }

    func testAddOrReplaceDeletesOnlyAfterDuplicateAndFailedUpdate() {
        var calls: [String] = []
        var adds: [OSStatus] = [errSecSuccess]
        func run(update: OSStatus) -> OSStatus {
            calls = []
            return KeychainBiometricCredentialStore.addOrReplace(
                add: { calls.append("add"); return adds.removeFirst() },
                update: { calls.append("update"); return update },
                delete: { calls.append("delete"); return errSecSuccess })
        }
        XCTAssertEqual(run(update: errSecSuccess), errSecSuccess)
        XCTAssertEqual(calls, ["add"])
        adds = [errSecDuplicateItem]
        XCTAssertEqual(run(update: errSecSuccess), errSecSuccess)
        XCTAssertEqual(calls, ["add", "update"])
        adds = [errSecDuplicateItem, errSecSuccess]
        XCTAssertEqual(run(update: errSecAuthFailed), errSecSuccess)
        XCTAssertEqual(calls, ["add", "update", "delete", "add"])
    }

    func testUnavailableLoadRemovesItem() async {
        let s = FakeStore(); s.item = cred; s.loadResult = .unavailable
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { _ in .success }
        XCTAssertEqual(r, .unavailable)
        XCTAssertNil(s.item)
    }

    func testUnavailableBiometricsNeverReadsItem() async {
        let s = FakeStore(); s.item = cred
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: false).signIn { _ in .success }
        XCTAssertEqual(r, .notAvailable)
        XCTAssertEqual(s.loads, 0)
    }

    func testEmailsCompareTrimmed() {
        let s = FakeStore(); s.item = cred
        let g = BiometricCredentialGate(store: s, biometricsAvailable: true)
        XCTAssertFalse(g.shouldOfferSave(forEmail: " A@b.c\n"))
        XCTAssertTrue(g.refreshIfSameEmail(email: "a@b.c ", password: "new"))
        XCTAssertEqual(s.item, StoredCredential(email: "a@b.c", password: "new"))
    }

    func testFailedReadKeepsItemAndSkipsAttempt() async {
        let s = FakeStore(); s.item = cred; s.loadResult = .failed
        var attempted = false
        let r = await BiometricCredentialGate(store: s, biometricsAvailable: true).signIn { _ in attempted = true; return .success }
        XCTAssertEqual(r, .failed)
        XCTAssertFalse(attempted)
        XCTAssertEqual(s.item, cred)
    }

    func testReadStatusMapping() {
        let map = KeychainBiometricCredentialStore.loadFailure(for:)
        XCTAssertNil(map(errSecSuccess))
        XCTAssertEqual(map(errSecUserCanceled), .cancelled)
        XCTAssertEqual(map(errSecAuthFailed), .notRecognised)
        XCTAssertEqual(map(errSecItemNotFound), .unavailable)
        XCTAssertEqual(map(errSecInteractionNotAllowed), .failed)
        XCTAssertEqual(map(errSecParam), .failed)
    }

    func testInvalidCredentialsClassification() {
        func api(_ status: Int, _ msg: String, _ code: ErrorCode?) -> Error {
            let resp = HTTPURLResponse(url: URL(string: "https://x.test")!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return AuthError.api(message: msg, errorCode: code ?? .unknown, underlyingData: Data(), underlyingResponse: resp)
        }
        XCTAssertTrue(AuthStore.isInvalidCredentials(api(400, "x", .invalidCredentials)))
        XCTAssertTrue(AuthStore.isInvalidCredentials(api(400, "Invalid login credentials", nil)))
        XCTAssertFalse(AuthStore.isInvalidCredentials(api(400, "Email not confirmed", .emailNotConfirmed)))
        XCTAssertFalse(AuthStore.isInvalidCredentials(api(500, "boom", nil)))
        XCTAssertFalse(AuthStore.isInvalidCredentials(URLError(.notConnectedToInternet)))
    }
}
