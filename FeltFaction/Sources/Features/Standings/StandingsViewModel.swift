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
    // the value is an ARRAY of front-runners (option D
    // — split the badge on ties). The StandingView's
    // "Current front-runners" section reads this and
    // renders one row per tied member ("co-leader"
    // caption if 2+). Per the user's design refinement
    // (2026-06-21): "what happens if there is a tie?"
    // → "split the badge, both shown as co-leaders."
    var awardFrontRunners: [SeasonAward.AwardType: [AwardFrontRunner]] = [:]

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
    var projectedWinners: [SeasonAward.AwardType: AwardFrontRunner?] = [:]  // 2026-06-18 v13: removed stray "/ 100" artifact

    // 2026-06-18 v10: the season-end "permanent" awards
    // (the hall of fame). The user's design: "the whale
    // of season 1 (2026)". Loaded from the
    // season_awards table at season close.
    var awardHistory: [PermanentAward] = []

    // MARK: - UI state
    // P2 Beat 6 (MICRO_INTERACTIONS.md): the current
    // member's active loan (if any). Surfaced on the
    // Standings screen via `PhoenixDistanceRing` — the
    // "X until Phoenix" retention hook the plan calls
    // out. nil when the member has no open loan.
    var activeLoan: Loan?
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
    ///
    /// 2026-06-21 v13: relaxed the `guard let member = currentMember`
    /// early-return. The ViewModel's `currentMember` is captured at
    /// init time as `let` (line 86, immutable). If the AppState's
    /// currentMember wasn't set when the ViewModel was constructed
    /// (the typical case — AppState's auth is async, the Standings
    /// tab can be the default tab and mount before auth completes),
    /// `currentMember` is permanently nil. The original guard made
    /// `load()` a no-op in that case, leaving `awardFrontRunners`
    /// empty and the badges section hidden.
    ///
    /// The fix: `load()` always loads what it can. activeSeason,
    /// leaderboard, awards, awardHistory, and projectedWinners
    /// don't need currentMember. Only rank and recent sessions
    /// do, and those are skipped when member is nil.
    func load() async {
        let member = self.currentMember  // may be nil; that's OK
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
            // 2026-06-21 v13: rank only resolves if currentMember
            // was set at init time. With the relaxed guard, this
            // is conditional.
            if let member = member {
                self.currentMemberRank = self.leaderboard.firstIndex { $0.id == member.id }
                    .map { $0 + 1 }
            }

            // 3. Load the current member's attendance + P&L for recent sessions
            // 2026-06-21 v13: also conditional on currentMember.
            if let member = member {
                self.recentSessions = try await loadRecentSessions(for: member.id)
            }

            // 4. (v10) Load the current front-runner for each award
            // 2026-06-21 v13: diagnostic print to confirm
            // the load runs and what the dictionary looks
            // like at exit. After 3 fix attempts that
            // didn't change the UI, the right move is to
            // measure, not guess again.
            print("[diag] StandingsViewModel.load() reached award load (activeSeason=\(self.activeSeason?.id.uuidString ?? "nil"), currentMember=\(self.currentMember?.id.uuidString ?? "nil"))")
            if let seasonId = self.activeSeason?.id,
               let appState = self.appState {
                self.awardFrontRunners = await appState.loadAwardFrontRunners(seasonId: seasonId)
                // 2026-06-21 v13: option D — the value is now
                // an array. "Awards with runners" counts how
                // many awards have at least one runner.
                let awardsWithRunners = self.awardFrontRunners.values.filter { !$0.isEmpty }.count
                let totalRunners = self.awardFrontRunners.values.reduce(0) { $0 + $1.count }
                print("[diag] StandingsViewModel.load() — awardFrontRunners populated, awardsWithRunners=\(awardsWithRunners), totalRunners=\(totalRunners)")
            } else {
                print("[diag] StandingsViewModel.load() — SKIPPED award load (activeSeason=\(self.activeSeason?.id.uuidString ?? "nil"), appState=\(self.appState != nil ? "set" : "nil"))")
            }

            // 5. (v10) Load the season-end permanent badges
            if let appState = self.appState {
                self.awardHistory = await appState.loadAwardHistory()
            }

            // 6. (v12) Compute the projected winners for
            // each award. The UI is already in place
            // (the v12 fe632aa commit's
            // AwardFrontRunnerRow shows a "projected"
            // sub-row when the current and projected
            // leaders differ). The math is what was
            // missing — this section fills it in.
            //
            // For each award, compute the projected
            // leader from the same data sources
            // (members + transactions + attendance),
            // using linear extrapolation over the
            // season's remaining days. When the
            // projection equals the current leader, no
            // shift row appears (the v0.1 UX
            // optimization: don't show a row that
            // says "shift from X to X"). When the
            // projection is a different member, the
            // shift row appears with a spring-bounce
            // animation on the new leader's name
            // (the v12 micro-interaction).
            //
            // v13 follow-up (this commit): the
            // Phoenix + Veteran query logic moved to
            // AppState (loadLoanRepaymentTotals +
            // loadAttendanceCounts) so the view model
            // doesn't reach into authService (which
            // is private). The AppState methods own
            // the Supabase access; this method owns
            // the math + the presentation.
            //
            // Phoenix + Veteran fetches run in
            // parallel (async let) to keep total
            // latency low.
            if let appState = self.appState,
               let season = self.activeSeason {
                async let loanTotals = appState.loadLoanRepaymentTotals(seasonId: season.id)
                async let attendanceCounts = appState.loadAttendanceCounts(seasonId: season.id)

                let now = Date()
                let totalDays = max(1, Calendar.current.dateComponents([.day], from: season.startAt, to: season.endAt).day ?? 1)
                let daysIntoSeason = max(0, Calendar.current.dateComponents([.day], from: season.startAt, to: now).day ?? 0)
                let remainingDays = max(0, totalDays - daysIntoSeason)
                let dailyRateMultiplier = remainingDays > 0
                    ? Double(remainingDays) / Double(max(daysIntoSeason, 1))
                    : 0.0

                let phoenixProjected = projectPhoenix(
                    members: self.leaderboard,
                    loanTotals: await loanTotals,
                    dailyRateMultiplier: dailyRateMultiplier
                )
                let veteranProjected = projectVeteran(
                    members: self.leaderboard,
                    attendanceCounts: await attendanceCounts,
                    dailyRateMultiplier: dailyRateMultiplier
                )
                self.projectedWinners = computeProjectedWinners(
                    currentFrontRunners: self.awardFrontRunners,
                    season: season,
                    members: self.leaderboard,
                    phoenixProjected: phoenixProjected,
                    veteranProjected: veteranProjected
                )
            }

            // 7. (P2 Beat 6) Load the current member's active
            // loan (if any) for the PhoenixDistanceRing
            // display. Only meaningful when there's a
            // currentMember; nil when they have no open
            // loan. Errors are best-effort — a failed
            // load just means the ring doesn't render.
            if let member = member {
                self.activeLoan = await loadActiveLoan(memberId: member.id)
            }
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    // MARK: - Projection (v12)

    /// Compute the projected winner for each award by
    /// linear extrapolation from current rates over
    /// the season's remaining days. The user's design
    /// ("the projected winner for the various badges
    /// in the standing tab"): a "who's the frontrunner
    /// for the badges at this point in time" — the
    /// members should see the badges shift hands
    /// throughout the season.
    ///
    /// For v0, the projection logic is conservative:
    ///   - **Whale:** project current netWorth
    ///     linearly forward at the member's
    ///     season-to-date rate (netWorth /
    ///     daysIntoSeason). The highest projected
    ///     netWorth wins.
    ///   - **Phoenix:** project loan payoffs linearly
    ///     at the season-to-date rate (paidLoans /
    ///     daysIntoSeason). Highest projected wins.
    ///   - **Veteran:** project session attendance
    ///     linearly at the season-to-date rate
    ///     (sessionsAttended / daysIntoSeason).
    ///     Highest projected wins.
    ///   - **Drowning:** same as Whale but pick the
    ///     LOWEST projected netWorth (the "most
    ///     underwater at season end" estimate).
    ///
    /// Edge cases:
    ///   - Season hasn't started (daysIntoSeason = 0):
    ///     can't compute a rate. Fall back to the
    ///     current leader (no projection).
    ///   - Last day of season (remainingDays = 0):
    ///     projection = current value.
    ///   - Member has no transactions: rate = 0,
    ///     projection = current value.
    ///
    /// v0.1 follow-ups:
    ///   - Median rate over the last 5 sessions
    ///     (more robust than season-to-date mean)
    ///   - Add a confidence interval
    ///   - Filter out noise (e.g., a single huge
    ///     buy-in that distorts the rate)
    ///   - Account for the bank interest rate
    ///     (Season.bankInterestRate, currently
    ///     unused in the projection)
    /// 2026-06-21 v13: option D — `currentFrontRunners` is now
    /// an array per award (handles ties via the
    /// "first leader" convention for the projected fallback).
    /// The projected result stays single (AwardFrontRunner?)
    /// because projection is "the one who'll win at season
    /// end," which doesn't need tie handling — the linear
    /// extrapolation breaks ties by picking the max member.
    private func computeProjectedWinners(
        currentFrontRunners: [SeasonAward.AwardType: [AwardFrontRunner]],
        season: Season,
        members: [Member],
        phoenixProjected: AwardFrontRunner?,
        veteranProjected: AwardFrontRunner?
    ) -> [SeasonAward.AwardType: AwardFrontRunner?] {
        var result: [SeasonAward.AwardType: AwardFrontRunner?] = [:]

        let now = Date()
        let totalDays = max(1, Calendar.current.dateComponents([.day], from: season.startAt, to: season.endAt).day ?? 1)
        let daysIntoSeason = max(0, Calendar.current.dateComponents([.day], from: season.startAt, to: now).day ?? 0)
        let remainingDays = max(0, totalDays - daysIntoSeason)
        let dailyRateMultiplier = remainingDays > 0
            ? Double(remainingDays) / Double(max(daysIntoSeason, 1))
            : 0.0

        // Whale — highest projected netWorth
        if let projected = projectWhale(members: members, dailyRateMultiplier: dailyRateMultiplier) {
            result[.whale] = projected
        } else {
            // 2026-06-21 v13: option D — array, fall back to
            // the first current leader (the "projection"
            // when the season is brand new)
            result[.whale] = currentFrontRunners[.whale]?.first
        }

        // Phoenix — passed in from the parallel task
        result[.phoenix] = phoenixProjected ?? currentFrontRunners[.phoenix]?.first

        // Veteran — passed in from the parallel task
        result[.veteran] = veteranProjected ?? currentFrontRunners[.veteran]?.first

        // Drowning — lowest projected netWorth
        // (same data as Whale, but pick the MIN)
        if let projected = projectDrowning(members: members, dailyRateMultiplier: dailyRateMultiplier) {
            result[.drowning] = projected
        } else {
            // 2026-06-21 v13: option D — array, fall back
            // to the first current leader
            result[.drowning] = currentFrontRunners[.drowning]?.first
        }

        return result
    }

    /// Project the Whale (highest netWorth at season end).
    /// For v0: linearly extrapolate from current rate.
    private func projectWhale(
        members: [Member],
        dailyRateMultiplier: Double
    ) -> AwardFrontRunner? {
        // 2026-06-20 v13: relax the dailyRateMultiplier > 0
        // early-return guard. Previously, when the season
        // was brand new (or the multiplier calc returned 0),
        // all four project* functions returned nil — the
        // awardFrontRunners dictionary stayed empty — the
        // StandingsView's `hasAny` check returned false —
        // the badges section was hidden.
        //
        // With the relaxed guard, when dailyRateMultiplier
        // is 0 the projection formula reduces to
        // `current + current * 0 = current`, which is the
        // current value. The function returns the current
        // top/bottom member (no projection, but the current
        // leader is shown). The UI shows the current state
        // correctly; the projection is just current.
        //
        // The `dailyRateMultiplier > 0` check was protecting
        // against divide-by-zero in a more complex formula,
        // but this linear formula handles 0 correctly. The
        // original guard was over-conservative.
        guard !members.isEmpty else { return nil }
        // For each member, the projected value is:
        //   current + (dailyRate × remainingDays)
        // where dailyRate ≈ current / max(daysInto, 1)
        // and remainingDays ≈ dailyRateMultiplier.
        // Combined: projected = current × (1 + dailyRateMultiplier)
        // when daysIntoSeason ≈ remainingDays (mid-season).
        // For early-season (daysIntoSeason is small),
        // dailyRateMultiplier is large → projected is
        // amplified. For late-season (daysIntoSeason is
        // large), dailyRateMultiplier is small → projected
        // is close to current.
        let projections: [(member: Member, projected: Double)] = members.map { m in
            let current = Double(m.netWorth ?? 0)
            let projected = current + (current * dailyRateMultiplier)
            return (m, projected)
        }
        guard let top = projections.max(by: { $0.projected < $1.projected }) else { return nil }
        return AwardFrontRunner(
            awardType: .whale,
            memberId: top.member.id,
            memberName: top.member.name,
            value: top.projected,
            contextLabel: "Projected net worth"
        )
    }

    /// Project the Drowning (lowest netWorth at season end).
    /// Same data as Whale but pick the MIN.
    private func projectDrowning(
        members: [Member],
        dailyRateMultiplier: Double
    ) -> AwardFrontRunner? {
        // 2026-06-20 v13: relax the dailyRateMultiplier > 0
        // early-return guard. Previously, when the season
        // was brand new (or the multiplier calc returned 0),
        // all four project* functions returned nil — the
        // awardFrontRunners dictionary stayed empty — the
        // StandingsView's `hasAny` check returned false —
        // the badges section was hidden.
        //
        // With the relaxed guard, when dailyRateMultiplier
        // is 0 the projection formula reduces to
        // `current + current * 0 = current`, which is the
        // current value. The function returns the current
        // top/bottom member (no projection, but the current
        // leader is shown). The UI shows the current state
        // correctly; the projection is just current.
        //
        // The `dailyRateMultiplier > 0` check was protecting
        // against divide-by-zero in a more complex formula,
        // but this linear formula handles 0 correctly. The
        // original guard was over-conservative.
        guard !members.isEmpty else { return nil }
        let projections: [(member: Member, projected: Double)] = members.map { m in
            let current = Double(m.netWorth ?? 0)
            let projected = current + (current * dailyRateMultiplier)
            return (m, projected)
        }
        guard let bottom = projections.min(by: { $0.projected < $1.projected }) else { return nil }
        return AwardFrontRunner(
            awardType: .drowning,
            memberId: bottom.member.id,
            memberName: bottom.member.name,
            value: bottom.projected,
            contextLabel: "Projected net worth"
        )
    }

    /// Project the Phoenix (highest paid-off loans at
    /// season end). Uses per-member loanRepayment
    /// transactions from the active season + linear
    /// extrapolation over the season's remaining days.
    /// (Prior v12 commit 12585bf returned nil here as a
    /// v0 limitation; this v12 follow-up wires the read.)
    private func projectPhoenix(
        members: [Member],
        loanTotals: [UUID: Int],
        dailyRateMultiplier: Double
    ) -> AwardFrontRunner? {
        // 2026-06-20 v13: relax the dailyRateMultiplier > 0
        // early-return guard. Previously, when the season
        // was brand new (or the multiplier calc returned 0),
        // all four project* functions returned nil — the
        // awardFrontRunners dictionary stayed empty — the
        // StandingsView's `hasAny` check returned false —
        // the badges section was hidden.
        //
        // With the relaxed guard, when dailyRateMultiplier
        // is 0 the projection formula reduces to
        // `current + current * 0 = current`, which is the
        // current value. The function returns the current
        // top/bottom member (no projection, but the current
        // leader is shown). The UI shows the current state
        // correctly; the projection is just current.
        //
        // The `dailyRateMultiplier > 0` check was protecting
        // against divide-by-zero in a more complex formula,
        // but this linear formula handles 0 correctly. The
        // original guard was over-conservative.
        guard !members.isEmpty else { return nil }

        // The query is now owned by AppState
        // (loadLoanRepaymentTotals); this function just
        // applies the linear extrapolation formula:
        //   projected = current × (1 + dailyRateMultiplier)
        let projections: [(member: Member, projected: Double)] = members.map { m in
            let current = Double(loanTotals[m.id] ?? 0)
            let projected = current + (current * dailyRateMultiplier)
            return (m, projected)
        }
        guard let top = projections.max(by: { $0.projected < $1.projected }) else { return nil }
        return AwardFrontRunner(
            awardType: .phoenix,
            memberId: top.member.id,
            memberName: top.member.name,
            value: top.projected,
            contextLabel: "Projected loan repayments"
        )
    }

    /// Project the Veteran (highest session attendance
    /// at season end). Uses per-member confirmed/checkedIn
    /// attendance counts + linear extrapolation. (Prior
    /// v12 commit 12585bf returned nil here as a v0
    /// limitation; this v12 follow-up wires the read.)
    private func projectVeteran(
        members: [Member],
        attendanceCounts: [UUID: Int],
        dailyRateMultiplier: Double
    ) -> AwardFrontRunner? {
        // 2026-06-20 v13: relax the dailyRateMultiplier > 0
        // early-return guard. Previously, when the season
        // was brand new (or the multiplier calc returned 0),
        // all four project* functions returned nil — the
        // awardFrontRunners dictionary stayed empty — the
        // StandingsView's `hasAny` check returned false —
        // the badges section was hidden.
        //
        // With the relaxed guard, when dailyRateMultiplier
        // is 0 the projection formula reduces to
        // `current + current * 0 = current`, which is the
        // current value. The function returns the current
        // top/bottom member (no projection, but the current
        // leader is shown). The UI shows the current state
        // correctly; the projection is just current.
        //
        // The `dailyRateMultiplier > 0` check was protecting
        // against divide-by-zero in a more complex formula,
        // but this linear formula handles 0 correctly. The
        // original guard was over-conservative.
        guard !members.isEmpty else { return nil }

        // The query is now owned by AppState
        // (loadAttendanceCounts); this function just
        // applies the linear extrapolation formula:
        //   projected = current × (1 + dailyRateMultiplier)
        let projections: [(member: Member, projected: Double)] = members.map { m in
            let current = Double(attendanceCounts[m.id] ?? 0)
            let projected = current + (current * dailyRateMultiplier)
            return (m, projected)
        }
        guard let top = projections.max(by: { $0.projected < $1.projected }) else { return nil }
        return AwardFrontRunner(
            awardType: .veteran,
            memberId: top.member.id,
            memberName: top.member.name,
            value: top.projected,
            contextLabel: "Projected sessions attended"
        )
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

    /// P2 Beat 6: load the current member's *active* (not
    /// paid off) loan, if any. Returns nil when the member
    /// has no open loan — the PhoenixDistanceRing only renders
    /// when there's something to show. The query is a
    /// simple `loans` row lookup with `member_id = X AND
    /// is_paid_off = false`. Errors are swallowed (best-effort
    /// load); the ring gracefully hides on failure.
    private func loadActiveLoan(memberId: UUID) async -> Loan? {
        do {
            struct ActiveLoanRow: Codable {
                let id: UUID
                let member_id: UUID
                let event_id: UUID
                let season_id: UUID
                let principal: Int
                let interest_rate: Double
                let accrued_interest: Int
                let amount_repaid: Int
                let outstanding_balance: Int?
                let is_paid_off: Bool
                let taken_at: Date
                let paid_off_at: Date?
                let created_at: Date?
                let updated_at: Date?
            }
            let rows: [ActiveLoanRow] = try await supabase
                .from("loans")
                .select("id, member_id, event_id, season_id, principal, interest_rate, accrued_interest, amount_repaid, outstanding_balance, is_paid_off, taken_at, paid_off_at, created_at, updated_at")
                .eq("member_id", value: memberId.uuidString)
                .eq("is_paid_off", value: "false")
                .limit(1)
                .execute()
                .value
            guard let row = rows.first else { return nil }
            return Loan(
                id: row.id,
                memberId: row.member_id,
                eventId: row.event_id,
                seasonId: row.season_id,
                principal: row.principal,
                interestRate: row.interest_rate,
                accruedInterest: row.accrued_interest,
                amountRepaid: row.amount_repaid,
                outstandingBalance: row.outstanding_balance,
                isPaidOff: row.is_paid_off,
                takenAt: row.taken_at,
                paidOffAt: row.paid_off_at,
                createdAt: row.created_at,
                updatedAt: row.updated_at
            )
        } catch {
            print("[StandingsViewModel.loadActiveLoan] failed: \(error.localizedDescription)")
            return nil
        }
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
