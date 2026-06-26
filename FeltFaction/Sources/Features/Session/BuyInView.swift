import SwiftUI

/// Notification name: posted by BuyInView after a
/// successful withdraw. The BriefingView listens for
/// this and triggers the "chips dispensing" sequence
/// in the currentHandSection (the 5-chip animation +
/// the spring bounce on the working hand hero number).
/// 2026-06-18 v12.
extension Notification.Name {
    static let didWithdrawCredits = Notification.Name("didWithdrawCredits")
}

/// The buy-in / withdraw view. Members self-withdraw
/// from their net worth at session start (and any time
/// during the session for rebuys). The amount is
/// debited from `net_worth` and added to the working
/// hand (the chips on the table).
///
/// **v10 enforcement (2026-06-18):** view-level RSVP
/// gate. The Briefing tab has a button-level gate (the
/// "Buy In" button is disabled if the user hasn't RSVP'd),
/// but a defensive view-level check is here too — the
/// user can't bypass it via a stale Briefing state. If
/// the member isn't currently RSVP'd, the form is
/// replaced with a "RSVP first" message and the buy-in
/// write path is unreachable.
///
/// **v12 redesign (2026-06-18):** the view is now
/// camera-less. The camera is for the cash-out workflow
/// (verifying the chip stack at session end). The
/// buy-in / withdraw flow is numeric only. The form
/// is the canonical "withdraw more credits" surface
/// (per the user's v12 design: "users can withdrawn
/// more credits from there networth to play with too.
/// add playful and encouraging animations to the
/// withdraw/buyin process.").
struct BuyInView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: SessionViewModel
    @State private var amount: Double = 500
    @State private var isRSVPd = false
    @State private var isCheckingRSVP = true
    @Environment(\.dismiss) private var dismiss

    init(member: Member, session: Session, appState: AppState) {
        _viewModel = State(initialValue: SessionViewModel(
            member: member,
            session: session,
            appState: appState
        ))
    }

    var body: some View {
        Form {
            if isCheckingRSVP {
                Section {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Checking your RSVP…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if !isRSVPd {
                rsvpRequiredSection
            } else {
                buyInForm()
            }
        }
        .navigationTitle("Buy In")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // View-level RSVP gate. Runs once on appear.
            // 2026-06-18 build fix: viewModel.session is
            // Session? (optional, per SessionViewModel's
            // declaration at line 43 of SessionViewModel.swift).
            // The prior call 'viewModel.session.id' was a
            // type error — calling .id on an Optional binds
            // to SwiftUI's View.id modifier (the error read
            // 'Cannot convert value of type (ID) -> some
            // View to expected argument type UUID' because
            // the compiler tried to use the SwiftUI
            // modifier on the optional). The fix: unwrap
            // session before accessing .id. Combined into
            // the existing 'if let' chain so the body
            // doesn't run if either member.id or session
            // is nil.
            if let memberId = viewModel.member?.id,
               let session = viewModel.session {
                isRSVPd = await appState.isRSVPd(
                    eventId: session.id,
                    memberId: memberId
                )
            }
            isCheckingRSVP = false
        }
    }

    @ViewBuilder
    private var rsvpRequiredSection: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "ticket.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.gold)
                Text("RSVP first")
                    .font(.headline)
                Text("You need to claim your seat on the Briefing before you can buy in. The House doesn't accept walk-ons.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        } header: {
            Text("Buy-in locked")
        } footer: {
            Text("Close this view, tap RSVP on the Briefing, then return here.")
        }
    }

    @ViewBuilder
    private func buyInForm() -> some View {
        // 2026-06-18 v12: the buy-in form is the
        // canonical "withdraw more credits" surface
        // (per the user's design: "users can
        // withdrawn more credits from there
        // networth to play with too. add playful
        // and encouraging animations to the
        // withdraw/buyin process."). The form is
        // numeric only — NO camera. The camera is
        // for the cash-out workflow (verifying the
        // chip stack at session end).
        //
        // The playful animations:
        //   1. On confirm: a `.heavy` haptic burst
        //      (the tactile signal that the chips
        //      are dispensed)
        //   2. On dismiss-after-confirm: the parent
        //      briefing's currentHandSection shows
        //      a 5-chip "dispensing" sequence (chips
        //      appear one by one over 0.4s)
        //   3. The working hand hero number does a
        //      spring bounce when the new total
        //      lands (driven by the `.contentTransition
        //      (.numericText())` + `.animation(.spring())`
        //      on the parent briefing)
        Section {
            HStack {
                Text("Net worth")
                Spacer()
                // Per MICRO_INTERACTIONS.md Layer 0 +
                // P1 Beat 2: "the money must visibly
                // leave one bucket and land in another."
                // The numericText transition gives the
                // counter a roll; the chipSettle spring
                // makes the roll tight and gold-weighted
                // (Layer 0 codified house spring).
                Text("\(viewModel.member?.netWorth ?? 0) CC")
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(FeltMotion.chipSettle, value: viewModel.member?.netWorth)
            }
            HStack {
                Text("Working hand")
                Spacer()
                // Same treatment for the destination
                // bucket. After buy-in, workingHand
                // jumps up while netWorth drops; both
                // counters roll over chipSettle so the
                // eye reads the transfer as a single
                // motion, not two unrelated edits.
                Text("\(viewModel.workingHand) CC")
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(FeltMotion.chipSettle, value: viewModel.workingHand)
            }
        } header: {
            Text("Your balance")
        }

        Section {
            HStack {
                Text("Withdraw")
                Spacer()
                TextField("Amount", value: $amount, format: .number)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                    .frame(maxWidth: 100)
                Text("CC").foregroundStyle(.secondary)
            }
            Stepper("Quick: 500", value: $amount, in: 0...Double(viewModel.member?.netWorth ?? 0), step: 100)
                // P1 Beat 2: each step on the dial
                // fires a `tick` — the "chips
                // visually stack as the amount is
                // dialed" beat. The selection-style
                // haptic is intentionally subtle so
                // 50 quick-step presses don't fatigue
                // the wrist; the user should hear
                // the dial, not fight it.
                .onChange(of: amount) { _, _ in
                    FeltHaptics.shared.play(.tick)
                }
        } header: {
            Text("Amount")
        } footer: {
            Text("Deducted from net worth, added to your working hand. You can withdraw more anytime during the session.")
        }

        // P2 Layer 2 (MICRO_INTERACTIONS.md): the error
        // surface is now a `FeltyDenialBanner` instead of
        // a sterile `Text(error).foregroundStyle(.red)`
        // line. Every refusal is a House moment, never a
        // system alert. The banner fires the appropriate
        // haptic (`bust` for refusals, `loanWarning` for
        // insufficient-funds if the error carries enough
        // context to detect it — for v0.1 we route
        // through `FeltyDenialBanner.rsvpFailed` for the
        // generic case, since the buy-in flow surfaces
        // raw error strings from the server; the
        // insufficient-funds detection lives in
        // `SessionViewModel.buyIn` and would set a
        // structured error type in a future commit).
        if let error = viewModel.lastError {
            Section {
                FeltyDenialBanner(
                    message: error,
                    kind: .refusal,
                    onDismiss: nil
                )
            }
        }

        Section {
            Button {
                Task {
                    // P1 Beat 2: `cashConfirm` on confirm
                    // — the heavy, clean thunk that says
                    // "value is about to land." This is
                    // the moment the user has committed;
                    // the haptic carries the same weight
                    // as the rest of the buy-in animation
                    // (the parent briefing's 5-chip
                    // dispensing sequence + the two
                    // counter rolls above).
                    FeltHaptics.shared.play(.cashConfirm)
                    await viewModel.buyIn(amount: Int(amount))
                    if viewModel.lastError == nil {
                        // 2026-06-18 v12: trigger the
                        // parent briefing's "chips
                        // dispensing" sequence. The
                        // briefing's `load()` will
                        // pick up the new currentHand
                        // (with justWithdrew = true)
                        // and animate the 5-chip
                        // sequence in the
                        // currentHandSection.
                        NotificationCenter.default.post(
                            name: .didWithdrawCredits,
                            object: nil,
                            userInfo: ["amount": Int(amount)]
                        )
                        dismiss()
                    }
                }
            } label: {
                if viewModel.isSubmitting {
                    HStack { ProgressView().controlSize(.small); Text("Dispensing…") }
                } else {
                    Label("Confirm Withdraw", systemImage: "plus.circle.fill")
                }
            }
            .disabled(viewModel.isSubmitting || amount <= 0)
            .frame(maxWidth: .infinity)
        }

        if let message = viewModel.feltyMessage {
            Section {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.gold)
                    .padding(.vertical, 4)
            } header: {
                Text("Felty")
            }
        }
    }
}
