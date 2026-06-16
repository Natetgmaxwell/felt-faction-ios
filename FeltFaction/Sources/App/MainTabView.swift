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
            BriefingView(session: appState.activeSession, broadcast: nil)
                .tabItem { Label("Briefing", systemImage: "doc.text") }

            if let member = appState.currentMember {
                if let session = appState.activeSession {
                    SessionMainView(session: session, member: member)
                        .tabItem { Label("Session", systemImage: "suit.spade") }
                } else {
                    NavigationStack {
                        VStack(spacing: 16) {
                            Image(systemName: "suit.diamond.fill")
                                .font(.system(size: 48))
                                .foregroundStyle(.gold)
                            Text("No active session")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                            Text("The House is patient. Check the Briefing for the next session.")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .navigationTitle("Session")
                    }
                    .tabItem { Label("Session", systemImage: "suit.spade") }
                }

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
