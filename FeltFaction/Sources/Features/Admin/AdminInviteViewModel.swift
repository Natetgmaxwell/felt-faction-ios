import Foundation
import Observation

/// The view model for the admin's invite-generation flow.
/// Owns the form state, the generated invite, and the
/// share-sheet trigger.
@Observable
final class AdminInviteViewModel {
    // MARK: - Form state

    /// The optional name placeholder (the v1 plan's intent; the
    /// actual schema doesn't have this column on `felty_invite_codes`
    /// but the admin surface can hold it locally for the share text).
    var memberName: String = ""

    /// Whether the invite should have an expiry. If true, the
    /// `expiryDays` value is used.
    var hasExpiry: Bool = true

    /// Number of days until the invite expires. Default 7.
    var expiryDays: Int = 7

    // MARK: - Generation state

    /// The most recently generated invite, if any.
    var generatedInvite: Invite?

    /// The Universal Link for the generated invite (so the admin
    /// can preview what the recipient will see).
    var generatedInviteURL: String?

    /// The composed Felty-voiced message for the share sheet.
    var generatedMessage: String?

    /// Whether a generation is in progress.
    var isGenerating: Bool = false

    /// The last error, if any.
    var lastError: String?

    // MARK: - Dependencies

    private let adminService: AdminService
    private let authService: AuthService

    init(adminService: AdminService = AdminService(),
         authService: AuthService = AuthService()) {
        self.adminService = adminService
        self.authService = authService
    }

    // MARK: - Generation

    /// Generate the invite. Validates the form, inserts into
    /// `felty_invite_codes`, composes the share-sheet message.
    func generate() async {
        guard !isGenerating else { return }
        isGenerating = true
        lastError = nil
        defer { isGenerating = false }

        do {
            // 1. Get the current admin's user id
            let session = try await authService.client.auth.session
            let adminId = session.user.id

            // 2. Compute expiry
            let expiresAt: Date? = hasExpiry
                ? Calendar.current.date(byAdding: .day, value: expiryDays, to: Date())
                : nil

            // 3. Generate the invite
            let invite = try await adminService.generateInvite(
                createdBy: adminId,
                namePlaceholder: memberName.isEmpty ? nil : memberName,
                expiresAt: expiresAt
            )

            // 4. Build the Universal Link
            let url = "https://feltfaction.app/invite/\(invite.code)"

            // 5. Compose the Felty-voiced message
            let nameParam: String? = memberName.isEmpty ? nil : memberName
            let message = FeltyMessage.inviteGenerated(
                inviteURL: url,
                memberName: nameParam
            ).render()

            // 6. Update state
            self.generatedInvite = invite
            self.generatedInviteURL = url
            self.generatedMessage = message
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    /// Reset the form after the share is complete.
    func reset() {
        memberName = ""
        hasExpiry = true
        expiryDays = 7
        generatedInvite = nil
        generatedInviteURL = nil
        generatedMessage = nil
        lastError = nil
    }
}
