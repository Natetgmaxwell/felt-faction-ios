import SwiftUI

@main
struct FeltFactionApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .preferredColorScheme(.dark)
                .tint(.gold)
        }
    }
}

// MARK: - Brand color

extension Color {
    /// The Felt Faction gold. Sharp, finance-noir, gold-on-dark.
    static let gold = Color(red: 0.85, green: 0.69, blue: 0.30)
}
