import Foundation

/// A Felt Faction session (a games night). Tracks attendance,
/// working hand, settlement, and chip set.
struct Session: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let date: Date
    let theme: String?
    let location: String?
    let seasonId: UUID
    let chipSetId: UUID?
    let startedAt: Date?
    let endedAt: Date?
    let status: Status

    enum Status: String, Codable {
        case planned
        case active
        case settling
        case completed
    }

    enum CodingKeys: String, CodingKey {
        case id
        case date
        case theme
        case location
        case seasonId = "season_id"
        case chipSetId = "chip_set_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case status
    }
}
