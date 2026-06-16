import Foundation
import Observation

/// The global app state. Single source of truth for auth, role,
/// active season, and active session.
///
/// Driven by `@Observable` (iOS 17+). Inject via `.environment(appState)`
/// at the WindowGroup root.
@Observable
final class AppState {
    /// Auth state for the current user.
    enum AuthState: Equatable {
        case unknown                  // not yet determined (boot)
        case signedOut                // no user, or pending invite
        case signedIn(Role)           // user is authenticated
    }

    /// User role. Drives the navigation (admin sees admin tabs).
    enum Role: String, Codable, Equatable {
        case member
        case admin
    }

    /// Current auth state.
    var authState: AuthState = .unknown

    /// The current member (after sign-in). Populated from Supabase.
    var currentMember: Member?

    /// The pending invite, set when a Universal Link / manual code
    /// is validated. Cleared after the user signs in (or if the
    /// invite is invalid).
    var pendingInvite: Invite?

    /// The active season (populated in v1 from Supabase).
    var activeSeason: Season?

    /// The active session (populated in v1 from Supabase).
    var activeSession: Session?

    /// The auth service.
    private let authService: AuthService

    /// The sign-in manager (for Apple/Google flows).
    let signInManager = SignInManager()

    /// The last auth error to surface in the UI.
    var lastAuthError: String?

    /// Whether a sign-in is in progress.
    var isSigningIn: Bool = false

    init(authService: AuthService = AuthService()) {
        self.authService = authService
        signInManager.delegate = self
        Task { await refreshAuth() }
    }

    // MARK: - Auth lifecycle

    /// Re-check the auth state with Supabase. Called on app launch
    /// and after sign-in / sign-out events.
    func refreshAuth() async {
        do {
            if let member = try await authService.currentMember() {
                self.currentMember = member
                self.authState = .signedIn(member.isAdmin == true ? .admin : .member)
            } else {
                self.authState = .signedOut
            }
        } catch {
            self.authState = .signedOut
        }
    }

    /// Sign out the current user.
    func signOut() async {
        do {
            try await authService.signOut()
        } catch {
            // Logged but not surfaced — sign-out should be best-effort.
        }
        self.currentMember = nil
        self.authState = .signedOut
    }

    // MARK: - Invite flow

    /// Handle a Universal Link or custom URL scheme that points at
    /// an invitation. Extracts the code, validates it, and stores
    /// the result in `pendingInvite` for the sign-in flow.
    ///
    /// Expected URL shapes:
    /// - `feltfaction://invite/<code>` (custom URL scheme fallback)
    /// - `https://feltfaction.app/invite/<code>` (Universal Link)
    func handleInviteURL(_ url: URL) async {
        guard let code = InvitationURLParser.extractToken(from: url) else {
            return
        }
        await validateInviteCode(code)
    }

    /// Manually enter an invite code (typed by the user).
    func validateInviteCode(_ code: String) async {
        do {
            self.pendingInvite = try await authService.validateInvitation(code)
            self.lastAuthError = nil
        } catch {
            self.pendingInvite = nil
            self.lastAuthError = error.localizedDescription
        }
    }

    /// Clear the pending invite (e.g., user wants to sign in without
    /// an invite, or they want to use a different code).
    func clearPendingInvite() {
        self.pendingInvite = nil
        self.lastAuthError = nil
    }

    // MARK: - Sign-in flows

    /// Start the Sign in with Apple flow.
    func signInWithApple() {
        isSigningIn = true
        signInManager.startSignInWithApple()
    }

    /// Complete the sign-in after OAuth credentials are received.
    /// Called by SignInManagerDelegate.
    fileprivate func completeSignIn(oauthResult: OAuthResult, idToken: String, nonce: String) async {
        defer { isSigningIn = false }
        do {
            // 1. Exchange OAuth credentials with Supabase
            if oauthResult.provider == "apple" {
                try await authService.signInWithApple(idToken: idToken, nonce: nonce)
            } else {
                try await authService.signInWithGoogle(idToken: idToken, nonce: nonce)
            }

            // 2. If there's a pending invite, consume it
            if let invite = pendingInvite {
                let member = try await authService.consumeInvitation(invite, oauthResult: oauthResult)
                self.currentMember = member
            } else if let member = try await authService.currentMember() {
                self.currentMember = member
            }

            // 3. Transition to signed-in
            if let member = self.currentMember {
                self.authState = .signedIn(member.isAdmin == true ? .admin : .member)
                self.pendingInvite = nil
                self.lastAuthError = nil
            }
        } catch {
            self.lastAuthError = error.localizedDescription
        }
    }
}

// MARK: - SignInManagerDelegate

extension AppState: SignInManagerDelegate {
    func signInManager(_ manager: SignInManager, didCompleteAppleWith idToken: String, nonce: String, result: OAuthResult) {
        Task { await completeSignIn(oauthResult: result, idToken: idToken, nonce: nonce) }
    }

    func signInManager(_ manager: SignInManager, didCompleteGoogleWith idToken: String, nonce: String, result: OAuthResult) {
        Task { await completeSignIn(oauthResult: result, idToken: idToken, nonce: nonce) }
    }

    func signInManager(_ manager: SignInManager, didFailWith error: Error) {
        isSigningIn = false
        if let authError = error as? AuthError {
            lastAuthError = authError.errorDescription
        } else {
            lastAuthError = error.localizedDescription
        }
    }
}
