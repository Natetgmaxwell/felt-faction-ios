import Foundation

/// A chip denomination. Mirrors the existing `chip_denominations`
/// table. Per-denomination rows, not per-set. A "chip set" is a
/// query view over this table (filter by `is_active`, sort by
/// `sort_order`).
struct ChipDenomination: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let colorName: String              // e.g., "white", "red", "green"
    let ccValue: Int                   // the CC value of this denomination
    let hexColor: String               // e.g., "#FFFFFF" for UI rendering
    let sortOrder: Int
    var isActive: Bool
    var createdAt: Date?
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case colorName = "color_name"
        case ccValue = "cc_value"
        case hexColor = "hex_color"
        case sortOrder = "sort_order"
        case isActive = "is_active"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// A chip stack submission for vision-based P&L computation. Mirrors
/// the existing `stack_submissions` table. The vision system is
/// already built in production: members submit a photo of their chip
/// stack via Telegram (the `telegram_file_id` field), the server
/// detects the chips (stored as `detected_chips` JSONB), and computes
/// the calculated value with a confidence score.
///
/// The iOS app is the new surface for this — members will submit
/// their chip photo from the iOS app instead of Telegram, and the
/// existing `stack_submissions` table will be the destination.
struct StackSubmission: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    let memberId: UUID
    var eventId: UUID?
    var telegramFileId: String?        // legacy Telegram upload; iOS uploads use imageURL
    var imageURL: String?              // Supabase Storage URL of the chip photo
    var detectedChips: [String: Int]?  // e.g., {"white": 12, "red": 5, "green": 3}
    var calculatedValue: Int?
    var confidenceScore: Double?
    var status: Status
    var adminNotes: String?
    var createdAt: Date?
    var processedAt: Date?

    enum Status: String, Codable {
        case pending
        case processed
        case disputed
        case overridden
    }

    enum CodingKeys: String, CodingKey {
        case id
        case memberId = "member_id"
        case eventId = "event_id"
        case telegramFileId = "telegram_file_id"
        case imageURL = "image_url"
        case detectedChips = "detected_chips"
        case calculatedValue = "calculated_value"
        case confidenceScore = "confidence_score"
        case status
        case adminNotes = "admin_notes"
        case createdAt = "created_at"
        case processedAt = "processed_at"
    }
}
