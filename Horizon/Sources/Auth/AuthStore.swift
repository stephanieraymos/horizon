import Foundation
import Observation
import Supabase

@Observable
@MainActor
final class AuthStore {
    var session: Session?
    var isLoading = false
    var error: String?

    /// Set after a successful password sign-in when biometrics are available and the stored item is
    /// absent or for another email (horizon#10). Holds the plaintext password until she answers, so it
    /// is cleared on sign-out, on expiry and whenever the session goes away. Present it only through
    /// `biometricOfferToPresent`.
    var pendingBiometricOffer: StoredCredential?
    /// Why the last Face ID save failed; shown by `biometricOfferAlert`, since `error` only shows on SignInView.
    var biometricSaveError: String?
    private(set) var lastSignInRejected = false

    /// The offer the alert may show now: only for the account that is signed in.
    var biometricOfferToPresent: StoredCredential? {
        guard let offer = pendingBiometricOffer,
              let email = session?.user.email,
              BiometricCredentialGate.sameEmail(offer.email, email) else { return nil }
        return offer
    }

    /// False until the stored session has been read at launch (the first
    /// `authStateChanges` event, `initialSession`). Before that `session` is nil
    /// whether or not she is signed in, so nothing may treat nil as "signed out":
    /// the widget and Spotlight publishers used to clear on every cold launch.
    private(set) var authResolved = false

    /// The launch read found a stored session it could not use yet: `initialSession`
    /// arrived nil while `currentSession` is still in the keychain (an expired token
    /// whose refresh failed offline). That is not "signed out" — a dead refresh token
    /// makes the SDK delete the stored session and send `signedOut` — so publishers
    /// keep what they have and intents answer `.loadFailed`. Cleared by the next
    /// event (the SDK's foreground auto-refresh sends `tokenRefreshed`), a sign-in
    /// or a sign-out.
    private(set) var storedSessionUnavailable = false

    var isSignedIn: Bool  { session != nil }
    var userEmail: String? { session?.user.email }
    /// Whose data the stores hold. RootView resets every store when this changes
    /// (sign-out, or a different account signing in) — horizon#2.
    var userID: UUID? { session?.user.id }

    init() {
        Task { await observeAuthState() }
    }

    private func observeAuthState() async {
        for await (event, newSession) in supabase.auth.authStateChanges {
            session = newSession
            authResolved = true
            storedSessionUnavailable = AuthEventRead.classify(
                isInitialSession: event == .initialSession,
                hasSession: newSession != nil,
                hasStoredSession: supabase.auth.currentSession != nil) == .storedSessionUnavailable
            if newSession == nil {
                pendingBiometricOffer = nil
                biometricSaveError = nil
            }
        }
    }

