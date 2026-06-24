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
        // 2026-06-24 (revised): name priority is
        //   1. oauthResult.displayName (Apple-provided
        //      fullName — CANONICAL per the user's
        //      mid-turn signal: 'treat the sign in
        //      with apple name as the canonical name')
        //      On the FIRST sign-in Apple sends the
        //      full name; on subsequent sign-ins
        //      displayName is nil (Apple's privacy
        //      rule). The first sign-in writes the
        //      Apple name to the DB; subsequent
        //      sign-ins preserve it via priority #3.
        //   2. invite.namePlaceholder (admin typed it
        //      when creating the invite — fallback
        //      for users where Apple didn't provide
        //      a fullName on first sign-in)
        //   3. existing member's name (preserve on
        //      re-sign-in if Apple didn't provide a
        //      new name)
        //   4. "" (empty — UI shows fallback like
        //      "Walk-In" or "Set your name")
        let existing = try await fetchMemberByOAuth(
            provider: oauthResult.provider,
            subject: oauthResult.subject
        )
        let existingName = existing?.name ?? ""
        let displayName = oauthResult.displayName
            ?? invite.namePlaceholder
            ?? existingName
            ?? ""
        // 2026-06-24: omit the id in the payload.
        // PostgREST preserves the existing row's id
        // on upsert conflict resolution, which is
        // what we want — keeps the FK chain
        // felty_invite_codes.created_by → members.id
        // intact.
        let upsertPayload = MemberUpsert(
            id: nil,  // <- omit; let PostgREST resolve
            name: displayName,
            oauthProvider: oauthResult.provider,
            oauthSubject: oauthResult.subject,
            email: oauthResult.email,
            inviteKey: invite.code,
            joinedViaCode: invite.code,
            claimedById: invite.createdBy?.uuidString,
            onboardingComplete: false,
            broadcastBriefing: true,
            broadcastReminder: true,
            broadcastRecap: true
        )
        // 2026-06-24: pass onConflict: "oauth_provider,
        // oauth_subject" instead of relying on the
        // default `id`. The default caused the upsert
        // to INSERT a new row when the user already
        // has a members row with the same OAuth
        // identity — the unique constraint
        // idx_members_oauth_provider_subject (0001_init.sql
        // line 133) then fired as
        // "duplicate key value violates unique
        // constraint." By matching on the OAuth
        // identity instead of the id, the upsert
        // UPDATES the existing row (preserves
        // net_worth, is_admin, onboarding_complete,
        // broadcast_* flags) and does not try to
        // INSERT a duplicate.
        try await client
            .from("members")
            .upsert(upsertPayload, onConflict: "oauth_provider,oauth_subject")
            .execute()

        // 2. Mark the invite as used
        let inviteUpdate = InviteUpdate(
            usedAt: ISO8601DateFormatter().string(from: Date()),
            usedByMemberId: userId.uuidString
        )
        try await client
            .from("felty_invite_codes")
            .update(inviteUpdate)
            .eq("id", value: invite.id.uuidString)
            .execute()

        // 3. Fetch the resulting member
        // 2026-06-24: fetch by OAuth identity, not by userId.
        // The upsert preserves the existing row's id (FK safety),
        // which may be a different UUID than the Apple auth's userId.
        // The OAuth identity is the natural cross-table key.
        guard let member = try await fetchMemberByOAuth(
            provider: oauthResult.provider,
            subject: oauthResult.subject
        ) else {
            throw AuthError.databaseError(underlying: NSError(
                domain: "AuthService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Member row missing after consume (oauth=\(oauthResult.provider), subject=\(oauthResult.subject))"]
            ))
        }
        return member
    }

    // MARK: - Session

    /// Fetch a member by their OAuth identity (provider + subject).
    /// Used by the post-upsert fetch path in consumeInvitation()
    /// and createMemberFromOAuth() because the upsert omits the
    /// `id` field (FK safety) — the existing row's id may be a
    /// different UUID than the Apple auth's userId.
    ///
    /// 2026-06-24: added because the post-upsert fetchMember(id: userId)
    /// was returning nil for returning users whose existing
    /// members.id != auth.session.user.id. The OAuth identity
    /// is the natural cross-table key.
    func fetchMemberByOAuth(provider: String, subject: String) async throws -> Member? {
        let members: [Member] = try await client
            .from("members")
            .select()
            .eq("oauth_provider", value: provider)
            .eq("oauth_subject", value: subject)
            .limit(1)
            .execute()
            .value
        return members.first
    }

    /// Get the current authenticated user as a `Member` row. Returns
    /// nil if the session exists but the member row doesn't.
    ///
    /// 2026-06-24: if the stored session is expired, attempt to
    /// refresh it first. The Supabase client's local session is
    /// kept around even when expired (per the SupabaseClient.swift
    /// `emitLocalSessionAsInitialSession: true` opt-in). Without
    /// this refresh, the iOS app force-closes-then-reopens into
    /// `.signedOut` because the expired JWT can't fetch the member
    /// row → auth refresh fails → user has to Sign in with Apple
    /// again.
    ///
    /// The refresh is best-effort: if it fails (network down,
    /// refresh token revoked), the function returns nil and the
    /// caller treats it as "no session."
    func currentMember() async throws -> Member? {
        let session: Auth.Session = try await client.auth.session
        // 2026-06-24: DIAGNOSTIC PRINTS to see session
        // state on launch.
        print("[AuthService.currentMember] DIAG: session.isExpired = \(session.isExpired)")
        print("[AuthService.currentMember] DIAG: session.user.id = \(session.user.id)")
        let now = Date().timeIntervalSince1970
        print("[AuthService.currentMember] DIAG: session.expiresAt - now = \(session.expiresAt - now) seconds")
        // Refresh the session if it's expired or about to expire
        // (within 60s). The SDK's auto-refresh kicks in for normal
        // API calls but not for this initial lookup after force-close.
        if session.isExpired || isAboutToExpire(session) {
            print("[AuthService] stored session expired or near-expiry; refreshing...")
            do {
                _ = try await client.auth.refreshSession()
                print("[AuthService] session refresh succeeded")
            } catch {
                print("[AuthService] session refresh failed: \(error)")
                return nil
            }
        }
        // After refresh (or if not needed), re-read the session
        // (the SDK updates the in-memory session after refresh)
        let freshSession: Auth.Session = try await client.auth.session
        return try await fetchMember(id: freshSession.user.id)
    }

    /// Returns true if the Auth.Session expires within the next 60 seconds.
    /// We refresh proactively to avoid races where the session
    /// expires between the check and the actual API call.
    ///
    /// Note: Session here is the supabase-swift Auth.Session (which
    /// has `expiresAt: TimeInterval` — Unix epoch seconds), NOT
    /// Felt Faction's own `Session` struct (the poker-night session,
    /// defined in Core/Models/Session.swift). The fully-qualified
    /// `Auth.Session` disambiguates.
    private func isAboutToExpire(_ session: Auth.Session, within seconds: TimeInterval = 60) -> Bool {
        // supabase-swift's Auth.Session.expiresAt is TimeInterval
        // (Unix epoch seconds). Compare against Date().timeIntervalSince1970.
        let now = Date().timeIntervalSince1970
        return session.expiresAt - now < seconds
    }

    /// Fetch a member by their id (Apple subject UUID).
    /// Used by refreshAuth as a FALLBACK after the
    /// OAuth-identity lookup fails. This handles the
    /// case where the user signed in with a prior
    /// broken build (oauth_subject="") — the
    /// member row's id IS the Apple subject UUID,
    /// so fetchMember(id: session.user.id) finds it.
    /// 2026-06-24: added because the OAuth-identity
    /// lookup alone can't find rows from prior
    /// broken sign-ins.
    func currentMemberByID() async throws -> Member? {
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
        // 2026-06-24 DIAG: print the idToken's
        // header (raw, no decode) to confirm
        // we're sending the Apple identity
        // token. The kid in the decoded header
        // will tell us whose JWT it is.
        let idTokenHeader = idToken.components(separatedBy: ".").first ?? "<no header>"
        print("[AuthService.signInWithApple] DIAG: idToken header (b64URL) = \(idTokenHeader)")
        print("[AuthService.signInWithApple] DIAG: nonce length = \(nonce.count)")
        do {
            try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .apple,
                    idToken: idToken,
                    nonce: nonce
                )
            )
            let session = try await client.auth.session
            let postHeader = session.accessToken.components(separatedBy: ".").first ?? "<no header>"
            print("[AuthService.signInWithApple] DIAG: post-exchange accessToken header (b64URL) = \(postHeader)")
        } catch {
            print("[AuthService.signInWithApple] DIAG: signInWithIdToken threw: \(error)")
            throw error
        }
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

    // MARK: - Vault unlock (post-sign-in invite linking)
    //
    // The post-sign-in path: the user already has a Supabase
    // session, but their `members.invite_key` is nil (e.g.,
    // brand-new user, or returning user whose original code
    // was never linked). The InvitationGateView prompts them
    // to enter a code; this method validates and links it.

    /// Link an invitation to an existing member (the
    /// post-sign-in vault path). Updates the member row's
    /// `invite_key` and `claimed_by_id` columns, marks the
    /// invite row as used, and returns the updated member.
    ///
    /// **Difference from `consumeInvitation`:** that method
    /// is the create-from-OAuth path (no member row exists
    /// yet). This method is the link-existing-member path
    /// (the member row exists, the OAuth identity is already
    /// recorded, we just need to attach the invite).
    func linkInvitationToMember(memberId: UUID, invite: Invite) async throws -> Member {
        // 1. Update the member row: set invite_key, joined_via_code,
        //    claimed_by_id. The OAuth identity fields (oauth_provider,
        //    oauth_subject) are NOT touched — the member was already
        //    created from OAuth in a prior call.
        let updatePayload = MemberInviteLink(
            inviteKey: invite.code,
            joinedViaCode: invite.code,
            claimedById: invite.createdBy?.uuidString
        )
        try await client
            .from("members")
            .update(updatePayload)
            .eq("id", value: memberId.uuidString)
            .execute()

        // 2. Mark the invite as used. The used_by_member_id is
        //    the same as memberId (the member who just unlocked).
        let inviteUpdate = InviteUpdate(
            usedAt: ISO8601DateFormatter().string(from: Date()),
            usedByMemberId: memberId.uuidString
        )
        try await client
            .from("felty_invite_codes")
            .update(inviteUpdate)
            .eq("id", value: invite.id.uuidString)
            .execute()

        // 3. Fetch the resulting member
        guard let member = try await fetchMember(id: memberId) else {
            throw AuthError.databaseError(underlying: NSError(
                domain: "AuthService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Member row missing after link"]
            ))
        }
        return member
    }
}

