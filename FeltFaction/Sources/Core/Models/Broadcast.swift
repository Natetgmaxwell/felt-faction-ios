import Foundation

/// A Briefing broadcast. Mirrors the existing `broadcasts` table.
/// The Briefing is the pre-session intel drop — 48h before a session,
/// members get a curated message with the theme, who's coming,
/// directives, prompts. The v1 plan called this "The Briefing."
struct Broadcast: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var eventId: UUID?
    let type: String                   // e.g., 'briefing', 'reminder', 'recap'
    var templateKey: String?           // FK to broadcast_templates
    let scheduledFor: Date
    var sentAt: Date?
    var status: String                 // 'pending' | 'sent' | 'failed'
    var recipientFilter: [String: AnyJSON]?
    var createdAt: Date?
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case eventId = "event_id"
        case type
        case templateKey = "template_key"
        case scheduledFor = "scheduled_for"
        case sentAt = "sent_at"
        case status
        case recipientFilter = "recipient_filter"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// A session recap (the "Vault"). Mirrors the existing
/// `session_recaps` table. Auto-generated at session end. The
/// richest snapshot of a single night: top earner, biggest loss,
/// total CC exchanged, highlights.
struct SessionRecap: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var eventId: UUID?
    let date: Date
    var theme: String?
    var location: String?
    var attendeeIds: [UUID]?
    var attendeeNames: [String]?
    var attendeeCount: Int?
    var totalCCExchanged: Int?
    var topEarnerId: UUID?
    var topEarnerName: String?
    var topEarnerDelta: Int?
    var biggestLossId: UUID?
    var biggestLossName: String?
    var biggestLossDelta: Int?
    var highlights: [String: AnyJSON]?
    var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case eventId = "event_id"
        case date
        case theme
        case location
        case attendeeIds = "attendee_ids"
        case attendeeNames = "attendee_names"
        case attendeeCount = "attendee_count"
        case totalCCExchanged = "total_cc_exchanged"
        case topEarnerId = "top_earner_id"
        case topEarnerName = "top_earner_name"
        case topEarnerDelta = "top_earner_delta"
        case biggestLossId = "biggest_loss_id"
        case biggestLossName = "biggest_loss_name"
        case biggestLossDelta = "biggest_loss_delta"
        case highlights
        case createdAt = "created_at"
    }
}