    func signIn(email: String, password: String, offerBiometrics: Bool = true) async {
        let email = BiometricCredentialGate.trimmed(email)
        isLoading = true
        error = nil
        lastSignInRejected = false
        pendingBiometricOffer = nil   // an unanswered offer belongs to the sign-in before this one
        do {
            session = try await supabase.auth.signIn(email: email, password: password)
            authResolved = true
            storedSessionUnavailable = false
            if offerBiometrics {
                let gate = BiometricCredentialGate(store: KeychainBiometricCredentialStore(),
                                                   biometricsAvailable: BiometricAvailability.isAvailable)
                // Same email already stored: refresh its password silently so a reset leaves nothing stale.
                // A refresh that FAILED (false) falls through to the offer, so she is asked again.
                let refreshed = await Task.detached { gate.refreshIfSameEmail(email: email, password: password) }.value
                if !refreshed, gate.biometricsAvailable {
                    pendingBiometricOffer = StoredCredential(email: email, password: password)
                }
            }
        } catch {
            lastSignInRejected = Self.isInvalidCredentials(error)
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    /// True only when the server positively rejected the email/password (not offline, not a 5xx).
    nonisolated static func isInvalidCredentials(_ error: Error) -> Bool {
        guard let auth = error as? AuthError, case let .api(message, code, _, response) = auth else { return false }
        return code == .invalidCredentials
            || (response.statusCode == 400 && message.localizedCaseInsensitiveContains("Invalid login credentials"))
    }

    /// Stored-credential sign-in for the Face ID / Touch ID button. `isLoading` is set BEFORE the keychain
    /// read so a second tap cannot queue another prompt; the read itself runs off the main actor.
    @discardableResult
    func signInWithBiometrics(gate: BiometricCredentialGate = BiometricCredentialGate(store: KeychainBiometricCredentialStore(), biometricsAvailable: BiometricAvailability.isAvailable)) async -> BiometricSignInResult {
        guard !isLoading else { return .cancelled }
        isLoading = true
        error = nil
        defer { isLoading = false }
        let result = await gate.signIn { cred in
            await self.signIn(email: cred.email, password: cred.password, offerBiometrics: false)
            if self.isSignedIn { return .success }
            if self.lastSignInRejected { return .rejected }
            return .transient
        }
        let label = BiometricAvailability.label
        switch result {
        case .unavailable:
            error = "\(label) sign-in was reset. Sign in with your password."
        case .notRecognised:
            // Also what a changed enrollment can look like, so always point at the password.
            error = "\(label) didn't recognise you. Sign in with your password."
        case .failed:
            error = "Couldn't use \(label) just now. Sign in with your password."
        case .rejected:
            error = "Your saved password no longer works. Sign in with your password."
        case .transient:
            error = "Couldn't reach Horizon. Try again."
        default: break
        }
        return result
    }

    /// Saves the credential the alert captured, off the main actor. A failure is shown, not swallowed.
    func acceptBiometricOffer(_ cred: StoredCredential) {
        pendingBiometricOffer = nil
        let gate = BiometricCredentialGate(store: KeychainBiometricCredentialStore(),
                                           biometricsAvailable: BiometricAvailability.isAvailable)
        let label = BiometricAvailability.label
        Task {
            let saved = await Task.detached { gate.save(email: cred.email, password: cred.password) }.value
            if !saved, isSignedIn { biometricSaveError = "Couldn't turn on \(label) sign-in on this device." }
        }
    }

    func signUp(email: String, password: String) async {
        isLoading = true
        error = nil
        do {
            try await supabase.auth.signUp(email: email, password: password)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    /// The stored Face ID credential is KEPT (horizon#10): signing out is when the button is
    /// wanted. Only the unanswered offer, which holds a plaintext password, is dropped.
    func signOut() async {
        authResolved = true
        storedSessionUnavailable = false
        pendingBiometricOffer = nil
        biometricSaveError = nil
        try? await supabase.auth.signOut()
        session = nil
        lastPermissionRecovery = nil
    }

    /// Waits, bounded, for the launch read of the stored session (an App Intent
    /// can run before RootView has ever drawn). Returns `authResolved`.
    func waitUntilResolved(timeout: Duration = .seconds(5)) async -> Bool {
        let step = Duration.milliseconds(100)
        let steps = max(1, Int(timeout / step))
        for _ in 0..<steps {
            if authResolved { break }
            try? await Task.sleep(for: step)
        }
        return authResolved
    }

    // MARK: - Session health (copied from Orbit's AuthStore, horizon#2)

    /// What `validateSession()` found.
    enum SessionCheck { case valid, offline, dead }

    /// Makes sure the stored session still has a usable access token, refreshing
    /// it if it has expired, BEFORE the launch loads run.
    ///
    /// The Supabase client attaches the token with `try? await auth.session`, so
    /// when a refresh fails every request goes out with no Authorization header —
    /// as `anon` — while `session` here is still non-nil. The family tables'
    /// RLS then answers with EMPTY rows (or a 42501 for a function), which reads
    /// as "no trips". Only an error that PROVES the session is gone
    /// (`isDeadSession`) signs her out, and visibly; network trouble is
    /// `.offline` and keeps her signed in.
    @discardableResult
    func validateSession() async -> SessionCheck {
        #if DEBUG
        if DemoMode.isActive { return .valid }
        #endif
        guard session != nil else { return .valid }
        do {
            _ = try await supabase.auth.session
            return .valid
        } catch {
            guard await isDeadSession(error) else { return .offline }
            if case AuthError.sessionMissing = error {
                await expireSession()
                return .dead
            }
            return await forceRefresh()
        }
    }

    /// A load came back 42501: it ran as `anon`. Refresh once; true only when
    /// the refresh produced a NEW token, i.e. retrying can help. At most once
    /// per 15 minutes, so a load that genuinely lacks a grant does not force a
    /// refresh on every launch.
    func recoverFromPermissionDenied() async -> Bool {
        guard session != nil else { return false }
        if let last = lastPermissionRecovery, Date().timeIntervalSince(last) < 15 * 60 { return false }
        lastPermissionRecovery = Date()
        let before = session?.accessToken
        let result = await forceRefresh()
        if result == .offline { lastPermissionRecovery = nil }
        return result == .valid && session?.accessToken != before
    }
    private var lastPermissionRecovery: Date?

    private func forceRefresh() async -> SessionCheck {
        do {
            session = try await supabase.auth.refreshSession()
            return .valid
        } catch {
            guard await isDeadSession(error) else { return .offline }
            await expireSession()
            return .dead
        }
    }

    /// True only when the error proves the session is gone for good: a
    /// `sessionMissing` that two later reads confirm (one empty keychain read
    /// after resume is not proof), or an auth refusal naming the refresh token
    /// or session. The default is NOT dead — signing out costs a sign-in.
    private func isDeadSession(_ error: Error) async -> Bool {
        if case AuthError.sessionMissing = error {
            for seconds in [3, 10] {
                try? await Task.sleep(for: .seconds(seconds))
                if supabase.auth.currentSession != nil { return false }
            }
            return true
        }
        return Self.isDeadSessionResponse(error)
    }

    /// 400/401/403 from the auth server with an error code that names the
    /// refresh token or session (older GoTrue: `{"error":"invalid_grant"}`).
    nonisolated static func isDeadSessionResponse(_ error: Error) -> Bool {
        guard let auth = error as? AuthError, case let .api(_, code, data, response) = auth,
              [400, 401, 403].contains(response.statusCode) else { return false }
        let deadCodes: Set<String> = [
            "refresh_token_not_found", "refresh_token_already_used",
            "session_not_found", "session_expired", "bad_jwt", "invalid_grant",
        ]
        if deadCodes.contains(code.rawValue) { return true }
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let kind = body["error"] as? String, kind == "invalid_grant" { return true }
        return false
    }

    /// The session is unrecoverable: drop it so the app shows sign-in (and the
    /// `userID` change resets the stores) with a reason, rather than staying
    /// "signed in" on an anon token.
    private func expireSession() async {
        try? await supabase.auth.signOut(scope: .local)
        session = nil
        storedSessionUnavailable = false
        pendingBiometricOffer = nil
        lastPermissionRecovery = nil
        error = "Your session expired. Sign in again to pick up where you left off."
    }

    /// Postgres 42501 — the role running the request lacks a grant. For the
    /// family tables that only happens to `anon`: the request carried no live token.
    nonisolated static func isPermissionDenied(_ error: Error) -> Bool {
        guard let pg = error as? PostgrestError else { return false }
        return pg.code == "42501" || pg.message.localizedCaseInsensitiveContains("permission denied")
    }

    /// Sends a password reset email. Returns true on success.
    func sendPasswordReset(email: String) async -> Bool {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            try await supabase.auth.resetPasswordForEmail(email)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

/// What one `authStateChanges` event means for "is she signed in". Pure, so the
/// offline-launch rule is unit-tested.
///
/// The client does not emit the local session as the initial one, so on launch it
/// refreshes an expired token first and sends `initialSession` with nil when that
/// refresh fails offline, while the session is still stored. A refresh token the
/// server rejects is different: the SDK deletes the stored session and sends
/// `signedOut`. So a nil session is "signed out" except on `initialSession` with a
/// session still stored.
enum AuthEventRead: Equatable {
    case signedIn, signedOut, storedSessionUnavailable

    static func classify(isInitialSession: Bool, hasSession: Bool, hasStoredSession: Bool) -> AuthEventRead {
        if hasSession { return .signedIn }
        return isInitialSession && hasStoredSession ? .storedSessionUnavailable : .signedOut
    }
}
