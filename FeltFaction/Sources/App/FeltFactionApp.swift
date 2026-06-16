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
                .onOpenURL { url in
                    // Universal Link or custom URL scheme hit the app.
                    // Currently expected shape:
                    //   feltfaction://invite/<token>
                    //   https://feltfaction.app/invite/<token>
                    Task { await appState.handleInviteURL(url) }
                }
        }
    }
}

// MARK: - Brand color

extension Color {
    /// The Felt Faction gold. Sharp, finance-noir, gold-on-dark.
    static let gold = Color(red: 0.85, green: 0.69, blue: 0.30)
}

// Make `.gold` available as a `ShapeStyle` member so that
// `.foregroundStyle(.gold)`, `.tint(.gold)`, `.background(.gold)`,
// etc. all resolve to the brand gold.
extension ShapeStyle where Self == Color {
    /// The Felt Faction gold. Sharp, finance-noir, gold-on-dark.
    static var gold: Color { .gold }
}
