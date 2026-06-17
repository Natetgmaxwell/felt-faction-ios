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
///
/// **`@MainActor` because the VM mutates `AppState` (also
/// `@MainActor`) in `buyIn(amount:)` to propagate the new
/// working hand + net worth to every other view. Without
/// `@MainActor`, the `await` after the Supabase call would
/// resume on a non-MainActor executor and the AppState
/// mutation would crash with "Modifying state during view
/// update." The `@MainActor` annotation keeps the awaits
/// inside buyIn() MainActor-isolated, which is what the
/// SwiftUI view observability contract requires.**
@Observable
@MainActor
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
    /// Mirrors `member.currentWorkingHand` after each buy-in/rebuy;
    /// kept as a local copy for fast UI access in the BuyInView.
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

    /// Optional reference to the global app state. When set, the
    /// VM propagates member changes (working hand, net worth)
    /// after a buy-in so every tab/view that reads
    /// `appState.currentMember.currentWorkingHand` re-renders.
    /// `weak` to avoid a retain cycle: the VM is owned by the
    /// view, the view is owned by the app's WindowGroup, the
    /// AppState is owned by the app. The view -> VM -> appState
    /// chain would otherwise pin the appState alive past the
    /// view's lifetime.
    private weak var appState: AppState?

    init(
        member: Member? = nil,
        session: Session? = nil,
        supabase: SupabaseClient = AppSupabase.client,
        appState: AppState? = nil
    ) {
        self.member = member
        self.session = session
        self.supabase = supabase
        self.stackService = StackSubmissionService(client: supabase)
        self.appState = appState
        self.workingHand = member?.currentWorkingHand ?? 0
    }

    // MARK: - Buy-in

    /// Self buy-in. Three writes happen in sequence:
    ///  1. Insert a `transactions` row with category 'buy_in' —
    ///     the audit log
    ///  2. Update the `members` row: `current_working_hand +=
    ///     amount`, `net_worth -= amount` — so every other view
    ///     that reads `member.currentWorkingHand` sees the new
    ///     value (SessionMainView, StandingsView, LiveSettlement
    ///     board, etc.)
    ///  3. Propagate the new member to `appState.currentMember`
    ///     so SwiftUI re-renders every observer
    ///
    /// The local `workingHand` is updated for the BuyInView's
    /// own display. The local `member` is mutated in place so
    /// the view's "Net worth" / "Working hand" rows also update
    /// before dismiss.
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
            // 1. Insert the transaction (audit log)
            let payload = TransactionInsert(
                memberId: member.id.uuidString,
                amount: -amount,
                category: "buy_in",
                eventId: session.id.uuidString,
                description: "Self buy-in"
            )
            try await supabase.from("transactions").insert(payload).execute()

            // 2. Update the member row: working hand + amount,
            //    net worth - amount. The buy-in debits net worth
            //    (the persistent season balance) and credits the
            //    working hand (the chips on the table).
            let newWorkingHand = (member.currentWorkingHand ?? 0) + amount
            let newNetWorth = (member.netWorth ?? 0) - amount
            let memberUpdate = MemberWorkingHandUpdate(
                currentWorkingHand: newWorkingHand,
                netWorth: newNetWorth
            )
            try await supabase
                .from("members")
                .update(memberUpdate)
                .eq("id", value: member.id.uuidString)
                .execute()

            // 3. Propagate to local VM state. Mutate the struct's
            //    var fields in place — `Member` is a value type
            //    but the `var member` property on the @Observable
            //    VM is what the views observe.
            self.member?.currentWorkingHand = newWorkingHand
            self.member?.netWorth = newNetWorth
            self.workingHand = newWorkingHand

            // 4. Propagate to AppState so every other view that
            //    reads `currentMember.currentWorkingHand`
            //    (SessionMainView, StandingsView,
            //    LiveSettlementBoard) re-renders with the new
            //    value.
            if let appState = self.appState,
               appState.currentMember?.id == member.id {
                appState.currentMember?.currentWorkingHand = newWorkingHand
                appState.currentMember?.netWorth = newNetWorth
            }

            // 5. Surface the Felty voice confirmation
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

/// Payload for updating a `members` row after a buy-in/rebuy.
/// The two columns touched:
/// - `current_working_hand` — the chips on the table, increments
///   by the buy-in amount
/// - `net_worth` — the persistent season balance, decrements
///   by the buy-in amount (the buy-in is a net-worth debit +
///   working-hand credit, atomic from the member's perspective)
///
/// **Why a focused payload, not a full upsert:** the existing
/// `MemberUpsert` (in AuthService.swift) writes 14 columns. The
/// buy-in only touches 2. Writing a focused payload is safer
/// (no risk of overwriting a concurrent update to another
/// column) and faster (smaller wire payload).
struct MemberWorkingHandUpdate: Encodable {
    let currentWorkingHand: Int
    let netWorth: Int

    enum CodingKeys: String, CodingKey {
        case currentWorkingHand = "current_working_hand"
        case netWorth = "net_worth"
    }
}
