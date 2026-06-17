import SwiftUI

/// The buy-in view. Members self-buy-in at session start.
/// The amount is debited from `net_worth` and added to
/// `current_working_hand` (the chips on the table).
struct BuyInView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: SessionViewModel
    @State private var amount: Double = 500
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
        .navigationTitle("Buy In")
        .navigationBarTitleDisplayMode(.inline)
    }
}
