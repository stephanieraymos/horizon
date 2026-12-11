import SwiftUI
import AppShellKit
import BiometricAuth
import SupabaseSessionKit

/// Horizon's sign-in — a thin themed wrapper over the shared
/// `AppShellKit.AppShellAuthView` (native fields → keyboard text-replacement +
/// password autofill preserved). Signs in through the shared `AuthSession`
/// (email/password + error + busy) and keeps Horizon's extra affordances (Forgot
/// Password, Create Account) pinned below the shared card.
struct SignInView: View {
    @Environment(AuthSession.self) private var auth
    @State private var email      = ""
    @State private var password   = ""
    @State private var showSignUp = false
    @State private var resetSent  = false

    private var biometric: BiometricSignIn { horizonBiometric }
    private var isBusy: Bool { auth.isBusy || biometric.isBusy }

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
            error: auth.errorMessage ?? biometric.message,
            isBusy: isBusy,
            onSubmit: { Task { await auth.signIn(email: email, password: password) } },
            accessory: {
                if biometric.canSignIn {
                    Button {
                        Task { await auth.signInWithBiometrics() }
                    } label: {
                        Label(biometricTitle, systemImage: biometric.kind.symbol)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.Colors.brand)
                    .disabled(isBusy)
                }
            }
        )
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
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
                    Task { resetSent = await auth.resetPassword(email: email) }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .disabled(isBusy || email.isEmpty)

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
        .onAppear { biometric.refresh() }
    }

    /// The saved email can be unknown without a prompt ("").
    private var biometricTitle: String {
        guard let email = biometric.savedEmail, !email.isEmpty else { return "Sign in with \(biometric.kind.name)" }
        return "Sign in as \(email) with \(biometric.kind.name)"
    }
}
