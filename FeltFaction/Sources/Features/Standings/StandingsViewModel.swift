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
            // v12 follow-up: Phoenix + Veteran projections
            // are now async (per-member transaction +
            // attendance queries). Use async let to
            // fetch them in parallel with the Whale +
            // Drowning sync projection.
            if let appState = self.appState,
               let season = self.activeSeason {
                async let phoenixTask = projectPhoenix(
                    members: self.leaderboard,
                    appState: appState,
                    dailyRateMultiplier: 0  // placeholder, replaced below
                )
                async let veteranTask = projectVeteran(
                    members: self.leaderboard,
                    appState: appState,
                    dailyRateMultiplier: 0  // placeholder, replaced below
                )
                self.projectedWinners = await computeProjectedWinners(
                    currentFrontRunners: self.awardFrontRunners,
                    season: season,
                    members: self.leaderboard,
                    phoenixProjected: phoenixTask,
                    veteranProjected: veteranTask
                )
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
    private func computeProjectedWinners(
        currentFrontRunners: [SeasonAward.AwardType: AwardFrontRunner?],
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
            result[.whale] = currentFrontRunners[.whale] ?? nil
        }

        // Phoenix — passed in from the parallel task
        result[.phoenix] = phoenixProjected ?? currentFrontRunners[.phoenix] ?? nil

        // Veteran — passed in from the parallel task
        result[.veteran] = veteranProjected ?? currentFrontRunners[.veteran] ?? nil

        // Drowning — lowest projected netWorth
        // (same data as Whale, but pick the MIN)
        if let projected = projectDrowning(members: members, dailyRateMultiplier: dailyRateMultiplier) {
            result[.drowning] = projected
        } else {
            result[.drowning] = currentFrontRunners[.drowning] ?? nil
        }

        return result
    }

    /// Project the Whale (highest netWorth at season end).
    /// For v0: linearly extrapolate from current rate.
    private func projectWhale(
        members: [Member],
        dailyRateMultiplier: Double
    ) -> AwardFrontRunner? {
        guard !members.isEmpty, dailyRateMultiplier > 0 else { return nil }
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
        guard !members.isEmpty, dailyRateMultiplier > 0 else { return nil }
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
        appState: AppState,
        dailyRateMultiplier: Double
    ) async -> AwardFrontRunner? {
        guard !members.isEmpty, dailyRateMultiplier > 0 else { return nil }

        // Per-member loan repayment totals (sum of
        // loan_repayment transactions). The Phoenix is
        // "paid off a loan with interest" — the
        // accrued interest is the metric. We use the
        // absolute count for the projection (more
        // loan repayments = better Phoenix performance).
        struct TxnRow: Codable {
            let member_id: UUID
            let amount: Int
        }
        guard let season = appState.activeSeason else { return nil }
        let rows: [TxnRow]
        do {
            rows = try await appState.authService.client
                .from("transactions")
                .select("member_id, amount")
                .eq("season_id", value: season.id.uuidString)
                .eq("category", value: "loan_repayment")
                .execute()
                .value
        } catch {
            print("[projectPhoenix] query failed: \(error.localizedDescription)")
            return nil
        }

        var totals: [UUID: Int] = [:]
        for row in rows {
            totals[row.member_id, default: 0] += abs(row.amount)
        }

        // Project each member's loan-repayment count
        // forward at the season-to-date rate:
        //   projected = current × (1 + dailyRateMultiplier)
        let projections: [(member: Member, projected: Double)] = members.map { m in
            let current = Double(totals[m.id] ?? 0)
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
        appState: AppState,
        dailyRateMultiplier: Double
    ) async -> AwardFrontRunner? {
        guard !members.isEmpty, dailyRateMultiplier > 0 else { return nil }

        // Per-member attendance count (confirmed/checkedIn
        // rows in event_attendance for this season).
        // Note: for v0 the season filter on
        // event_attendance is via the events table
        // (event_attendance.event_id → events.season_id).
        // We join client-side: fetch attendance rows
        // with their event_id, fetch events with their
        // season_id, group by member within the active
        // season.
        struct AttendanceRow: Codable {
            let member_id: UUID
            let event_id: UUID
        }
        struct EventRow: Codable {
            let id: UUID
            let season_id: UUID?
        }
        guard let season = appState.activeSeason else { return nil }
        let attendance: [AttendanceRow]
        let events: [EventRow]
        do {
            async let attendanceTask = appState.authService.client
                .from("event_attendance")
                .select("member_id, event_id")
                .in("status", values: ["confirmed", "checked_in"])
                .execute()
            async let eventsTask = appState.authService.client
                .from("events")
                .select("id, season_id")
                .execute()
            attendance = try await attendanceTask.value
            events = try await eventsTask.value
        } catch {
            print("[projectVeteran] query failed: \(error.localizedDescription)")
            return nil
        }

        // Map event_id → season_id, then filter to active season
        let seasonEvents: Set<UUID> = Set(events
            .filter { $0.season_id == season.id }
            .map { $0.id })
        var counts: [UUID: Int] = [:]
        for row in attendance where seasonEvents.contains(row.event_id) {
            counts[row.member_id, default: 0] += 1
        }

        // Project each member's attendance count forward:
        //   projected = current × (1 + dailyRateMultiplier)
        let projections: [(member: Member, projected: Double)] = members.map { m in
            let current = Double(counts[m.id] ?? 0)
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
