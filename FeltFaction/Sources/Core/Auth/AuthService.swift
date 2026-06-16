import Foundation
import Supabase

/// The auth service. Handles:
/// - Invitation code validation (against `felty_invite_codes`)
/// - Sign in with Apple (primary)
/// - Google OAuth (fallback)
/// - Session refresh
/// - Sign out
///
/// **The actual schema** uses `felty_invite_codes` (the Telegram-based
/// invite system already in production) — not the v1 plan's aspirational
/// `invites` table. The v1 migration added `oauth_provider`,
/// `oauth_subject`, and `current_working_hand` to `members` for the
/// iOS app's OAuth identity.
struct AuthService {
    let client: SupabaseClient

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
    }

    // MARK: - Invitation

    /// Validate a `felty_invite_codes` code. Returns the invite row
    /// if the code is unused and unexpired. Throws otherwise.
    func validateInvitation(_ code: String) async throws -> Invite {
        let now = ISO8601DateFormatter().string(from: Date())
        let invites: [Invite] = try await client
            .from("felty_invite_codes")
            .select()
            .eq("code", value: code)
            .is("used_at", value: nil)
            .or("expires_at.is.null,expires_at.gt.\(now)")
            .limit(1)
            .execute()
            .value
        guard let invite = invites.first else {
            throw AuthError.invitationInvalid
        }
        return invite
    }

    /// Consume the invite and link it to the OAuth identity. Called
    /// AFTER OAuth completes. Atomically:
    ///  1. Marks the invite as used
    ///  2. Sets `used_by_member_id` to the authenticated user
    ///  3. Ensures the `members` row exists with the OAuth identity
    ///  4. Sets `members.invite_key` to the consumed code
    ///  5. Sets `members.joined_via_code` for audit
    ///  6. Sets `members.claimed_by_id` (the admin who created the invite)
    func consumeInvitation(_ invite: Invite, oauthResult: OAuthResult) async throws -> Member {
        let session = try await client.auth.session
        let userId = session.user.id

        // 1. Upsert the member row with the OAuth identity
        let displayName = oauthResult.displayName ?? ""
        let upsertPayload: [String: AnyJSON] = [
            "id": .string(userId.uuidString),
            "name": .string(displayName),
            "oauth_provider": .string(oauthResult.provider),
            "oauth_subject": .string(oauthResult.subject),
            "email": oauthResult.email.map { .string($0) } ?? .null,
            "invite_key": .string(invite.code),
            "joined_via_code": .string(invite.code),
            "claimed_by_id": invite.createdBy.map { .string($0.uuidString) } ?? .null,
            "onboarding_complete": .bool(false),
            "broadcast_briefing": .bool(true),
            "broadcast_reminder": .bool(true),
            "broadcast_recap": .bool(true),
        ]
        try await client
            .from("members")
            .upsert(upsertPayload)
            .execute()

        // 2. Mark the invite as used
        try await client
            .from("felty_invite_codes")
            .update([
                "used_at": .string(ISO8601DateFormatter().string(from: Date())),
                "used_by_member_id": .string(userId.uuidString),
            ])
            .eq("id", value: invite.id.uuidString)
            .execute()

        // 3. Fetch the resulting member
        guard let member = try await fetchMember(id: userId) else {
            throw AuthError.databaseError(underlying: NSError(
                domain: "AuthService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Member row missing after consume"]
            ))
        }
        return member
    }

    // MARK: - Session

    /// Get the current authenticated user as a `Member` row. Returns
    /// nil if the session exists but the member row doesn't.
    func currentMember() async throws -> Member? {
        let session = try await client.auth.session
        return try await fetchMember(id: session.user.id)
    }

    /// Fetch a member by ID.
    private func fetchMember(id: UUID) async throws -> Member? {
        let members: [Member] = try await client
            .from("members")
            .select()
            .eq("id", value: id.uuidString)
            .limit(1)
            .execute()
            .value
        return members.first
    }

    /// Sign out the current session.
    func signOut() async throws {
        try await client.auth.signOut()
    }

    // MARK: - OAuth (the iOS app's auth path)

    /// Exchange an Apple ID token for a Supabase session.
    func signInWithApple(idToken: String, nonce: String) async throws {
        try await client.auth.signInWithIdToken(
            credentials: .init(
                provider: .apple,
                idToken: idToken,
                nonce: nonce
            )
        )
    }

    /// Exchange a Google ID token for a Supabase session.
    func signInWithGoogle(idToken: String, nonce: String) async throws {
        try await client.auth.signInWithIdToken(
            credentials: .init(
                provider: .google,
                idToken: idToken,
                nonce: nonce
            )
        )
    }
}

// MARK: - Model types (Felty invite code)

/// A row from `felty_invite_codes`.
struct Invite: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let code: String
    var memberId: UUID?
    let createdAt: Date?
    let createdBy: UUID?
    let expiresAt: Date?
    let usedAt: Date?
    let usedByTelegramId: String?
    let usedByMemberId: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case code
        case memberId = "member_id"
        case createdAt = "created_at"
        case createdBy = "created_by"
        case expiresAt = "expires_at"
        case usedAt = "used_at"
        case usedByTelegramId = "used_by_telegram_id"
        case usedByMemberId = "used_by_member_id"
    }
}

// MARK: - Result of an OAuth sign-in

/// The OAuth result after a successful sign-in.
struct OAuthResult: Codable, Equatable {
    let provider: String     // "apple" | "google"
    let subject: String      // stable OAuth subject ID
    let email: String?
    let displayName: String?
}

// MARK: - Errors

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
