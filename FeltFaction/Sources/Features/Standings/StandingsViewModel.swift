import Foundation
import Observation
import Supabase

/// The view model for the Standings view. Loads the current
/// member's stats, the active season's leaderboard, and the
/// recent session history. This is the main member-facing
/// "how am I doing" screen.
@Observable
final class StandingsViewModel {
    // MARK: - Loaded data

    /// The current member (loaded by the parent view, e.g. AppState).
    var currentMember: Member?

    /// The active season.
    var activeSeason: Season?

    /// The season leaderboard — all members sorted by net worth
    /// (descending). The current member's row is highlighted.
    var leaderboard: [Member] = []

    /// The current member's rank in the leaderboard (1-indexed).
    var currentMemberRank: Int?

    /// The recent session history (last 5 sessions, with the
    /// current member's attendance + P&L for each).
    var recentSessions: [SessionWithPnL] = []

    // 2026-06-18 v10: the current front-runner for each
    // of the four awards (Whale, Phoenix, Veteran,
    // Drowning). The dictionary is keyed by award type;
    // the value is optional (an award with no eligible
    // member has nil). The StandingView's "Current
    // front-runners" section reads this.
    var awardFrontRunners: [SeasonAward.AwardType: AwardFrontRunner?] = [:]

    // 2026-06-18 v12: the PROJECTED winner for each award.
    // Computed by extrapolating from current rates over
    // the season's remaining days. The user's design:
    // "the projected winner for the various badges in
    // the standing tab—this is more of a 'who's the
    // frontrunner for the badges at this point in
    // time' and the members should see the badges
    // shift hands throughout the season hopefully."
    //
    // For v0, the projection logic is conservative:
    // extrapolate linearly from the current rate (e.g.,
    // for Whale: current netWorth / days_into_season
    // → project to season end). When the current and
    // projected leaders are the same member, no shift
    // caption is shown (the row only displays the
    // current leader). When they differ, the row
    // shows the projected leader with a "was: X"
    // caption + a spring-bounce micro-interaction
    // (the "badge shift hands" feel).
    //
    // v0.1 follow-ups: use a more sophisticated
    // projection (e.g., median rate over the last 5
    // sessions, weighted by session-level buy-in
    // volatility), add a confidence interval, etc.
    var projectedWinners: [SeasonAward.AwardType: AwardFrontRunner?] = [:] / 100

    // 2026-06-18 v10: the season-end "permanent" awards
    // (the hall of fame). The user's design: "the whale
    // of season 1 (2026)". Loaded from the
    // season_awards table at season close.
    var awardHistory: [PermanentAward] = []

    // MARK: - UI state

    var isLoading: Bool = false
    var lastError: String?

    // MARK: - Dependencies

    private let supabase: SupabaseClient
    private let adminService: AdminService
    private let appState: AppState?

    init(
        currentMember: Member? = nil,
        supabase: SupabaseClient = AppSupabase.client,
        appState: AppState? = nil
    ) {
        self.currentMember = currentMember
        self.supabase = supabase
        self.adminService = AdminService(client: supabase)
        self.appState = appState
    }

    // MARK: - Loading

    /// Load all standings data. Called on view appear and on pull-to-refresh.
    func load() async {
        guard let member = currentMember else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            // 1. Load the active season
            let seasons = try await adminService.listSeasons()
            self.activeSeason = seasons.first { $0.status == .active }

            // 2. Load all members (for the leaderboard)
            let allMembers = try await adminService.listMembers()
            self.leaderboard = allMembers.sorted { (a, b) in
                (a.netWorth ?? 0) > (b.netWorth ?? 0)
            }
            self.currentMemberRank = self.leaderboard.firstIndex { $0.id == member.id }
                .map { $0 + 1 }

            // 3. Load the current member's attendance + P&L for recent sessions
            self.recentSessions = try await loadRecentSessions(for: member.id)

            // 4. (v10) Load the current front-runner for each award
            if let seasonId = self.activeSeason?.id,
               let appState = self.appState {
                self.awardFrontRunners = await appState.loadAwardFrontRunners(seasonId: seasonId)
            }

            // 5. (v10) Load the season-end permanent badges
            if let appState = self.appState {
                self.awardHistory = await appState.loadAwardHistory()
            }
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    /// Load the last 5 sessions the member attended, with their
    /// P&L for each. P&L is computed from the `transactions` table
    /// (sum of all categories for the session, where 'settlement'
    /// is the net).
    private func loadRecentSessions(for memberId: UUID) async throws -> [SessionWithPnL] {
        // Fetch the recent events
        struct EventLite: Codable {
            let id: UUID
            let date: Date
            let theme: String?
        }
        let events: [EventLite] = try await supabase
            .from("events")
            .select("id, date, theme")
            .order("date", ascending: false)
            .limit(5)
            .execute()
            .value

        // For each event, fetch the transactions for the member
        var result: [SessionWithPnL] = []
        for event in events {
            let transactions: [Transaction] = try await supabase
                .from("transactions")
                .select()
                .eq("member_id", value: memberId.uuidString)
                .eq("event_id", value: event.id.uuidString)
                .execute()
                .value

            let pnl = transactions
                .filter { $0.category == .settlement }
                .reduce(0) { $0 + $1.amount }
            let buyIn = transactions
                .filter { $0.category == .buyIn || $0.category == .rebuy }
                .reduce(0) { $0 + abs($1.amount) }
            let loansTaken = transactions
                .filter { $0.category == .loanDisbursement }
                .reduce(0) { $0 + abs($1.amount) }
            let loansRepaid = transactions
                .filter { $0.category == .loanRepayment || $0.category == .interestDebit }
                .reduce(0) { $0 + abs($1.amount) }

            result.append(SessionWithPnL(
                id: event.id,
                date: event.date,
                theme: event.theme,
                pnl: pnl,
                buyIn: buyIn,
                loansTaken: loansTaken,
                loansRepaid: loansRepaid
            ))
        }
        return result
    }
}

/// A session with the member's P&L computed from transactions.
struct SessionWithPnL: Identifiable, Equatable, Hashable {
    let id: UUID
    let date: Date
    let theme: String?
    let pnl: Int                    // net from settlement transactions
    let buyIn: Int                  // total buy-in + rebuy
    let loansTaken: Int
    let loansRepaid: Int
}
