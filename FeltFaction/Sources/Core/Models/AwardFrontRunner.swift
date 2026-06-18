import Foundation

/// The current front-runner for an award. Used in
/// the StandingView's "Current front-runners" section.
/// The user said "display on the standing the current
/// front-runners for the badges like whale, phoenix
/// etc—and update these as the badges shift hands."
///
/// Per the v10 design (2026-06-18), the front-runner
/// updates reactively as the underlying metric shifts
/// (e.g., the Whale changes when a member's net worth
/// overtakes the current leader). The v0 implementation
/// recomputes on every load() (which fires on view
/// appear and on pull-to-refresh); a future v10 follow-up
/// could add a real-time subscription (Supabase
/// Realtime / postgres_changes) to push updates without
/// a manual refresh.
///
/// The `id` is a composite of the award type + member
/// id so SwiftUI's ForEach can identify the row without
/// needing a UUID (the v1 plan's season_awards table
/// uses UUID, but the front-runner is computed, not
/// persisted, so we synthesize an id).
struct AwardFrontRunner: Identifiable, Equatable, Hashable {
    let id: String
    let awardType: SeasonAward.AwardType
    let memberId: UUID
    let memberName: String
    /// The metric value (net worth in CC, sessions
    /// attended count, etc.). The `contextLabel`
    /// describes what the value means.
    let value: Double
    let contextLabel: String

    init(
        awardType: SeasonAward.AwardType,
        memberId: UUID,
        memberName: String,
        value: Double,
        contextLabel: String
    ) {
        self.id = "\(awardType.rawValue)-\(memberId.uuidString)"
        self.awardType = awardType
        self.memberId = memberId
        self.memberName = memberName
        self.value = value
        self.contextLabel = contextLabel
    }
}
