import Foundation

/// A Felt Faction session (a games night). Mirrors the `events` table
/// in Supabase. The actual schema has 11 columns — richer than the
/// v1 plan's aspirational version, with explicit phase tracking and
/// broadcast state.
struct Session: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let date: Date
    var theme: String?
    var location: String?
    var status: Status?
    var createdAt: Date?
    var broadcastStatus: String?
    var lastBroadcastAt: Date?
    var currentPhase: Phase?
    var phaseStartedAt: Date?
    var updatedAt: Date?

    enum Status: String, Codable {
        case planned
        case active
        case settling
        case completed
    }

    /// The two phases of a Felt Faction session. The web app and the
    /// existing Telegram flow treat these as discrete sub-states; the
    /// iOS app mirrors them. The `current_phase` column on `events`
    /// drives the UI.
    enum Phase: String, Codable, CaseIterable {
        case phase1Casino = "phase_1_casino"     // Blackjack, Roulette, Poker
        case phase2Social = "phase_2_social"     // CAH, Muffin Time
    }

    enum CodingKeys: String, CodingKey {
        case id
        case date
        case theme
        case location
        case status
        case createdAt = "created_at"
        case broadcastStatus = "broadcast_status"
        case lastBroadcastAt = "last_broadcast_at"
        case currentPhase = "current_phase"
        case phaseStartedAt = "phase_started_at"
        case updatedAt = "updated_at"
    }
}

/// A member's attendance for a session. Mirrors `event_attendance`.
struct EventAttendance: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let memberId: UUID
    let eventId: UUID
    var status: Status
    var confirmedAt: Date?
    var confirmedVia: String?
    var notes: String?
    var createdAt: Date?
    var updatedAt: Date?

    enum Status: String, Codable {
        case invited
        case confirmed
        case checkedIn = "checked_in"
        case noShow = "no_show"
        case withdrawn
        // 2026-06-18 v10 (TARS additional idea #1):
        // the waitlist. Members on the waitlist are
        // RSVP'd (they have a queue spot) but the cap
        // is full. The auto-promote trigger is a
        // follow-up — for v0, manual promotion (or a
        // future Postgres trigger) moves them to
        // 'confirmed' when a confirmed member cancels.
        // The string value matches the
        // event_attendance.status column.
        case waitlist
    }

    enum CodingKeys: String, CodingKey {
        case id
        case memberId = "member_id"
        case eventId = "event_id"
        case status
        case confirmedAt = "confirmed_at"
        case confirmedVia = "confirmed_via"
        case notes
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// A CC transaction. Mirrors `transactions`.
struct Transaction: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var memberId: UUID?
    let amount: Int
    var category: Category
    var description: String?
    var createdAt: Date?
    var eventId: UUID?
    var gameType: String?

    enum Category: String, Codable {
        case buyIn = "buy_in"
        case rebuy
        case settlement
        case loanDisbursement = "loan_disbursement"
        case loanRepayment = "loan_repayment"
        case interestDebit = "interest_debit"
        case noShowTax = "no_show_tax"
    }

    enum CodingKeys: String, CodingKey {
        case id
        case memberId = "member_id"
        case amount
        case category
        case description
        case createdAt = "created_at"
        case eventId = "event_id"
        case gameType = "game_type"
    }
}
