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

/// The pre-auth welcome view. Shows the Felt Faction brand, a
/// prominent invite code entry, and the Sign in with Apple / Google
/// buttons — gated on a valid invite so the user is *asked* to
/// enter their join code, not silently allowed to skip it.
private struct WelcomeView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var inviteFieldFocused: Bool
    @State private var inviteCode: String = ""
    @State private var isValidatingCode = false

    /// True when the user has a valid pending invite AND a sign-in
    /// isn't already in flight. Drives the sign-in button enabled
    /// state — the gate.
    private var canSignIn: Bool {
        appState.pendingInvite != nil && !appState.isSigningIn
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                brandSection
                gateSection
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

    // MARK: - Gate (the invite code entry + status)

    @ViewBuilder
    private var gateSection: some View {
        VStack(spacing: 16) {
            // Headline — makes the "by invitation only" promise
            // explicit and front-and-center, not buried in a footer.
            Text("Invitation required")
                .font(.headline)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Text("Enter the code from your invite. New members get one from the admin.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            inviteEntryField

            statusBanner
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(
                            appState.pendingInvite != nil ? Color.green.opacity(0.5) : .white.opacity(0.1),
                            lineWidth: 1
                        )
                )
        )
        .animation(.easeInOut(duration: 0.2), value: appState.pendingInvite != nil)
    }

    @ViewBuilder
    private var inviteEntryField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Invitation code")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            HStack(spacing: 8) {
                TextField("felt_xxxxxxxx", text: $inviteCode)
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($inviteFieldFocused)
                    .padding(14)
                    .background(.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.white)
                    .accessibilityLabel("Invitation code")
                    .accessibilityHint("Enter the code from your invite message")
                    .onSubmit(applyInviteCode)
                Button {
                    applyInviteCode()
                } label: {
                    if isValidatingCode {
                        ProgressView().tint(.gold)
                            .frame(width: 60, height: 28)
                    } else {
                        Text("Apply")
                            .fontWeight(.semibold)
                            .frame(width: 60)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.gold)
                .controlSize(.large)
                .disabled(inviteCode.trimmingCharacters(in: .whitespaces).isEmpty || isValidatingCode)
                .accessibilityLabel("Apply invitation code")
            }
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if appState.pendingInvite != nil {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Text("Invitation accepted. Sign in below to enter.")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else if let error = appState.lastAuthError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
        } else {
            // Empty state — no invite, no error. Show the
            // "need an invite" hint as the cold-opener's next step.
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "envelope.badge")
                    .foregroundStyle(.secondary)
                Text("Don't have a code? Ask the admin — Felt Faction is by invitation only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Sign-in (gated)

    @ViewBuilder
    private var signInSection: some View {
        VStack(spacing: 12) {
            // Sign in with Apple — the primary auth path. The
            // button handles the Apple ID sheet + Touch ID auth.
            // onCompletion gets the credential; we pass the
            // identity token to AppState. Do NOT also call
            // appState.signInWithApple() (would trigger a second
            // Apple ID sheet via SignInManager).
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
            .disabled(!canSignIn)
            .opacity(canSignIn ? 1.0 : 0.45)
            .accessibilityHint(canSignIn ? "Sign in with your Apple ID" : "Enter your invitation code above to enable sign in")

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
            .disabled(!canSignIn)
            .opacity(canSignIn ? 1.0 : 0.45)
            .accessibilityHint(canSignIn ? "Sign in with your Google account" : "Enter your invitation code above to enable sign in")

            if !canSignIn && appState.pendingInvite == nil && !appState.isSigningIn {
                Text("Sign in unlocks once your invitation code is accepted.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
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

    // MARK: - Actions

    private func applyInviteCode() {
        let trimmed = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        inviteFieldFocused = false
        Task {
            isValidatingCode = true
            await appState.validateInviteCode(trimmed)
            isValidatingCode = false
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
