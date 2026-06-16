import Foundation

/// A Felt Faction member. Mirrors the `members` table in Supabase.
struct Member: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let name: String
    let tier: Tier
    var role: AppState.Role
    var netWorth: Int          // the persistent season CC balance
    var workingHand: Int       // the active chip stack at the table
    var avatarURL: URL?
    var oauthProvider: String?
    var oauthSubject: String?

    enum Tier: String, Codable {
        case vip
        case highRoller = "high_roller"
        case walkIn = "walk_in"
    }

    /// Snake-case mapping for Supabase columns.
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case tier
        case role
        case netWorth = "net_worth"
        case workingHand = "working_hand"
        case avatarURL = "avatar_url"
        case oauthProvider = "oauth_provider"
        case oauthSubject = "oauth_subject"
    }
}
