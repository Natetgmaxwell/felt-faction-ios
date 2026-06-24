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
                // 2026-06-17 fix: surface auth errors inline so the
                // user doesn't have to dig through the Xcode
                // console to see WHY Sign in with Apple failed.
                // Before this, appState.lastAuthError was set on
                // auth failure (in the SiwA button's
                // onCompletion .failure branch) but never
                // displayed — silent-failure mode. The error
                // string is whatever Apple/auth service returns
                // (e.g., "The authorization attempt failed for an
                // unknown reason." for ASAuthorizationError 1000,
                // or AKAuthenticationError -7026 for the
                // underlying keychain failure).
                if let error = appState.lastAuthError {
                    authErrorBanner(error)
                }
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
            // 2026-06-24: replaced the direct
            // SignInWithAppleButton with a regular
            // Button that calls the existing
            // SignInManager.signInWithApple() method.
            //
            // Why: the SignInWithAppleButton bypasses
            // the SignInManager, which means the
            // nonce isn't generated + passed to
            // Supabase's signInWithIdToken. Without
            // a valid nonce, GoTrue rejects the
            // token exchange and the SDK stores the
            // raw Apple identity token as the
            // access token. PostgREST then sees
            // auth.uid() = NULL (the Apple token's
            // 'sub' claim is the Apple subject, not
            // a Supabase auth.users.id).
            //
            // The SignInManager (already instantiated
            // + wired as AppState's delegate in
            // AppState.init) generates a real nonce
            // (random 32 chars) and passes it
            // through the full Apple auth flow →
            // signInWithIdToken → GoTrue exchange →
            // Supabase-issued access token.
            //
            // Per the user's diagnostic from
            // commit 60ceed9's diagnostic migration:
            //   auth_uid | user_email | is_authenticated
            //   null     | unknown    | false
            // The current code path results in
            // auth.uid() = NULL. Switching to
            // SignInManager fixes this.
            // 2026-06-24 (MVP Slice 1 — first
            // principles): replaced SignInManager
            // with an inline Apple sign-in flow.
            // Uses the SDK's signInWithIdToken
            // directly with a real nonce. The
            // SignInManager class is unused for
            // sign-in now (still exists for future
            // Google support).
            Button {
                appState.signInWithAppleInline()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "applelogo")
                        .font(.system(size: 18, weight: .medium))
                    Text("Sign in with Apple")
                        .font(.system(size: 17, weight: .medium))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Color.white)
                .foregroundStyle(.black)
                .cornerRadius(8)
            }
            .frame(maxWidth: 500)
            .disabled(appState.isSigningIn)
            .accessibilityHint("Sign in with your Apple ID")

            // 2026-06-24: removed the "Continue with
            // Google" button. Google sign-in is not
            // a current option per the user's signal:
            // "Also, could you please remove the sign
            // in with google—this is not a sign in
            // option at the moment."
            //
            // The Google sign-in infrastructure
            // (signInWithGoogle() in AuthService.swift,
            // didCompleteGoogleWith in SignInManager.swift)
            // is left in place — future use, easy to
            // re-add the button by restoring the lines
            // below.
            //
            // The auth provider enum (OAuthProvider.google)
            // and the provider: String field in OAuthResult
            // (AuthService.swift) are also left intact —
            // removing them is a separate refactor (would
            // require updating the iOS AuthPayloadTests).
        }
    }

    // MARK: - Auth error banner (NEW 2026-06-17)

    /// Inline error display for failed auth attempts. The
    /// error text is whatever the auth service set on
    /// `appState.lastAuthError` — for Sign in with Apple
    /// failures, that's typically the
    /// `ASAuthorizationError.localizedDescription` (e.g.,
    /// "The authorization attempt failed for an unknown
    /// reason." for code 1000) or the underlying Apple
    /// Keychain error (e.g., AKAuthenticationError -7026).
    /// The banner includes a dismiss affordance so the user
    /// can clear the error and try again.
    @ViewBuilder
    private func authErrorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign in failed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                appState.lastAuthError = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red.opacity(0.6))
            }
            .accessibilityLabel("Dismiss error")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.red.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.red.opacity(0.4), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .combine)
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
