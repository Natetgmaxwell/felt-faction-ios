import Foundation

/// A Felt Faction member. Mirrors the `members` table in Supabase.
///
/// **Matches the actual production schema** (not the v1 plan's aspirational
/// version). The existing table has 24 columns including Telegram identity
/// and broadcast preferences. The v1 migration added `oauth_provider`,
/// `oauth_subject`, and `current_working_hand`.
struct Member: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var name: String
    var tier: Tier?
    var netWorth: Int?                    // bigint — persistent season CC balance
    var marketGains: Int?                 // bigint — Phase I (casino) earnings
    var socialDividends: Int?             // bigint — Phase II (social) earnings
    var attendanceProbability: Int?       // integer — 0-100, used for tiering
    var createdAt: Date?
    var attending: Bool?                  // currently at the active session
    var email: String?
    var avatarURL: String?
    var inviteKey: String?                // the v1 plan's invite key column
    var claimedById: UUID?                // the member who claimed this invite
    var isAdmin: Bool?                    // admin role (separate from tier)
    var phoneNumber: String?
    var telegramId: String?               // Telegram identity (Felty still uses this)
    var telegramUsername: String?
    var telegramLinkedAt: Date?
    var broadcastBriefing: Bool?          // receives the pre-session Briefing
    var broadcastReminder: Bool?          // receives session reminders
    var broadcastRecap: Bool?             // receives post-session recaps
    var onboardingComplete: Bool?
    var joinedViaCode: String?
    var membershipStatus: String?          // free-form status

    // Added by v1 migration 0001_init.sql
    var oauthProvider: String?            // 'apple' | 'google' (iOS auth)
    var oauthSubject: String?             // stable OAuth subject ID
    var currentWorkingHand: Int?          // per-session working chip stack

    enum Tier: String, Codable, CaseIterable {
        case vip = "vip"
        case highRoller = "high_roller"
        case walkIn = "walk_in"
    }

    /// Snake-case mapping for Supabase columns.
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case tier
        case netWorth = "net_worth"
        case marketGains = "market_gains"
        case socialDividends = "social_dividends"
        case attendanceProbability = "attendance_probability"
        case createdAt = "created_at"
        case attending
        case email
        case avatarURL = "avatar_url"
        case inviteKey = "invite_key"
        case claimedById = "claimed_by_id"
        case isAdmin = "is_admin"
        case phoneNumber = "phone_number"
        case telegramId = "telegram_id"
        case telegramUsername = "telegram_username"
        case telegramLinkedAt = "telegram_linked_at"
        case broadcastBriefing = "broadcast_briefing"
        case broadcastReminder = "broadcast_reminder"
        case broadcastRecap = "broadcast_recap"
        case onboardingComplete = "onboarding_complete"
        case joinedViaCode = "joined_via_code"
        case membershipStatus = "membership_status"
        case oauthProvider = "oauth_provider"
        case oauthSubject = "oauth_subject"
        case currentWorkingHand = "current_working_hand"
    }

    // MARK: - Computed helpers

    /// The v1 plan's "is this person an admin" check. Alias for
    /// `isAdmin` for clarity in the iOS admin UI.
    var isAdminMember: Bool { isAdmin == true }
}

/// Convenience: the role the iOS app shows in the nav. The v1 plan
/// had a separate `Role` enum but the actual schema uses `isAdmin`.
extension Member {
    enum Role {
        case admin
        case member

        init(member: Member) {
            self = (member.isAdmin == true) ? .admin : .member
        }
    }
}
