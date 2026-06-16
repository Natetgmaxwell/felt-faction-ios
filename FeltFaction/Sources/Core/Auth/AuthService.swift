import Foundation
import Supabase

/// The auth service. Handles:
/// - Invitation token validation (the gate)
/// - Sign in with Apple (primary)
/// - Google OAuth (fallback)
/// - Session refresh
/// - Sign out
///
/// The token validation happens BEFORE any OAuth flow. The token
/// is the *invitation*; OAuth is the *identity*. The token is
/// single-use and time-limited.
///
/// TODO (0.3): implement the full flow.
struct AuthService {
    let client: SupabaseClient

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
    }

    /// Validate an invitation token. Returns the token's metadata
    /// (name placeholder, tier) if the token is unused and not
    /// expired. Throws otherwise.
    func validateInvitation(_ token: String) async throws -> InvitationMetadata {
        // TODO (0.3): query the `invites` table via Supabase REST
        //   let invites: [Invite] = try await client
        //     .from("invites")
        //     .select()
        //     .eq("key", value: token)
        //     .eq("is_used", value: false)
        //     .gt("expires_at", value: ISO8601DateFormatter().string(from: .now))
        //     .limit(1)
        //     .execute()
        //     .value
        //   guard let invite = invites.first else {
        //     throw AuthError.invitationInvalid
        //   }
        //   return InvitationMetadata(
        //     memberNamePlaceholder: invite.memberNamePlaceholder ?? "",
        //     tier: Member.Tier(rawValue: invite.tier ?? "walk_in") ?? .walkIn,
        //     expiresAt: invite.expiresAt ?? .distantFuture
        //   )
        fatalError("Not implemented yet — see 0.3 in plans/felt-faction-ios-v1-plan")
    }

    /// Consume the invitation token and create / link the member
    /// account. Called AFTER OAuth completes.
    func consumeInvitation(
        _ token: String,
        oauthProvider: String,
        oauthSubject: String,
        displayName: String
    ) async throws -> Member {
        // TODO (0.3): atomic update of `invites` (mark used) and
        // upsert into `members`
        fatalError("Not implemented yet — see 0.3 in plans/felt-faction-ios-v1-plan")
    }

    /// Sign in with Apple. Returns the OAuth credential's
    /// `user` (the Apple ID subject) and `email` (if provided).
    func signInWithApple() async throws -> OAuthResult {
        // TODO (0.3): implement via AuthenticationServices framework
        // + Supabase auth.signInWithIdToken(credentials:)
        fatalError("Not implemented yet — see 0.3 in plans/felt-faction-ios-v1-plan")
    }

    /// Sign in with Google. Returns the OAuth result.
    func signInWithGoogle() async throws -> OAuthResult {
        // TODO (0.3): implement via GoogleSignIn SDK
        // + Supabase auth.signInWithIdToken(credentials:)
        fatalError("Not implemented yet — see 0.3 in plans/felt-faction-ios-v1-plan")
    }

    /// Get the current session (if any). Used by `AppState.refreshAuth`.
    func currentSession() async -> Member? {
        // TODO (0.3): read Supabase session + fetch member row
        return nil
    }

    /// Sign out.
    func signOut() async throws {
        // TODO (0.3): call client.auth.signOut()
    }
}

/// Metadata for a valid invitation token.
struct InvitationMetadata: Codable, Equatable {
    let memberNamePlaceholder: String
    let tier: Member.Tier
    let expiresAt: Date
}

/// Raw invite row from the `invites` table.
struct Invite: Codable, Identifiable, Equatable {
    let id: UUID
    let key: String
    let memberNamePlaceholder: String?
    let tier: String?
    let isUsed: Bool
    let expiresAt: Date?
    let claimedById: UUID?
    let createdById: UUID?
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case key
        case memberNamePlaceholder = "member_name_placeholder"
        case tier
        case isUsed = "is_used"
        case expiresAt = "expires_at"
        case claimedById = "claimed_by_id"
        case createdById = "created_by_id"
        case createdAt = "created_at"
    }
}

/// Result of an OAuth sign-in.
struct OAuthResult: Codable, Equatable {
    let provider: String    // "apple" or "google"
    let subject: String     // the OAuth subject (stable user ID)
    let email: String?
    let displayName: String?
}

/// Errors thrown by the auth flow.
enum AuthError: Error, LocalizedError {
    case invitationInvalid
    case invitationExpired
    case invitationAlreadyUsed
    case oauthFailed(underlying: Error)
    case sessionMissing
    case databaseError(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .invitationInvalid:
            return "This invitation couldn't be found. Ask the admin for a new one."
        case .invitationExpired:
            return "This invitation has expired. Ask the admin for a new one."
        case .invitationAlreadyUsed:
            return "This invitation was already used."
        case .oauthFailed(let underlying):
            return "Sign-in failed: \(underlying.localizedDescription)"
        case .sessionMissing:
            return "No active session. Please sign in."
        case .databaseError(let underlying):
            return "Database error: \(underlying.localizedDescription)"
        }
    }
}
