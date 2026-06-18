import SwiftUI

/// The main tab view for the signed-in app. Routes to:
/// - Briefing (upcoming session intel)
/// - Session (the current session's actions: buy-in / cashout)
/// - Standing (your stats + the leaderboard)
/// - Settings (profile + sign out)
/// - + Admin: Invite (admin surface for invite generation)
struct MainTabView: View {
    let role: AppState.Role
    @Environment(AppState.self) private var appState

    var body: some View {
        TabView {
            BriefingView(session: appState.activeSession, broadcast: nil)
                .tabItem { Label("Briefing", systemImage: "doc.text") }

            if let member = appState.currentMember {
                // 2026-06-18 v10 refactor (commit 2 of the
                // page reorganization): SessionMainView is
                // now ArchiveView. The Session tab becomes
                // the Archive — past sessions only, no
                // current-session actions (those move to
                // Briefing in commit 5). The "no active
                // session" placeholder is no longer needed
                // because the Archive doesn't depend on
                // whether a session is live.
                ArchiveView()
                    .tabItem { Label("Archive", systemImage: "archivebox") }

                StandingsView(member: member)
                    .tabItem { Label("Standing", systemImage: "chart.line.uptrend.xyaxis") }
            }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }

            if role == .admin {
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
