import Foundation
import Security
import os
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// Email + password saved for "Sign in with Face ID / Touch ID" (horizon#10).
/// Ported from Canopy's BiometricCredentialStore (same item shape and rules).
struct StoredCredential: Equatable {
    let email: String
    let password: String
}

/// Result of reading the item (which shows the system Face ID / Touch ID prompt).
enum BiometricLoadResult: Equatable {
    case ok(StoredCredential)
    /// The user dismissed the prompt (errSecUserCanceled). Keep the item, say nothing.
    case cancelled
    /// The face/finger did not match (errSecAuthFailed). Keep the item; she can retry or use her password.
    case notRecognised
    /// The item is gone (errSecItemNotFound, e.g. enrollment changed) or its payload is unreadable: it is unusable.
    case unavailable
    /// Any other keychain failure (lockout, interaction not allowed, ...). Keep the item, say so.
    case failed
}

/// What the password sign-in attempt made with a stored credential came to.
enum BiometricAttemptOutcome: Equatable {
    case success
    /// The server positively said the email/password is wrong.
    case rejected
    /// Offline, 5xx, anything that does not prove the credential is bad.
    case transient
}

enum BiometricSignInResult: Equatable {
    case signedIn, rejected, transient, cancelled, notRecognised, unavailable, failed, notAvailable
}

/// The seam the gating logic talks to, so tests can use a fake keychain.
protocol BiometricCredentialStoring: Sendable {
    /// Email of the stored item (kSecAttrAccount), readable without biometrics. Never prompts.
    func storedEmail() -> String?
    /// Writes the item without ever prompting; keychain I/O, so call it off the main actor.
    func save(_ credential: StoredCredential) -> Bool
    /// Reads the secret; the system shows the biometric prompt and BLOCKS until answered, so call it off the main actor.
    func load() -> BiometricLoadResult
    func remove()
}

/// Keychain item protected by `.biometryCurrentSet` (invalidated when the enrolled
/// faces/fingers change), this device only, only while a passcode is set.
/// The account attribute is the email, so it can be shown without a prompt.
/// Credentials are never logged.
struct KeychainBiometricCredentialStore: BiometricCredentialStoring {
    static let service = "com.stephanieraymos.horizon.biometric-signin"

    private static let log = Logger(subsystem: "com.stephanieraymos.horizon", category: "biometric-signin")

    private var serviceQuery: [String: Any] {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
        ]
        return q
    }

    func storedEmail() -> String? {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.interactionNotAllowed = true   // attributes only, never prompt
        var q = serviceQuery
        q[kSecUseAuthenticationContext as String] = context
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let attrs = out as? [String: Any] else { return nil }
        return attrs[kSecAttrAccount as String] as? String
        #else
        return nil
        #endif
    }

    /// Never deletes before the first add attempt. On a duplicate (same email) it updates in place with
    /// interaction NOT allowed, so the update can never show a Face ID prompt; if the item's ACL refuses
    /// that (or any other failure), it deletes that one item (service + account) and adds it fresh.
    /// Does keychain I/O, so callers run it off the main actor.
    func save(_ credential: StoredCredential) -> Bool {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil),
              let data = try? JSONEncoder().encode(Payload(email: credential.email, password: credential.password))
        else { return false }
        var item = serviceQuery
        item[kSecAttrAccount as String] = credential.email
        item[kSecAttrAccessControl as String] = access
        item[kSecValueData as String] = data
        var match = serviceQuery
        match[kSecAttrAccount as String] = credential.email
        let status = Self.addOrReplace(
            add: { SecItemAdd(item as CFDictionary, nil) },
            update: {
                var q = match
                #if canImport(LocalAuthentication)
                let context = LAContext()
                context.interactionNotAllowed = true   // never prompt; a refusal falls back to delete + add
                q[kSecUseAuthenticationContext as String] = context
                #endif
                return SecItemUpdate(q as CFDictionary, [
                    kSecValueData as String: data,
                    kSecAttrAccessControl as String: access,
                ] as CFDictionary)
            },
            delete: { SecItemDelete(match as CFDictionary) }
        )
        guard status == errSecSuccess else {
            Self.log.error("biometric credential save failed, OSStatus \(status)")
            return false
        }
        removeOtherAccounts(keeping: credential.email)
        return true
    }

    /// The save sequence, pure so it can be tested: add; on a duplicate, update in place; if the update
    /// fails for ANY reason (errSecInteractionNotAllowed, errSecAuthFailed, errSecParam, ...), delete that
    /// item and add again. Only that fallback deletes, and never before the first add has been tried.
    static func addOrReplace(add: () -> OSStatus, update: () -> OSStatus, delete: () -> OSStatus) -> OSStatus {
        let first = add()
        guard first == errSecDuplicateItem else { return first }
        let updated = update()
        guard updated != errSecSuccess else { return errSecSuccess }
        let deleted = delete()
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return deleted }
        return add()
    }

    /// After a successful save, drops items of a previous email so `load()` can only ever see one.
    private func removeOtherAccounts(keeping email: String) {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.interactionNotAllowed = true
        var q = serviceQuery
        q[kSecUseAuthenticationContext as String] = context
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let items = out as? [[String: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, account != email else { continue }
            var d = serviceQuery
            d[kSecAttrAccount as String] = account
            SecItemDelete(d as CFDictionary)
        }
        #endif
    }

    func load() -> BiometricLoadResult {
        var q = serviceQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedReason = "Sign in to Horizon"
        q[kSecUseAuthenticationContext as String] = context
        #endif
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if let failure = Self.loadFailure(for: status) { return failure }
        guard let data = out as? Data,
              let p = try? JSONDecoder().decode(Payload.self, from: data)
        else { return .unavailable }
        return .ok(StoredCredential(email: p.email, password: p.password))
    }

    /// What a non-success read status means; nil for success. Only a missing item (or, in `load`,
    /// an unreadable payload) makes the item unusable and so removable; everything else keeps it.
    static func loadFailure(for status: OSStatus) -> BiometricLoadResult? {
        switch status {
        case errSecSuccess: return nil
        case errSecUserCanceled: return .cancelled
        case errSecAuthFailed: return .notRecognised
        case errSecItemNotFound: return .unavailable
        default:
            log.error("biometric credential read failed, OSStatus \(status)")
            return .failed
        }
    }

    func remove() {
        SecItemDelete(serviceQuery as CFDictionary)
    }

    private struct Payload: Codable { let email: String; let password: String }
}

