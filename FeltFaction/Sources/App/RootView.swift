import SwiftUI
import AuthenticationServices

/// The root view. Routes between the auth flow and the main app
/// based on the current `AppState`.
struct RootView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        switch appState.authState {
        case .unknown:
            LoadingView()
        case .signedOut:
            WelcomeView()
        case .signedIn(let role):
            MainTabView(role: role)
        case .vaultLocked(let role):
            InvitationGateView(role: role)
        }
    }
}

private struct LoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "suit.diamond.fill")
                .font(.system(size: 48))
                .foregroundStyle(.gold)
            Text("The House awaits…")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}

/// The pre-auth welcome view. Shown when the user has no
/// Supabase session. The SiwA button is always available —
/// there is no pre-sign-in gate. After SiwA, the user lands
/// in either `MainTabView` (returning user with a valid
/// `invite_key` — the DB remembers) or `InvitationGateView`
/// (the "vault", for users without a code).
///
/// **Pre-sign-in invite is still honored:** if `pendingInvite`
/// is set (from a Universal Link tap), the user sees a
/// confirmation banner — "We have your invite. Sign in to
/// claim it." The code is NOT consumed here; it's consumed
/// after SiwA in the Universal Link case via
/// `completeSignInWithApple`, or in the vault via
/// `completeVaultUnlock`.
private struct WelcomeView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                brandSection
                if appState.pendingInvite != nil {
                    pendingInviteBanner
                }
                signInSection
                footer
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 56)
            .padding(.bottom, 40)
        }
        .background(.black)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Brand

    @ViewBuilder
    private var brandSection: some View {
        VStack(spacing: 8) {
            Image(systemName: "suit.diamond.fill")
                .font(.system(size: 64))
                .foregroundStyle(.gold)
                .accessibilityHidden(true)
            Text("Felt Faction")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
            Text("Don't Fold, Finance.")
                .font(.title3)
                .foregroundStyle(.gold)
        }
    }

    // MARK: - Pending invite banner

    /// Shown when a Universal Link was tapped before the user
    /// opened the app. The `pendingInvite` is already
    /// validated; the user just needs to sign in to claim it.
    @ViewBuilder
    private var pendingInviteBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Text("We have your invite. Sign in to claim it.")
                .font(.caption)
                .foregroundStyle(.green)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.green.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.green.opacity(0.4), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - Sign-in (always available)

    @ViewBuilder
    private var signInSection: some View {
        VStack(spacing: 12) {
            // Sign in with Apple — the primary auth path.
            // The button handles the Apple ID sheet + Touch ID
            // authentication. The onCompletion callback gets the
            // credential with the identity token; we pass it
            // directly to Supabase. Do NOT also call
            // appState.signInWithApple() (which would trigger a
            // second Apple ID sheet via the SignInManager).
            SignInWithAppleButton(.signIn) { request in
                request.requestedScopes = [.fullName, .email]
            } onCompletion: { result in
                switch result {
                case .success(let authorization):
                    if let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                       let tokenData = credential.identityToken,
                       let token = String(data: tokenData, encoding: .utf8) {
                        let name = formatName(credential.fullName)
                        let email = credential.email
                        Task {
                            await appState.completeSignInWithApple(
                                idToken: token,
                                displayName: name,
                                email: email
                            )
                        }
                    }
                case .failure(let error):
                    appState.lastAuthError = error.localizedDescription
                }
            }
            .signInWithAppleButtonStyle(.white)
            .frame(maxWidth: 500)
            .frame(height: 52)
            .disabled(appState.isSigningIn)
            .accessibilityHint("Sign in with your Apple ID")

            // Continue with Google
            Button {
                Task { /* TODO: Google sign-in flow */ }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "g.circle.fill")
                    Text("Continue with Google")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(.black)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .disabled(appState.isSigningIn)
            .accessibilityHint("Sign in with your Google account")
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 4) {
            Text("By invitation only. The House is watching.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Helpers

    /// The SiwA button's onCompletion just landed; show a
    /// subtle loading state. The button's own ProgressView
    /// is not used (the platform button doesn't accept a
    /// custom label), so we just disable the buttons.
}

// MARK: - Helpers

/// Format the PersonNameComponents from Apple into a display name.
/// Returns nil if both given and family names are missing.
private func formatName(_ name: PersonNameComponents?) -> String? {
    guard let name = name else { return nil }
    let parts = [name.givenName, name.familyName].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}
