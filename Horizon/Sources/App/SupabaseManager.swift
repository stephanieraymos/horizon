import Foundation
import Supabase
import SupabaseSessionKit
import BiometricAuth

// Horizon shares the family backend with TheGlade and Orbit.
// Project ref: ihvljgwfslxorxsorzpi. The client is built by SupabaseSessionKit, so every
// family app uses the same project and key. The publishable key is client-safe by design.
//
// `emitLocalSessionAsInitialSession` stays OFF, as it always was here: on an offline launch
// an expired token arrives as a nil `initialSession` while the session is still stored, and
// `StoredSessionWatch` shows `OfflineSessionView` for that (horizon#16) instead of the app.
#if DEBUG
// DEBUG counts every request it sends (`PerfProbe.session`, horizon#2); Release
// uses the default `URLSession.shared` exactly as before.
let supabase = FamilyBackend.makeClient(session: PerfProbe.session,
                                        emitLocalSessionAsInitialSession: false)
#else
let supabase = FamilyBackend.makeClient(emitLocalSessionAsInitialSession: false)
#endif

/// Face ID sign-in (`BiometricAuth`, horizon#10). Same keychain settings as before
/// (`HorizonAuth.biometricConfiguration`), so the saved login carries over.
@MainActor let horizonBiometric = BiometricSignIn(configuration: HorizonAuth.biometricConfiguration)

/// The app's one sign-in session (SupabaseSessionKit). Sign-out ends only Horizon on this
/// device (the kit default; the other family apps stay signed in) and KEEPS the saved Face ID
/// login (horizon#10).
/// RootView resets the stores when `userID` changes (horizon#2).
@MainActor let horizonAuth = AuthSession(
    client: supabase,
    biometric: horizonBiometric,
    configuration: .init(appName: "Horizon", expiredMessage: HorizonAuth.expiredMessage),
    hooks: HorizonAuth.hooks())

/// The offline-launch state the kit doesn't model (horizon#16).
@MainActor let horizonStoredSession = StoredSessionWatch(auth: horizonAuth)
