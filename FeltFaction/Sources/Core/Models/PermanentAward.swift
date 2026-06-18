import Foundation

/// A season-end "permanent" badge. The user's v10
/// design: "the whale of season 1 (2026)" — the
/// display format for awarded badges after the season
/// ends. The `year` is the calendar year of the
/// season end (from season_awards.awarded_at).
///
/// Mirrors the existing `SeasonAward` model (which
/// has a row per (season_id, award_type)) but
/// flattens the season + member names into the struct
/// so the view doesn't have to do the join.
struct PermanentAward: Identifiable, Equatable, Hashable {
    let id: UUID
    let seasonNumber: Int
    let seasonName: String?
    let year: Int
    let awardType: SeasonAward.AwardType
    let memberId: UUID
    let memberName: String
    let awardedAt: Date

    /// Display format: "Whale of Season 1 (2026)"
    /// (matches the user's design verbatim).
    var displayTitle: String {
        let awardName: String
        switch awardType {
        case .whale: awardName = "Whale"
        case .phoenix: awardName = "Phoenix"
        case .veteran: awardName = "Veteran"
        case .drowning: awardName = "Drowning"
        }
        let seasonLabel = seasonName ?? "Season \(seasonNumber)"
        return "\(awardName) of \(seasonLabel) (\(year))"
    }

    /// The award's icon (SF Symbol) for the row.
    var icon: String {
        switch awardType {
        case .whale: return "circle.hexagongrid.fill"
        case .phoenix: return "flame.fill"
        case .veteran: return "shield.fill"
        case .drowning: return "arrow.down.right.circle.fill"
        }
    }
}
