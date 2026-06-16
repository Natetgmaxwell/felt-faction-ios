import Foundation
import UIKit
import UserNotifications
import Supabase

/// Push notification manager. Handles:
/// - Permission request (UNUserNotificationCenter.requestAuthorization)
/// - APNs registration (UIApplication.shared.registerForRemoteNotifications)
/// - Device token storage in Supabase (device_tokens table)
/// - Incoming push handling (UNUserNotificationCenterDelegate)
/// - Foreground display (so pushes show even when the app is open)
@MainActor
final class PushNotificationManager: NSObject {
    static let shared = PushNotificationManager()

    private let client: SupabaseClient
    private var deviceToken: String?

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    // MARK: - Permission + registration

    /// Request notification permission and register for remote
    /// notifications. Should be called once after sign-in.
    func requestAuthorizationAndRegister() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            guard granted else {
                return
            }
            await MainActor.run {
                UIApplication.shared.registerForRemoteNotifications()
            }
        } catch {
            // Best effort — push is opt-in
        }
    }

    // MARK: - Device token

    /// Called from the AppDelegate when APNs returns the device
    /// token. Stores it in Supabase for the current user.
    func didRegisterForRemoteNotifications(deviceToken: Data) async {
        let tokenString = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
        self.deviceToken = tokenString
        await registerDeviceToken(tokenString)
    }

    /// Register (or upsert) the device token in the `device_tokens`
    /// table. One row per (user_id, device_token); the user can
    /// have multiple devices (phone + watch + etc.).
    private func registerDeviceToken(_ token: String) async {
        do {
            let session = try await client.auth.session
            let userId = session.user.id
            let payload = DeviceTokenUpsert(
                userId: userId.uuidString,
                deviceToken: token,
                platform: "ios",
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
                updatedAt: ISO8601DateFormatter().string(from: Date())
            )
            try await client
                .from("device_tokens")
                .upsert(payload, onConflict: "user_id,device_token")
                .execute()
        } catch {
            // Best effort — push registration is non-blocking
        }
    }

    // MARK: - Push handling

    /// Handle a push notification that was tapped (launched the
    /// app). Routes to the appropriate destination.
    func handleUserInfo(_ userInfo: [AnyHashable: Any]) {
        // The push payload can carry a `type` and `payload` that
        // routes the user. Common types:
        //   - "briefing" → Briefing tab
        //   - "no_show_tax" → Standing tab (with a P&L banner)
        //   - "session_end" → Live Settlement Board
        //   - "season_finale" → Standing tab (with the awards)
        guard let type = userInfo["type"] as? String else { return }
        // TODO (1.6): route via AppState / NavigationStack
        // For v1 we just log; the routing is wired in Phase 1.6.1
        print("[Push] type=\(type) — routing not yet wired")
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension PushNotificationManager: UNUserNotificationCenterDelegate {
    /// Show the push even when the app is in the foreground.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        return [.banner, .sound, .badge]
    }

    /// Handle a tap on the push notification.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run {
            self.handleUserInfo(response.notification.request.content.userInfo)
        }
    }
}

// MARK: - Supabase payload structs

/// Payload for upserting a `device_tokens` row.
struct DeviceTokenUpsert: Encodable {
    let userId: String
    let deviceToken: String
    let platform: String
    let appVersion: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case deviceToken = "device_token"
        case platform
        case appVersion = "app_version"
        case updatedAt = "updated_at"
    }
}
