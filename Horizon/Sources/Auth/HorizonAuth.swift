import BiometricAuth
import Foundation
import Observation
import Supabase
import SupabaseSessionKit

/// What Horizon passes SupabaseSessionKit's `AuthSession` (the session itself is
/// `horizonAuth`, in SupabaseManager.swift).
enum HorizonAuth {
    /// What this app has always written to the keychain, so nobody re-enrols.
    static let biometricConfiguration = BiometricSignInConfiguration(
        service: "com.stephanieraymos.horizon.biometric-signin",
        reason: "Sign in to Horizon",
        appName: "Horizon",
        layout: .accountIsEmailJSON,
        protection: .biometryCurrentSet,
        declineMemory: .none,
        supportsMac: false,   // the biometric keychain item is unverified on the Mac
        logSubsystem: "com.stephanieraymos.horizon")

    /// The sign-in screen's line when the server ended the session (Horizon's own wording).
    static let expiredMessage = "Your session expired. Sign in again to pick up where you left off."

    /// The app's work at the session's moments. Store resets stay in RootView, which
    /// watches `userID` (horizon#2).
    @MainActor
    static func hooks() -> AuthSession.Hooks {
        // A typed `let`, not a closure literal in the init argument (Xcode 27.2 crash, see CLAUDE.md).
        let didSignOut: @MainActor (SignOutReason) -> Void = { _ in
            // The kit drops the unanswered offer; Horizon also cleared the last Face ID line.
            horizonBiometric.message = nil
        }
        return AuthSession.Hooks(didSignOut: didSignOut)
    }

    /// The "Use Face ID next time?" offer may show only for the account it was typed
    /// for, while that account is signed in.
    static func offerBelongs(_ offerEmail: String?, to signedInEmail: String?) -> Bool {
        SessionRules.sameEmail(offerEmail, signedInEmail)
    }
}

/// Horizon's offline launch (horizon#16), which `AuthSession` doesn't model: the client
/// does not emit the local session as the initial one, so on launch it refreshes an
/// expired token first and sends `initialSession` with nil when that refresh fails
/// offline, while the session is still stored. That is not "signed out" — a dead refresh
/// token makes the SDK delete the stored session and send `signedOut` — so the root shows
/// `OfflineSessionView`, publishers keep what they have and intents answer `.loadFailed`.
///
/// Follows the same auth events as `AuthSession` (a second subscriber) and reads only the
/// nil-session ones; a session in an event is the kit's to apply.
@Observable
@MainActor
final class StoredSessionWatch {
    let auth: AuthSession

    /// A session was in the keychain when the app started. Only read until `authResolved`.
    let hadStoredSessionAtLaunch = supabase.auth.currentSession != nil

    /// This watch has seen its first auth event (`initialSession`).
    private var sawLaunchRead = false
    /// The last nil-session event was an `initialSession` with a session still stored.
    private var launchSessionUnusable = false
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(auth: AuthSession) {
        self.auth = auth
    }

    /// False until the stored session has been read at launch. Before that `session` is
    /// nil whether or not she is signed in, so nothing may treat nil as "signed out":
    /// the widget and Spotlight publishers used to clear on every cold launch.
    var authResolved: Bool {
        auth.isSignedIn || (!auth.isRestoring && sawLaunchRead)
    }

    /// The launch read found a stored session it could not use yet. Ends when the kit
    /// applies a session (the SDK's foreground auto-refresh sends `tokenRefreshed`, or a
    /// sign-in), or with the next signed-out event.
    var storedSessionUnavailable: Bool {
        launchSessionUnusable && auth.session == nil
    }

    /// Starts following auth events. Safe to call more than once.
    func start() {
        guard listener == nil else { return }
        let stream = supabase.auth.authStateChanges
        listener = Task { [weak self] in
            for await (event, newSession) in stream {
                guard let self else { return }
                self.read(event, hasSession: newSession != nil)
            }
        }
    }

    private func read(_ event: AuthChangeEvent, hasSession: Bool) {
        sawLaunchRead = true
        guard !hasSession else { return }
        launchSessionUnusable = AuthEventRead.classify(
            isInitialSession: event == .initialSession,
            hasSession: false,
            hasStoredSession: supabase.auth.currentSession != nil) == .storedSessionUnavailable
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

    /// Tries the stored session again while `storedSessionUnavailable`. A refresh that
    /// lands is applied by the kit (`tokenRefreshed`) and shows the app; a refresh token
    /// the server rejects makes the SDK delete the session and shows sign-in; anything
    /// else waits.
    ///
    /// Not `auth.validate()`: the kit only expires a session it has applied, so a refresh
    /// the server refuses outside the SDK's own list (`bad_jwt`, an `invalid_grant` body)
    /// came back `.valid` and this screen retried it every 10 s for good. That refusal is
    /// dropped here, as the old `AuthStore` did.
    func retry() async {
        guard storedSessionUnavailable else { return }
        do {
            _ = try await supabase.auth.session
        } catch {
            guard storedSessionUnavailable else { return }   // signed in or out meanwhile
            if SessionRules.isDeadSessionResponse(error) {
                horizonBiometric.dismissOffer()
                horizonBiometric.message = nil
                try? await supabase.auth.signOut(scope: .local)
                launchSessionUnusable = false
                auth.errorMessage = HorizonAuth.expiredMessage
            } else if supabase.auth.currentSession == nil {
                launchSessionUnusable = false
            }
        }
    }

    /// The offline screen's way out. `AuthSession.signOut()` needs a session it has applied,
    /// so a stored one that never came back is signed out here, on this device only, like the
    /// kit's Sign out: the global scope would end every family app's session, since they all
    /// sign in as the same user. Works offline. The stored Face ID credential is KEPT (horizon#10).
    func signOut() async {
        if auth.isSignedIn {
            await auth.signOut()
            return
        }
        horizonBiometric.dismissOffer()
        horizonBiometric.message = nil
        try? await supabase.auth.signOut(scope: .local)
        launchSessionUnusable = false
    }
}

/// What the root shows. A stored session that cannot be refreshed yet is not "signed out",
/// so it never gets the sign-in form (horizon#16).
enum RootScreen: Equatable {
    case app, restoring, offline, signIn
    /// Signed in, but the role isn't known yet: a spinner or a retry, never the full app.
    case resolvingAccess
    /// A family member who is not an admin (a child): their packing lists only.
    case limited

    static func decide(signedIn: Bool, access: HorizonAccess, authResolved: Bool, storedSessionUnavailable: Bool,
                       hadStoredSessionAtLaunch: Bool) -> RootScreen {
        if signedIn {
            switch access {
            case .full:    return .app
            case .limited: return .limited
            case .unknown: return .resolvingAccess
            }
        }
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
