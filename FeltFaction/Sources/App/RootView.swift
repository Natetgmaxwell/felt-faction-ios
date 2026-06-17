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

/// The pre-auth welcome view. Shows the Felt Faction brand, an
/// optional invite code entry, and Sign in with Apple / Google.
private struct WelcomeView: View {
    @Environment(AppState.self) private var appState
    @State private var inviteCode: String = ""
    @State private var isValidatingCode = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer().frame(height: 60)

                Image(systemName: "suit.diamond.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.gold)
                Text("Felt Faction")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.white)
                Text("Don't Fold, Finance.")
                    .font(.title3)
                    .foregroundStyle(.gold)

                Spacer().frame(height: 32)

                inviteEntrySection

                if appState.pendingInvite != nil {
                    Text("✓ Invitation accepted. Sign in below to continue.")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .padding(.horizontal, 32)
                }

                if let error = appState.lastAuthError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 32)
                        .multilineTextAlignment(.center)
                }

                Spacer().frame(height: 24)

                signInButtons

                Spacer().frame(height: 16)

                Text("By invitation only. The House is watching.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 40)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
        }
        .background(.black)
    }

    @ViewBuilder
    private var inviteEntrySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Invitation code")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            HStack {
                TextField("Enter your code", text: $inviteCode)
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
                Button {
                    Task {
                        isValidatingCode = true
                        await appState.validateInviteCode(inviteCode.trimmingCharacters(in: .whitespaces))
                        isValidatingCode = false
                    }
                } label: {
                    if isValidatingCode {
                        ProgressView().tint(.gold)
                    } else {
                        Text("Apply").fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.gold)
                .disabled(inviteCode.isEmpty || isValidatingCode)
            }
        }
    }

    @ViewBuilder
    private var signInButtons: some View {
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

            // Continue with Google
            Button {
                Task { /* TODO (0.3): Google sign-in flow */ }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "g.circle.fill")
                    Text("Continue with Google")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(.black)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .disabled(appState.isSigningIn)
        }
    }
}

// MARK: - Helpers

/// Format the PersonNameComponents from Apple into a display name.
/// Returns nil if both given and family names are missing.
private func formatName(_ name: PersonNameComponents?) -> String? {
    guard let name = name else { return nil }
    let parts = [name.givenName, name.familyName].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}
