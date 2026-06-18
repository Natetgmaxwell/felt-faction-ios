import Foundation

/// 2026-06-18 v11: the current working hand for a
/// member in an active session. Per the user's
/// design: "the working hand of the player (how much
/// they've cashed out and the chips they are actually
/// playing with on the table)."
///
/// The working hand is computed by
/// `AppState.loadCurrentHand(eventId:memberId:)`
/// from the `transactions` table for the given
/// (eventId, memberId) pair. The three numbers:
/// - \`workingHand\`: the chips currently on the
///   table (buyInTotal - cashOutTotal, clamped
///   to 0 to avoid negative displays)
/// - \`buyInTotal\`: the sum of all buy-in and rebuy
///   transactions for this event
/// - \`cashOutTotal\`: the sum of all settlement
///   transactions for this event
///
/// v0 fallback: \`AppState.loadCurrentHand\` returns
/// a `CurrentHand(0, 0, 0)` on error (graceful
/// degradation; the briefing shows "0 CC" for the
/// working hand, "0 CC" for the buy-in, "0 CC" for
/// the cash-out — at least no error popup).
struct CurrentHand: Equatable, Hashable {
    let workingHand: Int
    let buyInTotal: Int
    let cashOutTotal: Int
}
