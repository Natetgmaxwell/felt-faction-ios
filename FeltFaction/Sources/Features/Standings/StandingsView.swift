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

    init(member: Member) {
        self.member = member
        _viewModel = State(initialValue: StandingsViewModel(currentMember: member))
    }

    var body: some View {
        NavigationStack {
            List {
                yourStandingSection
                leaderboardSection
                recentSessionsSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(.black)
            .navigationTitle("Standing")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task { await viewModel.load() }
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
                Text("\(session.pnl >= 0 ? "+" : "")\(session.pnl) CC")
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(session.pnl >= 0 ? .green : .red)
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
    }
}
