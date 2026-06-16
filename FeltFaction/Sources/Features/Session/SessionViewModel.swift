import Foundation
import Observation
import UIKit
import Supabase

/// The view model for the session lifecycle. Drives the member's
/// flow through:
///   1. Briefing received (push notification)
///   2. Buy-in (self)
///   3. Phase I (casino) + Phase II (social)
///   4. Cashout (photo + vision)
///   5. Settled (read P&L, the post-settle Felty message)
@Observable
final class SessionViewModel {
    // MARK: - Phase state

    enum Phase: String, Equatable {
        case idle                  // not in a session
        case briefingRead          // opened the Briefing
        case buyingIn              // buy-in flow open
        case active                // play in progress
        case cashingOut            // photo capture
        case awaitingVision        // submitted, waiting for the result
        case settled               // P&L confirmed
    }

    var phase: Phase = .idle

    // MARK: - Session data

    /// The current session (the active one in the events table).
    var session: Session?

    /// The current member.
    var member: Member?

    /// The current working hand (the chips on the table, separate
    /// from net_worth which is the persistent season balance).
    var workingHand: Int = 0

    /// The most recent stack submission (for the cashout flow).
    var latestSubmission: StackSubmission?

    // MARK: - UI state

    var lastError: String?
    var isSubmitting: Bool = false
    var feltyMessage: String?       // the most recent Felty-voiced message

    // MARK: - Dependencies

    private let supabase: SupabaseClient
    private let stackService: StackSubmissionService

    init(
        member: Member? = nil,
        session: Session? = nil,
        supabase: SupabaseClient = AppSupabase.client
    ) {
        self.member = member
        self.session = session
        self.supabase = supabase
        self.stackService = StackSubmissionService(client: supabase)
        self.workingHand = member?.currentWorkingHand ?? 0
    }

    // MARK: - Buy-in

    /// Self buy-in. Writes a `transactions` row with category
    /// 'buy_in' and the given amount.
    func buyIn(amount: Int) async {
        guard let member = member else {
            lastError = "No active member"
            return
        }
        guard let session = session else {
            lastError = "No active session"
            return
        }
        guard amount > 0 else {
            lastError = "Buy-in amount must be positive"
            return
        }
        guard amount <= (member.netWorth ?? 0) else {
            lastError = "Insufficient net worth"
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let payload = TransactionInsert(
                memberId: member.id.uuidString,
                amount: -amount,
                category: "buy_in",
                eventId: session.id.uuidString,
                description: "Self buy-in"
            )
            try await supabase.from("transactions").insert(payload).execute()
            self.workingHand += amount
            self.feltyMessage = FeltyMessage(.workingHandRefilled(
                amount: amount,
                source: "net worth"
            ), personalizations: {
                var p = FeltyPersonalizations()
                p.set("amount", "\(amount)")
                p.set("source", "net worth")
                return p
            }()).render()
            self.phase = .active
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    // MARK: - Cashout

    /// Submit a chip-stack photo for vision processing.
    func submitCashout(image: UIImage) async {
        guard let member = member else {
            lastError = "No active member"
            return
        }
        guard let session = session else {
            lastError = "No active session"
            return
        }
        isSubmitting = true
        self.phase = .awaitingVision
        defer { isSubmitting = false }
        do {
            let submission = try await stackService.submit(
                image: image,
                memberId: member.id,
                eventId: session.id
            )
            self.latestSubmission = submission
            // Poll until vision completes
            let final = try await stackService.pollUntilProcessed(
                submissionId: submission.id
            )
            self.latestSubmission = final
            self.feltyMessage = FeltyMessage(.stackConfirmed(
                calculatedValue: final.calculatedValue ?? 0,
                confidence: final.confidenceScore ?? 0
            )).render()
            self.phase = .settled
        } catch {
            self.lastError = error.localizedDescription
            self.phase = .cashingOut
        }
    }

    // MARK: - Disputes

    /// Dispute the calculated value. The Pit Boss (Connor) will
    /// review and finalize.
    func disputeCashout() async {
        guard let submission = latestSubmission else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let payload = StackSubmissionDispute(status: "disputed")
            try await supabase
                .from("stack_submissions")
                .update(payload)
                .eq("id", value: submission.id.uuidString)
                .execute()
            self.latestSubmission?.status = .disputed
            self.feltyMessage = FeltyMessage(.settlementDispute).render()
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    // MARK: - Reset

    /// Reset the view model for the next session.
    func reset() {
        phase = .idle
        latestSubmission = nil
        workingHand = 0
        feltyMessage = nil
        lastError = nil
    }
}

// MARK: - Supabase payload structs

/// Payload for inserting a new `transactions` row.
struct TransactionInsert: Encodable {
    let memberId: String
    let amount: Int
    let category: String
    let eventId: String
    let description: String

    enum CodingKeys: String, CodingKey {
        case memberId = "member_id"
        case amount
        case category
        case eventId = "event_id"
        case description
    }
}

/// Payload for disputing a `stack_submissions` row.
struct StackSubmissionDispute: Encodable {
    let status: String
}
