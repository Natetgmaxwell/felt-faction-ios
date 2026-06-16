import Foundation

/// A Felt Faction season. Configurable length; sets the unit of
/// accountability for awards and persistent CC.
struct Season: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let number: Int
    let startAt: Date
    let endAt: Date
    let lengthDays: Int
    let startingChipAllocation: Int
    let bankInterestRate: Double
    let noShowTax: Int
    let status: Status

    enum Status: String, Codable {
        case pending
        case active
        case closed
    }

    enum CodingKeys: String, CodingKey {
        case id
        case number
        case startAt = "start_at"
        case endAt = "end_at"
        case lengthDays = "length_days"
        case startingChipAllocation = "starting_chip_allocation"
        case bankInterestRate = "bank_interest_rate"
        case noShowTax = "no_show_tax"
        case status
    }
}
