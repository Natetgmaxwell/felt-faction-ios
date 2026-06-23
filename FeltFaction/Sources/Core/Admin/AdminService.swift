import Foundation
import Supabase

/// The admin service. Admin-only operations on the Felt Faction
/// backend. The iOS admin surface uses this to:
/// - Generate invite codes (felty_invite_codes)
/// - Manage season config (seasons)
/// - Manage chip denominations (chip_denominations)
/// - Read the live settlement board (stack_submissions)
/// - Force-settle / dispute-resolve on behalf of Connor
///
/// **RLS note:** most admin operations bypass RLS via the service
/// role key, which lives only in Edge Functions and admin scripts.
/// The iOS app's anon key can only read; writes go through
/// service-role Edge Functions (deferred to Phase 1.5).
struct AdminService {
    let client: SupabaseClient

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
    }

    // MARK: - Invite generation

    /// Generate a new invite code and insert it into
    /// `felty_invite_codes`. The code is human-shareable; the
    /// iOS app wraps it in a Universal Link before opening
    /// the share sheet.
    func generateInvite(
        createdBy: UUID,
        namePlaceholder: String? = nil,
        tier: String? = nil,
        expiresAt: Date? = nil
    ) async throws -> Invite {
        let code = Self.generateCode()
        let now = ISO8601DateFormatter().string(from: Date())

        // 2026-06-24: include the admin's typed name
        // (namePlaceholder) in the INSERT payload.
        // Previously the parameter was accepted by
        // generateInvite but silently DROPPED at this
        // point — the AdminInviteViewModel's
        // memberName field was never persisted to
        // the DB. Migration
        // 20260624_0006_invite_name_placeholder.sql
        // adds the column; this is the iOS-side
        // counterpart.
        let payload = InviteInsert(
            code: code,
            createdBy: createdBy.uuidString,
            createdAt: now,
            expiresAt: expiresAt.map { ISO8601DateFormatter().string(from: $0) },
            namePlaceholder: namePlaceholder
        )

        try await client
            .from("felty_invite_codes")
            .insert(payload)
            .execute()

        // Fetch the inserted row so we can return the full Invite
        // (with id, createdAt, etc.)
        let invites: [Invite] = try await client
            .from("felty_invite_codes")
            .select()
            .eq("code", value: code)
            .limit(1)
            .execute()
            .value
        guard let invite = invites.first else {
            throw AdminError.databaseError(underlying: NSError(
                domain: "AdminService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Insert succeeded but row not found"]
            ))
        }
        return invite
    }

    /// Generate a human-shareable, URL-safe random code.
    /// Format: 8 characters, uppercase + digits, ambiguous chars
    /// excluded (0/O, 1/I/L).
    static func generateCode(length: Int = 8) -> String {
        let charset = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")  // no 0/1/I/L/O
        var result = ""
        for _ in 0..<length {
            let randomIndex = Int.random(in: 0..<charset.count)
            result.append(charset[randomIndex])
        }
        return result
    }

    // MARK: - Season management (read-only in v1; writes via Edge Function)

    /// List all seasons.
    func listSeasons() async throws -> [Season] {
        let seasons: [Season] = try await client
            .from("seasons")
            .select()
            .order("start_at", ascending: false)
            .execute()
            .value
        return seasons
    }

    // MARK: - Chip denominations (read-only in v1; writes via Edge Function)

    /// List all active chip denominations.
    func listChipDenominations() async throws -> [ChipDenomination] {
        let chips: [ChipDenomination] = try await client
            .from("chip_denominations")
            .select()
            .eq("is_active", value: true)
            .order("sort_order", ascending: true)
            .execute()
            .value
        return chips
    }

    // MARK: - Live settlement board (read for v1)

    /// List all stack submissions for a session (for Connor's
    /// live settlement board).
    func listStackSubmissions(for eventId: UUID) async throws -> [StackSubmission] {
        let submissions: [StackSubmission] = try await client
            .from("stack_submissions")
            .select()
            .eq("event_id", value: eventId.uuidString)
            .order("created_at", ascending: true)
            .execute()
            .value
        return submissions
    }

    /// List all stack submissions for the active session.
    func listActiveSessionSubmissions() async throws -> [StackSubmission] {
        let submissions: [StackSubmission] = try await client
            .from("stack_submissions")
            .select()
            .is("event_id", value: nil)  // legacy: submissions with no event
            .order("created_at", ascending: true)
            .execute()
            .value
        return submissions
    }

    // MARK: - Members (read)

    /// List all members.
    func listMembers() async throws -> [Member] {
        let members: [Member] = try await client
            .from("members")
            .select()
            .order("name", ascending: true)
            .execute()
            .value
        return members
    }
}

// MARK: - Admin errors

enum AdminError: Error, LocalizedError {
    case databaseError(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .databaseError(let underlying):
            return "Admin operation failed: \(underlying.localizedDescription)"
        }
    }
}

// MARK: - Supabase payload structs

/// Payload for inserting a new `felty_invite_codes` row.
struct InviteInsert: Encodable {
    let code: String
    let createdBy: String
    let createdAt: String
    let expiresAt: String?
    // 2026-06-24: the admin's typed name when
    // creating the invite. Consumed as the
    // member's name (highest priority) when
    // the invite is used. Matches the DB column
    // added in migration
    // 20260624_0006_invite_name_placeholder.sql.
    let namePlaceholder: String?

    enum CodingKeys: String, CodingKey {
        case code
        case createdBy = "created_by"
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case namePlaceholder = "name_placeholder"
    }
}