/// Whether this device can evaluate biometrics right now.
@MainActor
enum BiometricAvailability {
    static var kind: Kind {
        // Off on the Mac (Catalyst, or an iPad build running there), where the biometric
        // keychain item is unverified; password sign-in only.
        #if targetEnvironment(macCatalyst) || !canImport(LocalAuthentication)
        return .none
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac { return .none }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else { return .none }
        switch ctx.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .none
        }
        #endif
    }
    enum Kind {
        case none, faceID, touchID
        var label: String { self == .touchID ? "Touch ID" : "Face ID" }
    }
    static var isAvailable: Bool { kind != .none }
    static var label: String { kind.label }
}

/// Pure gating decisions, unit-tested with a fake store.
struct BiometricCredentialGate {
    let store: BiometricCredentialStoring
    let biometricsAvailable: Bool

    static func trimmed(_ email: String) -> String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Same account, ignoring case and stray whitespace.
    static func sameEmail(_ a: String, _ b: String) -> Bool {
        trimmed(a).lowercased() == trimmed(b).lowercased()
    }

    /// Offer "Use Face ID next time?" when biometrics work and the stored item is absent or for a different email.
    func shouldOfferSave(forEmail email: String) -> Bool {
        guard biometricsAvailable else { return false }
        guard let stored = store.storedEmail() else { return true }
        return !Self.sameEmail(stored, email)
    }

    /// The email for the sign-in button, nil (button hidden) unless an item exists and biometrics work.
    var buttonEmail: String? { biometricsAvailable ? store.storedEmail() : nil }

    /// After a typed sign-in: when an item for this same email exists, overwrite it and return true.
    /// The overwrite never shows a prompt (see `KeychainBiometricCredentialStore.save`) but does keychain
    /// I/O, so call it off the main actor.
    func refreshIfSameEmail(email: String, password: String) -> Bool {
        guard biometricsAvailable, let stored = store.storedEmail(), Self.sameEmail(stored, email) else { return false }
        return save(email: email, password: password)
    }

    /// Keychain I/O; call off the main actor.
    func save(email: String, password: String) -> Bool {
        store.save(StoredCredential(email: Self.trimmed(email), password: password))
    }

    /// Reads the stored credential OFF the main actor (the system prompt blocks the thread) and signs in with it.
    /// Removes the item only on a positive rejection or an unusable item; cancel and transient failures keep it.
    func signIn(using attempt: @MainActor (StoredCredential) async -> BiometricAttemptOutcome) async -> BiometricSignInResult {
        guard biometricsAvailable else { return .notAvailable }
        let store = self.store
        let loaded = await Task.detached { store.load() }.value
        switch loaded {
        case .cancelled: return .cancelled
        case .notRecognised: return .notRecognised
        case .failed: return .failed
        case .unavailable:
            store.remove()
            return .unavailable
        case .ok(let cred):
            switch await attempt(cred) {
            case .success: return .signedIn
            case .rejected:
                store.remove()
                return .rejected
            case .transient: return .transient
            }
        }
    }
}