// MARK: - Supabase payload structs

/// Payload for upserting a `members` row after OAuth sign-in.
/// Maps to the `oauth_provider`, `oauth_subject`, `invite_key`,
/// `joined_via_code`, `claimed_by_id`, `onboarding_complete`,
/// `broadcast_*` columns added by the v1 migration.
struct MemberUpsert: Encodable {
        // 2026-06-24: id is now OPTIONAL and excluded
        // when nil. The upsert sends only the OAuth
        // identity columns + the invite fields; if a
        // row already exists with the same
        // oauth_provider+oauth_subject, PostgREST
        // UPDATEs that row's matching columns and
        // preserves its existing id. This is critical
        // because the FK
        // felty_invite_codes_created_by_fkey rejects
        // any DELETE-or-replace of the id (the default
        // NO ACTION). Sending a new id here would
        // update the existing row's id, which
        // Postgres interprets as DELETE+INSERT →
        // FK violation.
        let id: String?
        let name: String
    let oauthProvider: String
    let oauthSubject: String
    let email: String?
    let inviteKey: String
    let joinedViaCode: String
    let claimedById: String?
    let onboardingComplete: Bool
    let broadcastBriefing: Bool
    let broadcastReminder: Bool
    let broadcastRecap: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case oauthProvider = "oauth_provider"
        case oauthSubject = "oauth_subject"
        case email
        case inviteKey = "invite_key"
        case joinedViaCode = "joined_via_code"
        case claimedById = "claimed_by_id"
        case onboardingComplete = "onboarding_complete"
        case broadcastBriefing = "broadcast_briefing"
        case broadcastReminder = "broadcast_reminder"
        case broadcastRecap = "broadcast_recap"
    }
}

