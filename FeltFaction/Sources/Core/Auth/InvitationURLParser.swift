import Foundation

/// Parses invitation URLs to extract the code (token).
///
/// Supported shapes:
/// - `feltfaction://invite/<code>` (custom URL scheme fallback)
/// - `https://feltfaction.app/invite/<code>` (Universal Link)
enum InvitationURLParser {
    /// The path component that signals an invitation URL.
    static let invitePathComponent = "invite"

    /// Extract the invitation code (token) from a URL. Returns nil
    /// if the URL doesn't match a known invitation shape.
    static func extractToken(from url: URL) -> String? {
        // Custom URL scheme: feltfaction://invite/<code>
        if url.scheme == "feltfaction" {
            // host = "invite", the rest is in the path
            if url.host == invitePathComponent {
                let code = url.pathComponents
                    .filter { $0 != "/" }
                    .first
                return code
            }
            return nil
        }

        // Universal Link: https://feltfaction.app/invite/<code>
        // or any host that resolves to our app via AASA.
        let pathComponents = url.pathComponents.filter { $0 != "/" }
        if pathComponents.first == invitePathComponent,
           pathComponents.count >= 2 {
            return pathComponents[1]
        }

        return nil
    }
}
