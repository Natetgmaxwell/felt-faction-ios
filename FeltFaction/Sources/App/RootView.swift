import SwiftUI

/// The root view. Routes between the auth flow and the main app
/// based on the current `AppState`.
///
/// In v1 Phase 0, this is a placeholder. The real auth routing
/// lands in 0.3 (Auth flow: invite token validation + Sign in with
/// Apple + Google).
struct RootView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        switch appState.authState {
        case .unknown:
            LoadingView()
        case .signedOut:
            WelcomeView()
        case .signedIn(let role):
            MainTabView(role: role)
        }
    }
}

private struct LoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "suit.diamond.fill")
                .font(.system(size: 48))
                .foregroundStyle(.gold)
            Text("The House awaits…")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}

private struct WelcomeView: View {
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "suit.diamond.fill")
                .font(.system(size: 72))
                .foregroundStyle(.gold)
            Text("Felt Faction")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
            Text("Don't Fold, Finance.")
                .font(.title3)
                .foregroundStyle(.gold)
            Text("Enter your invitation to begin.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 24)
            // TODO (0.3): invitation entry field + Sign in with Apple / Google
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}

private struct MainTabView: View {
    let role: AppState.Role

    var body: some View {
        TabView {
            // Member tabs
            Text("Briefing")
                .tabItem { Label("Briefing", systemImage: "doc.text") }
            Text("Session")
                .tabItem { Label("Session", systemImage: "suit.spade") }
            Text("Standing")
                .tabItem { Label("Standing", systemImage: "chart.line.uptrend.xyaxis") }
            Text("Settings")
                .tabItem { Label("Settings", systemImage: "gear") }

            // Admin-only tabs (will be role-gated in 0.5)
            if role == .admin {
                Text("Invite")
                    .tabItem { Label("Invite", systemImage: "person.badge.plus") }
                Text("Settle")
                    .tabItem { Label("Settle", systemImage: "checkmark.circle") }
            }
        }
    }
}
