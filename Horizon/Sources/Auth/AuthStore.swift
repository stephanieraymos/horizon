import BiometricAuth
import Foundation
import Observation
import Supabase

@Observable
@MainActor
final class AuthStore {
    var session: Session?
    var isLoading = false
    var error: String?

    /// Face ID sign-in (`BiometricAuth`, horizon#10): the saved credential, the
    /// "Use Face ID next time?" offer and the button's state.
    let biometric: BiometricSignIn

    /// What this app has always written to the keychain, so nobody re-enrols.
    nonisolated static let biometricConfiguration = BiometricSignInConfiguration(
        service: "com.stephanieraymos.horizon.biometric-signin",
        reason: "Sign in to Horizon",
        appName: "Horizon",
        layout: .accountIsEmailJSON,
        protection: .biometryCurrentSet,
        declineMemory: .none,
        supportsMac: false,   // the biometric keychain item is unverified on the Mac
        logSubsystem: "com.stephanieraymos.horizon")

    /// The offer may show only for the account it was typed for, while that account is signed in.
    var biometricOfferAllowed: Bool {
        Self.offerBelongs(biometric.offer?.email, to: session?.user.email)
    }

    nonisolated static func offerBelongs(_ offerEmail: String?, to signedInEmail: String?) -> Bool {
        guard let offerEmail, let signedInEmail else { return false }
        return trimmed(offerEmail).lowercased() == trimmed(signedInEmail).lowercased()
    }

    private nonisolated static func trimmed(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The unanswered offer holds a plaintext password, so it goes with the session.
    /// The saved keychain item is kept: signing out is when the button is wanted.
    private func dropBiometricOffer() {
        biometric.declineOffer()   // `.none` decline memory: nothing is remembered
        biometric.message = nil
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

    /// A session was in the keychain when the app started. Only read until `authResolved`.
    let hadStoredSessionAtLaunch = supabase.auth.currentSession != nil

    init() {
        biometric = BiometricSignIn(configuration: Self.biometricConfiguration)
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
            // Only the offer: a nil session also arrives mid biometric sign-in,
            // where `message` is the line SignInView is about to show.
            if newSession == nil { biometric.declineOffer() }
        }
    }

    func signIn(email: String, password: String) async {
        let email = Self.trimmed(email)
        isLoading = true
        error = nil
        biometric.message = nil
        do {
            session = try await supabase.auth.signIn(email: email, password: password)
            authResolved = true
            storedSessionUnavailable = false
            // Refreshes the saved password for the same account, or raises the offer.
            await biometric.passwordSignInSucceeded(email: email, password: password)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    /// The Face ID / Touch ID button. Failures are worded by the kit (`biometric.message`).
    func signInWithBiometrics() async {
        guard !isLoading else { return }
        error = nil
        await biometric.signIn { email, password in
            session = try await supabase.auth.signIn(email: email, password: password)
            authResolved = true
            storedSessionUnavailable = false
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

    /// Tries the stored session again while `storedSessionUnavailable` (horizon#16). Success
    /// shows the app; a refresh token the server rejects shows sign-in; anything else waits.
    func retryStoredSession() async {
        guard storedSessionUnavailable else { return }
        do {
            let restored = try await supabase.auth.session
            guard storedSessionUnavailable else { return }   // signed out meanwhile
            session = restored
            storedSessionUnavailable = false
        } catch {
            guard storedSessionUnavailable else { return }
            if Self.isDeadSessionResponse(error) {
                await expireSession()
            } else if supabase.auth.currentSession == nil {
                storedSessionUnavailable = false
            }
        }
    }

    /// The stored Face ID credential is KEPT (horizon#10).
    func signOut() async {
        authResolved = true
        storedSessionUnavailable = false
        dropBiometricOffer()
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
        dropBiometricOffer()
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

/// What the root shows. A stored session that cannot be refreshed yet is not "signed out",
/// so it never gets the sign-in form (horizon#16).
enum RootScreen: Equatable {
    case app, restoring, offline, signIn

    static func decide(signedIn: Bool, authResolved: Bool, storedSessionUnavailable: Bool,
                       hadStoredSessionAtLaunch: Bool) -> RootScreen {
        if signedIn { return .app }
        if storedSessionUnavailable { return .offline }
        // The launch read can spend a while retrying the refresh before it reports.
        if !authResolved && hadStoredSessionAtLaunch { return .restoring }
        return .signIn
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
