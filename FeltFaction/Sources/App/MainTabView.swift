import SwiftUI

/// The main tab view for the signed-in app. Routes to:
/// - Briefing (upcoming session intel)
/// - Session (the current session's actions: buy-in / cashout)
/// - Standing (your stats + the leaderboard)
/// - Settings (profile + sign out)
/// - + Admin: Invite (admin surface for invite generation)
/// - + Admin: Settle (admin live settlement board)
private struct MainTabView: View {
    let role: AppState.Role
    @Environment(AppState.self) private var appState

    var body: some View {
        TabView {
            BriefingView(session: nil, broadcast: nil)
                .tabItem { Label("Briefing", systemImage: "doc.text") }

            if let member = appState.currentMember {
                SessionMainView(session: Session.placeholder, member: member)
                    .tabItem { Label("Session", systemImage: "suit.spade") }

                StandingsView(member: member)
                    .tabItem { Label("Standing", systemImage: "chart.line.uptrend.xyaxis") }
            }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }

            if role == .admin, let member = appState.currentMember {
                NavigationStack {
                    GenerateInviteView()
                }
                .tabItem { Label("Invite", systemImage: "person.badge.plus") }
            }
        }
        .tint(.gold)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Preview helper for placeholder session

extension Session {
    /// A placeholder session for the MainTabView. The real
    /// active session will be loaded by AppState from Supabase
    /// in 2.1.
    static var placeholder: Session {
        Session(
            id: UUID(),
            date: Date(),
            theme: "Texas Hold'em",
            location: "Carwoola",
            status: .planned,
            createdAt: nil,
            broadcastStatus: nil,
            lastBroadcastAt: nil,
            currentPhase: nil,
            phaseStartedAt: nil,
            updatedAt: nil
        )
    }
}
