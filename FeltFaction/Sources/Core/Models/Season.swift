import Foundation

/// A Felt Faction season. Mirrors the new `seasons` table created
/// by the v1 migration. The 3-month (configurable) unit of
/// accountability — net_worth, the Bank, season awards all
/// roll up by season.
struct Season: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let number: Int                    // unique per season, 1-indexed
    var name: String?
    let startAt: Date
    let endAt: Date
    let lengthDays: Int               // configurable via admin settings
    let startingChipAllocation: Int   // X chips per member at season start
    var status: Status
    var bankInterestRate: Double      // steep, "real casino" feel (e.g. 0.15)
    var noShowTax: Int                // 200 CC default (per existing House Rule #3)
    // 2026-06-18 v10: per-session member cap, persisted
    // (the user ran the SQL migration for this). Optional
    // for backward compatibility with seasons that
    // existed before the column was added — the iOS
    // code falls back to 12 in that case. The Setting
    // tab's Stepper writes through updateMemberCap().
    let memberCap: Int?
    var createdAt: Date?
    var updatedAt: Date?

    enum Status: String, Codable {
        case pending
        case active
        case closed
    }

    enum CodingKeys: String, CodingKey {
        case id
        case number
        case name
        case startAt = "start_at"
        case endAt = "end_at"
        case lengthDays = "length_days"
        case startingChipAllocation = "starting_chip_allocation"
        case status
        case bankInterestRate = "bank_interest_rate"
        case noShowTax = "no_show_tax"
        case memberCap = "member_cap"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    /// The resolved member cap (the persisted value if
    /// present, otherwise the v1 plan's 12-person hard
    /// cap). Used by the BriefingView's seat visual.
    var resolvedMemberCap: Int { memberCap ?? 12 }

    // MARK: - Computed helpers

    /// Is the season currently running?
    var isActive: Bool { status == .active }

    /// Days remaining in the season (or 0 if ended).
    var daysRemaining: Int {
        let now = Date()
        guard endAt > now else { return 0 }
        let interval = endAt.timeIntervalSince(now)
        return max(0, Int(interval / 86_400))
    }
}

/// A bank loan. Mirrors the new `loans` table. The Bank extends
/// credit to a member whose working hand hits zero; the loan has
/// a principal, an interest rate, and is repaid from future
/// winnings. **Full repayment with interest = the Phoenix badge.**
struct Loan: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let memberId: UUID
    let eventId: UUID
    let seasonId: UUID
    let principal: Int
    let interestRate: Double
    var accruedInterest: Int          // running interest tally
    var amountRepaid: Int              // amount paid back so far
    var outstandingBalance: Int?     // generated column: principal + interest - repaid
    var isPaidOff: Bool
    let takenAt: Date
    var paidOffAt: Date?
    var createdAt: Date?
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case memberId = "member_id"
        case eventId = "event_id"
        case seasonId = "season_id"
        case principal
        case interestRate = "interest_rate"
        case accruedInterest = "accrued_interest"
        case amountRepaid = "amount_repaid"
        case outstandingBalance = "outstanding_balance"
        case isPaidOff = "is_paid_off"
        case takenAt = "taken_at"
        case paidOffAt = "paid_off_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    // MARK: - Computed helpers (v1 — derived locally until the
    // generated column is reliably populated)

    /// Outstanding balance, computed locally as a fallback if the
    /// generated column is missing. Server is the source of truth.
    var computedOutstandingBalance: Int {
        principal + accruedInterest - amountRepaid
    }

    /// "$X left until Y breaks even" — the v5 brainstorm's live
    /// redemption-arc indicator. The "until breaks even" is the
    /// Phoenix arc: when this hits zero, the Phoenix badge unlocks.
    var amountUntilPhoenix: Int {
        computedOutstandingBalance
    }
}

/// A season-end award. Mirrors the new `season_awards` table. The
/// four season-end awards: Phoenix, Veteran, Whale, Drowning. One
/// row per (season, award_type).
struct SeasonAward: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let seasonId: UUID
    let memberId: UUID
    let awardType: AwardType
    var value: Double?                 // the metric (paid-back amount, attendance %)
    var context: [String: AnyJSON]?    // additional context (e.g., loan details for Phoenix)
    let awardedAt: Date

    enum AwardType: String, Codable, CaseIterable {
        /// Paid back a bank loan with interest. The redemption arc.
        case phoenix
        /// Most sessions attended this season.
        case veteran
        /// Highest season-end net worth.
        case whale
        /// Most debt at season end. Equal to phoenix as a narrative beat —
        /// some members aspire to drowning because the comeback is the
        /// most dramatic.
        case drowning
    }

    enum CodingKeys: String, CodingKey {
        case id
        case seasonId = "season_id"
        case memberId = "member_id"
        case awardType = "award_type"
        case value
        case context
        case awardedAt = "awarded_at"
    }
}

// MARK: - AnyJSON (minimal type-erased JSON for `context`)

/// A type-erased JSON value, used for fields that come from
/// Supabase's `jsonb` columns. Codable for round-tripping.
enum AnyJSON: Codable, Equatable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([AnyJSON])
    case object([String: AnyJSON])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let v = try? container.decode(Bool.self) { self = .bool(v); return }
        if let v = try? container.decode(Int.self) { self = .int(v); return }
        if let v = try? container.decode(Double.self) { self = .double(v); return }
        if let v = try? container.decode(String.self) { self = .string(v); return }
        if let v = try? container.decode([AnyJSON].self) { self = .array(v); return }
        if let v = try? container.decode([String: AnyJSON].self) { self = .object(v); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "AnyJSON: unsupported value")
    }
}
