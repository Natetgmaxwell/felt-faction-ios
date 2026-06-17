import SwiftUI
import UIKit

@main
struct FeltFactionApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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

/// The AppDelegate handles the APNs device token callback.
/// All the SwiftUI magic happens in `FeltFactionApp.body`.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Request push notification permission + register for remote
        // notifications. The PushNotificationManager handles the
        // token storage in Supabase.
        Task { @MainActor in
            await PushNotificationManager.shared.requestAuthorizationAndRegister()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            await PushNotificationManager.shared.didRegisterForRemoteNotifications(deviceToken: deviceToken)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Best effort — push is opt-in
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


