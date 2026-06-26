import SwiftUI

/// The Standings view. The main member-facing screen — "how am I
/// doing this season?" Shows:
/// 1. The current member's stats (net worth, working hand, rank)
/// 2. The active season's leaderboard (sorted by net worth)
/// 3. The recent session history (with the member's P&L per session)
///
/// The House acknowledges; the House does not boast. The leaderboard
/// is presented as standing, not a podium.
struct StandingsView: View {
    let member: Member
    @State private var viewModel: StandingsViewModel
    @Environment(AppState.self) private var appState

    init(member: Member, appState: AppState? = nil) {
        self.member = member
        _viewModel = State(initialValue: StandingsViewModel(
            currentMember: member,
            appState: appState
        ))
    }

    var body: some View {
        NavigationStack {
            List {
                yourStandingSection
                phoenixArcSection
                leaderboardSection
                frontRunnersSection
                hallOfFameSection
                recentSessionsSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(.black)
            .navigationTitle("Standing")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            // 2026-06-21 v13: bind the .task to activeSeason.id.
            // Same race condition the BriefingView had
            // (fix 902fe30): the unconditional .task fires
            // once on view appearance. The load() exits
            // early via `guard let member = currentMember`
            // if currentMember isn't set yet — the awards
            // dictionary stays empty, hasAny returns false,
            // and the Front-runners section is hidden.
            //
            // The fix: bind the .task to a state identifier
            // that becomes non-nil when the load's
            // dependencies are ready. activeSeason is loaded
            // INSIDE load() itself, so we use the first
            // state that load() produces as the
            // re-fire trigger. When activeSeason transitions
            // from nil to non-nil, the .task re-fires,
            // currentMember is set, load() runs fully, and
            // the awards dictionary populates.
            //
            // This is the canonical SwiftUI fix for
            // "viewModel.load() needs async-resolved state
            // that's only available after the parent's
            // @Environment is populated" — bind the .task
            // to the resolved state.
            .task(id: viewModel.activeSeason?.id) { await viewModel.load() }
            .refreshable { await viewModel.load() }
        }
        .tint(.gold)
    }

    // MARK: - Your standing

    @ViewBuilder
    private var yourStandingSection: some View {
        Section {
            StandingRow(
                label: "Net worth",
                value: "\(member.netWorth ?? 0) CC",
                highlight: true
            )
            StandingRow(
                label: "Working hand",
                value: "\(member.currentWorkingHand ?? 0) CC"
            )
            if let rank = viewModel.currentMemberRank {
                StandingRow(
                    label: "Season rank",
                    value: rank == 1 ? "#1 (The Whale)" : "#\(rank)"
                )
            }
            if let season = viewModel.activeSeason {
                StandingRow(
                    label: "Season",
                    value: season.name ?? "Season \(season.number)"
                )
                StandingRow(
                    label: "Days remaining",
                    value: "\(season.daysRemaining)"
                )
            }
        } header: {
            Text("Your standing")
        }
    }

    // P2 Beat 6 (MICRO_INTERACTIONS.md): the Phoenix arc.
    // Renders `PhoenixDistanceRing` for the current member
    // when they have an open loan. The section hides entirely
    // when there's no active loan — the ring only appears when
    // there's a redemption distance to track.
    @ViewBuilder
    private var phoenixArcSection: some View {
        if let loan = viewModel.activeLoan {
            Section {
                PhoenixDistanceRing(
                    loan: loan,
                    memberNetWorth: member.netWorth ?? 0
                )
            }
        }
    }

    // MARK: - Leaderboard

    @ViewBuilder
    private var leaderboardSection: some View {
        if !viewModel.leaderboard.isEmpty {
            Section {
                ForEach(Array(viewModel.leaderboard.enumerated()), id: \.element.id) { idx, m in
                    LeaderboardRow(
                        rank: idx + 1,
                        member: m,
                        isCurrentUser: m.id == member.id
                    )
                }
            } header: {
                Text("Season leaderboard")
            } footer: {
                Text("Sorted by net worth. The House observes.")
            }
        }
    }

    // MARK: - Recent sessions

    @ViewBuilder
    private var recentSessionsSection: some View {
        if !viewModel.recentSessions.isEmpty {
            Section {
                ForEach(viewModel.recentSessions) { session in
                    SessionPnLRow(session: session)
                }
            } header: {
                Text("Recent sessions")
            }
        }
    }

    // MARK: - Current front-runners (v10)

    @ViewBuilder
    private var frontRunnersSection: some View {
        // 2026-06-18 v12: split front-runners into
        // "Current" (actual data) and "Projected"
        // (extrapolated from rates). The user's
        // design: "work on the projected winner for
        // the various badges in the standing tab—this
        // is more of a 'who's the frontrunner for
        // the badges at this point in time' and the
        // members should see the badges shift hands
        // throughout the season hopefully—this
        // should also be playful through micro
        // interactions."
        //
        // The Projected row uses the same AwardFrontRunner
        // data shape but with a `isProjected: Bool`
        // flag (new in v12). When the current and
        // projected winners are DIFFERENT, the row
        // shows the "shift" — a small caption
        // ("Was: Alice") next to the new projected
        // leader. The shift itself is the "playful"
        // bit: when the user pulls to refresh and
        // sees the projected leader change, the row
        // animates with a spring bounce on the
        // projected member's name (a "badge shift
        // hands" feel).
        let hasAny = viewModel.awardFrontRunners.contains { $0.value != nil } ||
                     viewModel.projectedWinners.contains { $0.value != nil }
        if hasAny {
            Section {
                // 2026-06-21 v13: option D (split the badge) —
                // render each award as a single view (the
                // awardRow function returns some View via
                // @ViewBuilder, not [AnyView]). ForEach on
                // [AnyView] doesn't compile (AnyView isn't
                // Identifiable — build error 180:17). The
                // ForEach on `runners` happens INSIDE
                // awardRow (where runners is Identifiable
                // via AwardFrontRunner).
                awardRow(label: "The Whale", icon: "circle.hexagongrid.fill", runners: viewModel.awardFrontRunners[.whale] ?? [], projected: viewModel.projectedWinners[.whale] ?? nil)
                awardRow(label: "The Phoenix", icon: "flame.fill", runners: viewModel.awardFrontRunners[.phoenix] ?? [], projected: viewModel.projectedWinners[.phoenix] ?? nil)
                awardRow(label: "The Veteran", icon: "shield.fill", runners: viewModel.awardFrontRunners[.veteran] ?? [], projected: viewModel.projectedWinners[.veteran] ?? nil)
                awardRow(label: "The Drowning", icon: "arrow.down.right.circle.fill", runners: viewModel.awardFrontRunners[.drowning] ?? [], projected: viewModel.projectedWinners[.drowning] ?? nil)
            } header: {
                Text("Front-runners")
            } footer: {
                Text("Current leader shown above the line; projected leader (based on the season's remaining time) shown below. The lead shifts as net worth, loans, and attendance change.")
            }
        }
    }

    /// 2026-06-21 v13: option D (split the badge) — render
    /// a single award's header + N runner rows as ONE
    /// view (VStack), not as [AnyView]. The previous
    /// [AnyView] return type required ForEach on
    /// AnyView at the caller, but AnyView doesn't conform
    /// to Identifiable (build error 180:17 in
    /// StandingsView). The @ViewBuilder + single-view
    /// return lets the caller drop ForEach entirely; the
    /// ForEach on `runners` (which IS Identifiable via
    /// AwardFrontRunner) happens INSIDE this view builder.
    @ViewBuilder
    private func awardRow(label: String, icon: String, runners: [AwardFrontRunner], projected: AwardFrontRunner?) -> some View {
        let isTied = runners.count > 1
        VStack(alignment: .leading, spacing: 8) {
            // Header (icon + label + "tied" caption if multiple)
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.gold)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if isTied {
                        Text("tied")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
            }
            // One runner row per tied member
            ForEach(runners) { runner in
                HStack(spacing: 12) {
                    Color.clear.frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(runner.memberName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if isTied {
                            Text("co-leader")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                    Text("\(Int(runner.value))")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.gold)
                    Text(runner.contextLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
            }
            // Projected sub-row (only if it doesn't match any current runner)
            if let projected = projected,
               !runners.contains(where: { $0.memberId == projected.memberId }) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Projected")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .textCase(.uppercase)
                        HStack(spacing: 4) {
                            Text(projected.memberName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.gold)
                                .contentTransition(.numericText())
                                .animation(
                                    .spring(response: 0.5, dampingFraction: 0.55),
                                    value: projected.memberName
                                )
                            if let first = runners.first {
                                Text("(was: \(first.memberName))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Spacer()
                    Text("\(Int(projected.value))")
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.gold)
                }
                .padding(.vertical, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: - Hall of fame (v10)

    @ViewBuilder
    private var hallOfFameSection: some View {
        if !viewModel.awardHistory.isEmpty {
            Section {
                ForEach(viewModel.awardHistory) { award in
                    HallOfFameRow(award: award)
                }
            } header: {
                Text("Season hall of fame")
            } footer: {
                Text("Permanent. The badge carries forward once the season ends. The House remembers.")
            }
        }
    }
}

// MARK: - Sub-views

private struct StandingRow: View {
    let label: String
    let value: String
    var highlight: Bool = false

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundStyle(highlight ? .gold : .secondary)
                .font(.system(.body, design: highlight ? .rounded : .default))
                .fontWeight(highlight ? .semibold : .regular)
        }
    }
}

private struct LeaderboardRow: View {
    let rank: Int
    let member: Member
    let isCurrentUser: Bool

    var body: some View {
        HStack {
            Text("\(rank)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 30, alignment: .leading)
            Text(member.name)
                .fontWeight(isCurrentUser ? .semibold : .regular)
                .foregroundStyle(isCurrentUser ? .gold : .primary)
            Spacer()
            Text("\(member.netWorth ?? 0) CC")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(isCurrentUser ? .gold : .secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct SessionPnLRow: View {
    let session: SessionWithPnL

    // P1 Beat 5: the settlement reveal.
    //
    // The plan: "the P&L number rolls from 0, color
    // resolves (gold for +, red for −), `cashConfirm` on
    // a win / `bust` on a loss, with haptic intensity
    // scaled to magnitude." Each row runs its own
    // reveal on first appear — the row is the moment a
    // member sees how the night actually went. We don't
    // celebrate (no confetti, no fanfare); the House
    // acknowledges the number, and the number's
    // magnitude is felt in the hand.
    //
    // `displayedPnL` starts at 0 and animates to the
    // real value via `chipSettle`. The haptic fires
    // once at the *end* of the reveal (when the
    // number has settled) — not on every tick — so the
    // magnitude-scaled beat is the resolution, not the
    // anticipation.
    @State private var displayedPnL: Int = 0
    @State private var hasRevealed = false

    private var isWin: Bool { session.pnl >= 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline)
                if let theme = session.theme {
                    Text("· \(theme)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // P1 Beat 5: deadpan-with-weight reveal.
                // The number rolls from 0 over chipSettle;
                // the color resolves to gold for + or red
                // for − (was green/red; the plan calls for
                // gold to match the House palette). The
                // monospaced font keeps the digits aligned
                // during the roll — no width jitter as the
                // value climbs.
                Text(displayedPnL >= 0 ? "+\(displayedPnL)" : "\(displayedPnL)")
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(isWin ? Color.gold : Color.red)
                    .contentTransition(.numericText())
                    .animation(FeltMotion.chipSettle, value: displayedPnL)
                Text("CC")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Label("\(session.buyIn)", systemImage: "arrow.up.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if session.loansTaken > 0 {
                    Label("\(session.loansTaken)", systemImage: "banknote")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if session.loansRepaid > 0 {
                    Label("\(session.loansRepaid)", systemImage: "arrow.uturn.left.circle")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.vertical, 2)
        // Trigger the reveal + magnitude-scaled haptic
        // once when the row first appears on screen.
        // `task` (not `onAppear`) so the animation
        // runs in the view's transaction; the haptic
        // fires after the roll settles.
        .task(id: session.id) {
            guard !hasRevealed else { return }
            hasRevealed = true
            withAnimation(FeltMotion.chipSettle) {
                displayedPnL = session.pnl
            }
            // Wait for the spring to settle (response
            // 0.35 ≈ 350ms) before firing the haptic.
            // This makes the haptic the *resolution*
            // beat, not a button-press anticipation.
            // Use the spring's full duration + a small
            // tail so the haptic lands after the
            // overshoot has dampened.
            try? await Task.sleep(nanoseconds: 450_000_000)
            let magnitudeScale = FeltHaptics.intensityScale(forMagnitudeCC: session.pnl)
            if isWin {
                FeltHaptics.shared.play(.cashConfirm, intensityScale: magnitudeScale)
            } else {
                FeltHaptics.shared.play(.bust, intensityScale: magnitudeScale)
            }
        }
    }
}

/// A single front-runner row. v10 (2026-06-18).
/// Shows the award name, the icon, the front-runner's
/// name, and the metric value. If there's no
/// front-runner (e.g., no paid-off loans for Phoenix),
/// the row is hidden (the section-level `hasAny`
/// check filters out empty awards).
///
/// v12 (2026-06-18): the row now also shows the
/// PROJECTED leader (an extrapolation from current
/// rates over the season's remaining days). When
/// the current and projected leaders are the same
/// member, only the current row is shown. When they
/// differ, both rows are shown (current above,
/// projected below) with a "shift" caption
/// ("Was: Alice → Projected: Bob") to make the
/// "badges shifting hands" feel tangible. The
/// projected row has a playful micro-interaction:
/// when the projected leader changes between
/// refreshes, the new member's name spring-bounces
/// into place (the user's design: "the members
/// should see the badges shift hands throughout the
/// season hopefully—this should also be playful
/// through micro interactions").
private struct AwardFrontRunnerRow: View {
    let label: String
    let icon: String
    let runner: AwardFrontRunner?
    let projected: AwardFrontRunner?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Current leader row
            if let runner = runner {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(.gold)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(runner.memberName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                    }
                    Spacer()
                    Text("\(Int(runner.value))")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.gold)
                    Text(runner.contextLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
            }

            // Projected leader row (only if
            // different from the current leader).
            // The "shift" caption makes the badge
            // change tangible.
            if let projected = projected,
               projected.memberId != runner?.memberId {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Projected")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .textCase(.uppercase)
                        HStack(spacing: 4) {
                            Text(projected.memberName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.gold)
                                .contentTransition(.numericText())
                                .animation(
                                    .spring(response: 0.5, dampingFraction: 0.55),
                                    value: projected.memberName
                                )
                            // "Was: Alice" caption —
                            // makes the shift explicit
                            if let prev = runner {
                                Text("(was: \(prev.memberName))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Spacer()
                    Text("\(Int(projected.value))")
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.gold)
                }
                .padding(.vertical, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// A single hall-of-fame row. v10 (2026-06-18).
/// Shows the award title (e.g., "Whale of Season 1
/// (2026)") with the award's icon.
private struct HallOfFameRow: View {
    let award: PermanentAward

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: award.icon)
                .font(.title3)
                .foregroundStyle(.gold)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(award.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(award.memberName)
                    .font(.subheadline)
                    .foregroundStyle(.gold)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }
}
