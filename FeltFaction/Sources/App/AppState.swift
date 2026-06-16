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
        case signedOut                // no user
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

    /// The active season (populated in v1 from Supabase).
    var activeSeason: Season?

    /// The active session (populated in v1 from Supabase).
    var activeSession: Session?

    /// Initialize the app state. Kicks off the auth check.
    init() {
        Task { await refreshAuth() }
    }

    /// Re-check the auth state with Supabase. Called on app launch
    /// and after sign-in / sign-out events.
    func refreshAuth() async {
        // TODO (0.3): replace with real Supabase session check
        // For now, leave as .unknown → WelcomeView
        authState = .signedOut
    }

    /// Sign out the current user.
    func signOut() async {
        // TODO (0.3): call Supabase auth.signOut()
        currentMember = nil
        authState = .signedOut
    }

    // MARK: - Invite URL handling (0.10)

    /// Handle a Universal Link or custom URL scheme that points at
    /// an invitation. Extracts the token, validates it, and routes
    /// the app to the appropriate state.
    ///
    /// Expected URL shapes:
    /// - `feltfaction://invite/<token>` (custom URL scheme fallback)
    /// - `https://feltfaction.app/invite/<token>` (Universal Link)
    func handleInviteURL(_ url: URL) async {
        guard let token = InvitationURLParser.extractToken(from: url) else {
            return
        }
        // TODO (0.3): validate the token via AuthService.validateInvitation,
        // then transition the auth state to a "ready to sign in" state
        // with the validated token pre-loaded for the OAuth flow.
    }
}
