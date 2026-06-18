import SwiftUI

/// 2026-06-18 v12: the admin's "House ledger" — a
/// chronological transaction log of every buy-in /
/// rebuy for the active session. The admin uses
/// this to dispense the right number of chips to
/// each user at the start of the session.
///
/// Per the user's v12 design: "the admin should be
/// able to see and amounts that all the users have
/// withdrawn, so that we can give them the required
/// chips to begin the session." And: "to the admins
/// it is shown as seperate trasnactions so the admins
/// can keep track of the withdraws and make sure
/// they are despencing the correct amount."
///
/// **The data shape (per Q1 confirmation):**
/// The user view of the "withdrawn" metric is a
/// rolled-up sum (one number per user). The admin
/// view is the OPPOSITE — every individual
/// transaction is shown, with timestamp + member
/// name + amount. The admin can replay the session
/// chronologically and dispense the right chips.
///
/// **The v0.1 follow-ups:**
/// - Filter by category (buy_in only, rebuy only)
/// - Filter by member
/// - Export to CSV (the admin's "chip dispense" sheet)
struct WithdrawalLedgerView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [WithdrawalLedgerEntry] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Withdrawal ledger")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbarBackground(.black, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                            .tint(.gold)
                    }
                }
        }
        .tint(.gold)
        .task {
            await reload()
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.gold)
                Text("The House is consulting the records…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        } else if entries.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "tray")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("No withdrawals yet")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("The House is patient. Once members withdraw credits for the session, you'll see them here.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        } else {
            List {
                Section {
                    ForEach(entries) { entry in
                        ledgerRow(entry)
                    }
                } header: {
                    HStack {
                        Text("\(entries.count) withdrawals")
                        Spacer()
                        Text("Total: \(totalInPlay) CC")
                            .foregroundStyle(.gold)
                            .monospacedDigit()
                    }
                } footer: {
                    Text("Chronological order. The admin can replay the session and dispense the right chips to each user.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(.black)
        }
    }

    @ViewBuilder
    private func ledgerRow(_ entry: WithdrawalLedgerEntry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.memberName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Text(entry.createdAt.formatted(date: .omitted, time: .shortened))
                    if entry.category == "rebuy" {
                        Text("·")
                        Text("rebuy")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(entry.amount) CC")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.gold)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }

    private var totalInPlay: Int {
        entries.reduce(0) { $0 + $1.amount }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        // 2026-06-18 v12 build fix: the prior
        // version had a `do/catch` block, but
        // `AppState.loadWithdrawalLedger` is
        // NOT marked `throws` — it returns
        // `[WithdrawalLedgerEntry]` and
        // handles Supabase errors internally
        // (returns `[]` on failure with a
        // print statement). The `catch` block
        // was unreachable, hence the compiler
        // error: "'catch' block is unreachable
        // because no errors are thrown in 'do'
        // block". Fix: call the function
        // directly, no do/catch. Errors are
        // surfaced via the empty-state UI
        // (the view shows "No withdrawals yet"
        // when the array is empty — same
        // graceful degradation as before).
        guard let eventId = appState.activeSession?.id else {
            entries = []
            return
        }
        entries = await appState.loadWithdrawalLedger(eventId: eventId)
    }
}

/// 2026-06-18 v12: a single withdrawal entry in the
/// admin's ledger. The data is the raw transaction
/// (not a per-member rollup) so the admin can see
/// each withdraw separately.
struct WithdrawalLedgerEntry: Identifiable, Hashable {
    let id: UUID
    let memberName: String
    let amount: Int
    let createdAt: Date
    let category: String
}