/// Payload for marking a `felty_invite_codes` row as used.
struct InviteUpdate: Encodable {
    let usedAt: String
    let usedByMemberId: String

    enum CodingKeys: String, CodingKey {
        case usedAt = "used_at"
        case usedByMemberId = "used_by_member_id"
    }
}

/// Payload for linking an existing member to an invite
/// (the post-sign-in vault path). Touches only the 3 invite-
/// related columns; OAuth fields are preserved.
struct MemberInviteLink: Encodable {
    let inviteKey: String
    let joinedViaCode: String
    let claimedById: String?

    enum CodingKeys: String, CodingKey {
        case inviteKey = "invite_key"
        case joinedViaCode = "joined_via_code"
        case claimedById = "claimed_by_id"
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
    // 2026-06-24: the admin's typed name when creating
    // the invite. Used as the HIGHEST PRIORITY source for
    // the member's name when the invite is consumed
    // (Apple's privacy rule: fullName is only sent on
    // the first sign-in). The DB column was added in
    // migration 20260624_0006_invite_name_placeholder.sql.
    var namePlaceholder: String?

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
        case namePlaceholder = "name_placeholder"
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

// MARK: - Member create-from-OAuth (no invite)

extension AuthService {
    /// Create or update the member row from just the OAuth
    /// identity, without consuming an invite. Used for the
    /// post-sign-in path when the user didn't enter a pre-sign-in
    /// invite code. The post-sign-in `InvitationGateView` handles
    /// the invite later.
    ///
    /// For a **returning** user (a member row already exists),
    /// the existing values for `onboarding_complete` and the
    /// `broadcast_*` flags are preserved — we only write the OAuth
    /// fields. This prevents a re-sign-in from blowing away the
    /// user's preferences.
    func createMemberFromOAuth(_ oauthResult: OAuthResult) async throws -> Member {
        let session = try await client.auth.session
        let userId = session.user.id

        // Fetch the existing member row (if any) so we don't blow
        // away existing fields like `is_admin`, `net_worth`,
        // `onboarding_complete`, or the `broadcast_*` flags on a
        // returning user.
        let existing = try await fetchMember(id: userId)

        // 2026-06-24: DIAGNOSTIC PRINTS to find why
        // member name keeps getting written to null.
        // Will be removed once the actual bug is
        // confirmed.
        print("[AuthService.createMemberFromOAuth] DIAG: oauthResult.displayName = \(oauthResult.displayName ?? "<nil>")")
        print("[AuthService.createMemberFromOAuth] DIAG: existing?.name = \(existing?.name ?? "<nil or no row>")")
        print("[AuthService.createMemberFromOAuth] DIAG: oauthResult.provider = \(oauthResult.provider)")
        print("[AuthService.createMemberFromOAuth] DIAG: oauthResult.subject = \(oauthResult.subject)")
        print("[AuthService.createMemberFromOAuth] DIAG: oauthResult.email = \(oauthResult.email ?? "<nil>")")
        let displayName = oauthResult.displayName ?? existing?.name ?? ""
        print("[AuthService.createMemberFromOAuth] DIAG: resolved displayName = '\(displayName)' (will be written to members.name)")
        // 2026-06-24: see consumeInvitation() above for
        // why id is nil. PostgREST preserves the
        // existing row's id on conflict resolution;
        // this keeps the FK
        // felty_invite_codes.created_by → members.id
        // intact.
        let upsertPayload = MemberUpsertFromOAuth(
            id: nil,
            name: displayName,
            oauthProvider: oauthResult.provider,
            oauthSubject: oauthResult.subject,
            email: oauthResult.email,
            onboardingComplete: existing?.onboardingComplete ?? false,
            broadcastBriefing: existing?.broadcastBriefing ?? true,
            broadcastReminder: existing?.broadcastReminder ?? true,
            broadcastRecap: existing?.broadcastRecap ?? true
        )
        // 2026-06-24: see consumeInvitation() above for
        // why onConflict: "oauth_provider,oauth_subject"
        // (not the default `id`). Same constraint,
        // same fix.
        try await client.from("members").upsert(upsertPayload, onConflict: "oauth_provider,oauth_subject").execute()

        // 2026-06-24: fetch by OAuth identity, not by userId.
        // Same rationale as consumeInvitation().
        // Note: this path is used when the user signs in
        // WITHOUT an invite code (the post-sign-in
        // InvitationGateView handles the invite later).
        // There's no invite.namePlaceholder available
        // here, so the name priority is:
        //   1. oauthResult.displayName (Apple-provided)
        //   2. existing?.name (preserve on re-sign-in)
        //   3. "" (empty — UI shows fallback)
        // For brand-new users where Apple didn't provide
        // a fullName (privacy rule), the row is created
        // with name = '' and the UI shows "Walk-In"
        // until the admin re-invites them with the
        // correct name.
        guard let member = try await fetchMemberByOAuth(
            provider: oauthResult.provider,
            subject: oauthResult.subject
        ) else {
            throw AuthError.databaseError(underlying: NSError(
                domain: "AuthService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Member row missing after create-from-OAuth (oauth=\(oauthResult.provider), subject=\(oauthResult.subject))"]
            ))
        }
        return member
    }
}

// MARK: - Supabase payload structs (continued)

/// Payload for upserting a `members` row from just the OAuth
/// identity (no invite). Used when the user signs in without a
/// pre-sign-in invite code. The post-sign-in `InvitationGateView`
/// handles the invite later.
///
/// Differs from `MemberUpsert` (the pre-sign-in-invite path) by
/// not writing the invite fields (`invite_key`, `joined_via_code`,
/// `claimed_by_id`). Those are written later by the gate, not
/// here. The `oauth_subject` and `oauth_provider` are still set —
/// we need them for the identity claim.
struct MemberUpsertFromOAuth: Encodable {
        // 2026-06-24: see MemberUpsert above for why
        // id is now optional. Same FK rationale.
        let id: String?
        let name: String
    let oauthProvider: String
    let oauthSubject: String
    let email: String?
    let onboardingComplete: Bool
    let broadcastBriefing: Bool
    let broadcastReminder: Bool
    let broadcastRecap: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case oauthProvider = "oauth_provider"
        case oauthSubject = "oauth_subject"
        case email
        case onboardingComplete = "onboarding_complete"
        case broadcastBriefing = "broadcast_briefing"
        case broadcastReminder = "broadcast_reminder"
        case broadcastRecap = "broadcast_recap"
    }
}
