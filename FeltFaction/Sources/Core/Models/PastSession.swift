import Foundation

/// A row in the Archive tab. Mirrors the relevant fields of
/// the `events` table for past sessions (status = 'settled' or
/// 'closed'). Defined in `Core/Models/` so views can decode
/// it without depending on AppState's private structs.
///
/// **v10 refactor (2026-06-18):** new type, added as part
/// of the Session → Archive rename. Kept deliberately small
/// (5 fields) so the ArchiveView doesn't have to decode the
/// full `events` schema. The full session detail (working
/// hand, phase, broadcasts) lands when the per-session
/// detail view is added in a follow-up v10 commit.
struct PastSession: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let theme: String?
    let location: String?
    let status: String?
}
