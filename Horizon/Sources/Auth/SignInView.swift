import SwiftUI
import AppShellKit

/// Horizon's sign-in — a thin themed wrapper over the shared
/// `AppShellKit.AppShellAuthView` (native fields → keyboard text-replacement +
/// password autofill preserved). Keeps the app's own `AuthStore` (email/password
/// + error + busy) and Horizon's extra affordances (Forgot Password, Create
/// Account) pinned below the shared card.
struct SignInView: View {
    @Environment(AuthStore.self) private var authStore
    @State private var email      = ""
    @State private var password   = ""
    @State private var showSignUp = false
    @State private var resetSent  = false
    /// The stored Face ID account; nil hides the button (no item, or no biometrics).
    @State private var biometricEmail: String?

    private var config: AppShellAuthConfig {
        AppShellAuthConfig(
            appName: "Horizon",
            tagline: "Plan trips together.",
            symbol: "airplane.departure",
            accent: Theme.Colors.brand,
            background: Theme.Colors.background,
            ink: .primary,
            inkSecondary: .secondary,
            field: Theme.Colors.card
        )
    }

    var body: some View {
        AppShellAuthView(
            config: config,
            email: $email,
            password: $password,
            error: authStore.error,
            isBusy: authStore.isLoading,
            onSubmit: { Task { await authStore.signIn(email: email, password: password) } }
        )
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if let biometricEmail {
                    Button {
                        Task {
                            _ = await authStore.signInWithBiometrics()
                            refreshBiometricReady()
                        }
                    } label: {
                        Label("Sign in as \(biometricEmail) with \(BiometricAvailability.label)",
                              systemImage: BiometricAvailability.kind == .touchID ? "touchid" : "faceid")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.Colors.brand)
                    .disabled(authStore.isLoading)
                }

                if resetSent {
                    Label {
                        Text("Password reset email sent. Check your inbox.")
                    } icon: {
                        Image(systemName: "envelope.badge")
                            .foregroundStyle(Theme.Colors.brand)
                    }
                    .font(.callout)
                    .multilineTextAlignment(.center)
                }

                Button("Forgot Password?") {
                    Task { resetSent = await authStore.sendPasswordReset(email: email) }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .disabled(authStore.isLoading || email.isEmpty)

                Button("Create Account") { showSignUp = true }
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 20)
            .frame(maxWidth: 460)
        }
        .sheet(isPresented: $showSignUp) {
            SignUpView()
        }
        .onAppear { refreshBiometricReady() }
    }

    private func refreshBiometricReady() {
        biometricEmail = BiometricCredentialGate(store: KeychainBiometricCredentialStore(),
                                                 biometricsAvailable: BiometricAvailability.isAvailable).buttonEmail
    }
}

extension View {
    /// "Use Face ID next time?" after a password sign-in (horizon#10). Attached to the root, not
    /// SignInView, because SignInView is replaced the moment the session lands.
    func biometricOfferAlert(_ authStore: AuthStore) -> some View {
        // Captured here so the button acts on this credential, not on state read after the alert
        // dismisses (the isPresented setter runs before the button action).
        let offer = authStore.biometricOfferToPresent
        return alert("Couldn't save",
                     isPresented: Binding(get: { authStore.biometricSaveError != nil },
                                          set: { if !$0 { authStore.biometricSaveError = nil } }),
                     actions: { Button("OK", role: .cancel) {} },
                     message: { Text(authStore.biometricSaveError ?? "") })
        .alert("Use \(BiometricAvailability.label) next time?",
               isPresented: Binding(get: { offer != nil },
                                    set: { if !$0 { authStore.pendingBiometricOffer = nil } }),
               actions: {
                   Button("Use \(BiometricAvailability.label)") { if let offer { authStore.acceptBiometricOffer(offer) } }
                   Button("Not Now", role: .cancel) { authStore.pendingBiometricOffer = nil }
               },
               message: { Text("Your email and password are kept in this device's Keychain, protected by \(BiometricAvailability.label).") })
    }
}
