import Foundation
import Observation
import Supabase

/// The global app state. Single source of truth for auth, role,
/// active season, and active session.
///
/// Driven by `@Observable` (iOS 17+). Inject via `.environment(appState)`
/// at the WindowGroup root.
@Observable
@MainActor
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

    /// The active season (populated from Supabase on sign-in).
    var activeSeason: Season?

    /// The active session — the most recent event with status 'active'
    /// or 'planned' in the near future.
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
                await loadActiveSeason()
                await loadActiveSession()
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
        self.activeSeason = nil
        self.activeSession = nil
        self.authState = .signedOut
    }

    // MARK: - Active season + session

    /// Load the active season from Supabase. Called on sign-in
    /// and on pull-to-refresh in the Standings view.
    func loadActiveSeason() async {
        do {
            let adminService = AdminService()
            let seasons = try await adminService.listSeasons()
            self.activeSeason = seasons.first { $0.status == .active }
                ?? seasons.first { $0.status == .pending }
        } catch {
            // Best effort — Standings view handles the missing-season case
        }
    }

    /// Load the active session from Supabase. The active session
    /// is the most recent event with status 'active' or 'planned'
    /// in the near future (next 24h).
    func loadActiveSession() async {
        do {
            struct EventLite: Codable {
                let id: UUID
                let date: Date
                let theme: String?
                let location: String?
                let status: String?
                let current_phase: String?
                let phase_started_at: Date?
                let broadcast_status: String?
                let last_broadcast_at: Date?
                let created_at: Date?
                let updated_at: Date?
            }
            // Get the next 24h of events with status 'active' or 'planned'
            let now = Date()
            let tomorrow = now.addingTimeInterval(86_400)
            let events: [EventLite] = try await authService.client
                .from("events")
                .select("id, date, theme, location, status, current_phase, phase_started_at, broadcast_status, last_broadcast_at, created_at, updated_at")
                .in("status", values: ["planned", "active", "settling"])
                .lte("date", value: tomorrow)
                .order("date", ascending: true)
                .limit(1)
                .execute()
                .value
            if let event = events.first {
                self.activeSession = Session(
                    id: event.id,
                    date: event.date,
                    theme: event.theme,
                    location: event.location,
                    status: Session.Status(rawValue: event.status ?? ""),
                    createdAt: event.created_at,
                    broadcastStatus: event.broadcast_status,
                    lastBroadcastAt: event.last_broadcast_at,
                    currentPhase: event.current_phase.flatMap { Session.Phase(rawValue: $0) },
                    phaseStartedAt: event.phase_started_at,
                    updatedAt: event.updated_at
                )
            } else {
                self.activeSession = nil
            }
        } catch {
            self.activeSession = nil
        }
    }

    // MARK: - Invite flow

    /// Handle a Universal Link or custom URL scheme that points at
    /// an invitation. Extracts the code, validates it, and stores
    /// the result in `pendingInvite` for the sign-in flow.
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

    /// Complete the Sign in with Apple flow. Called by the
    /// `SignInWithAppleButton.onCompletion` callback in
    /// `RootView.swift` with the identity token from the Apple ID
    /// sheet.
    ///
    /// Two paths from here:
    /// 1. **Pre-sign-in invite** — the user entered a code in
    ///    `WelcomeView` before tapping Sign in with Apple. The
    ///    `consumeInvitation` path creates the member row + marks
    ///    the invite as used.
    /// 2. **No pre-sign-in invite** — the user signed in without a
    ///    code (new user). The `createMemberFromOAuth` path
    ///    creates the member row from just the OAuth identity. The
    ///    post-sign-in `InvitationGateView` (designed in
    ///    `design/felt-faction-invitation-flow`) handles the
    ///    invite later — it fires for any member whose
    ///    `claimed_by_id` is null.
    func completeSignInWithApple(idToken: String, displayName: String? = nil, email: String? = nil) async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            // 1. Exchange the identity token with Supabase
            try await authService.signInWithApple(idToken: idToken, nonce: "")

            // 2. Build the OAuthResult for member creation
            //    (The struct's stored-property order is
            //    provider, subject, email, displayName — Swift
            //    requires that order in the memberwise initializer.)
            let oauthResult = OAuthResult(
                provider: "apple",
                subject: "",  // Apple doesn't surface the subject to the app
                email: email,
                displayName: displayName
            )

            // 3. Create or update the member row
            if let invite = pendingInvite {
                // User entered a pre-sign-in invite code — consume it
                let member = try await authService.consumeInvitation(invite, oauthResult: oauthResult)
                self.currentMember = member
            } else {
                // New user without a pre-sign-in invite — create
                // the member row from OAuth alone. The post-sign-in
                // gate handles the invite.
                let member = try await authService.createMemberFromOAuth(oauthResult)
                self.currentMember = member
            }

            // 4. Load the active season + session
            await loadActiveSeason()
            await loadActiveSession()

            // 5. Transition to signed-in
            if let member = self.currentMember {
                self.authState = .signedIn(member.isAdmin == true ? .admin : .member)
                self.pendingInvite = nil
                self.lastAuthError = nil
                // 6. Register for push notifications now that we're signed in
                await PushNotificationManager.shared.requestAuthorizationAndRegister()
            }
        } catch {
            self.lastAuthError = error.localizedDescription
        }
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

            // 3. Load the active season + session
            await loadActiveSeason()
            await loadActiveSession()

            // 4. Transition to signed-in
            if let member = self.currentMember {
                self.authState = .signedIn(member.isAdmin == true ? .admin : .member)
                self.pendingInvite = nil
                self.lastAuthError = nil

                // 5. Register for push notifications now that we're signed in
                await PushNotificationManager.shared.requestAuthorizationAndRegister()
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
