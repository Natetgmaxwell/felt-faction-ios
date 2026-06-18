import SwiftUI

/// The buy-in view. Members self-buy-in at session start.
/// The amount is debited from `net_worth` and added to
/// `current_working_hand` (the chips on the table).
///
/// **v10 enforcement (2026-06-18):** view-level RSVP
/// gate. The Briefing tab has a button-level gate (the
/// "Buy In" button is disabled if the user hasn't RSVP'd),
/// but a defensive view-level check is here too — the
/// user can't bypass it via a stale Briefing state. If
/// the member isn't currently RSVP'd, the form is
/// replaced with a "RSVP first" message and the buy-in
/// write path is unreachable.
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
                buyInForm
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
    private var buyInForm: some View {
        Section {
            HStack {
                Text("Net worth")
                Spacer()
                Text("\(viewModel.member?.netWorth ?? 0) CC")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Working hand")
                Spacer()
                Text("\(viewModel.workingHand) CC")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Your balance")
        }

        Section {
            HStack {
                Text("Buy in")
                Spacer()
                TextField("Amount", value: $amount, format: .number)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                    .frame(maxWidth: 100)
                Text("CC").foregroundStyle(.secondary)
            }
            Stepper("Quick: 500", value: $amount, in: 0...Double(viewModel.member?.netWorth ?? 0), step: 100)
        } header: {
            Text("Amount")
        } footer: {
            Text("Deducted from net worth, added to your working hand. You can rebuy from net worth anytime during the session.")
        }

        if let error = viewModel.lastError {
            Section {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }

        Section {
            Button {
                Task {
                    await viewModel.buyIn(amount: Int(amount))
                    if viewModel.lastError == nil {
                        dismiss()
                    }
                }
            } label: {
                if viewModel.isSubmitting {
                    HStack { ProgressView().controlSize(.small); Text("Confirming…") }
                } else {
                    Label("Confirm Buy-In", systemImage: "checkmark.circle")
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
