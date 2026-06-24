import SwiftUI

/// 2026-06-18 v12: admin form to create a new season.
/// Per the user's v12 design: "I can't see any the UI
/// for creating a new season (for the admins) in the
/// settings panel."
///
/// **The form fields:**
/// 1. Number (Stepper 1..100)
/// 2. Name (TextField, optional — defaults to
///    "Season N")
/// 3. Length (Picker with the 3 v11 presets —
///    Quarterly / Biannually / Annually)
/// 4. Starting chip allocation (TextField, integer)
///
/// **The save path:**
/// The form calls `AppState.createSeason(...)` on
/// submit. The AppState method writes a new row to
/// the `seasons` table with `status: "pending"`. The
/// admin can then use the existing "Set active season"
/// picker to activate the new season.
///
/// **Admin-only access:**
/// The form is only reachable from the Settings →
/// Admin section, which is conditionally shown when
/// `appState.currentMember?.isAdmin == true`. Non-
/// admins never see the entry point.
///
/// **v0 limitations:**
/// - No "activate on create" toggle. The new season
///   is always created with `status: "pending"`. The
///   admin must then use the "Set active season" picker
///   to mark it active. A v0.1 follow-up could add a
///   "create and activate" toggle.
/// - No "clone from existing season" button. The
///   admin starts from scratch each time. A v0.1
///   follow-up could add a "duplicate settings from
///   S1" workflow.
/// - No end-date / start-date picker. The season's
///   `start_at` is the moment of creation (set by
///   Supabase's `created_at`); the end is `start_at +
///   length_days`. A v0.1 follow-up could let the
///   admin pick a custom start date.
struct NewSeasonView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var number: Int = 1
    @State private var name: String = ""
    @State private var lengthDays: Int = 90 // Quarterly default
    // 2026-06-24: default to the ACTIVE season's
    // startingChipAllocation instead of hardcoded 1000.
    // Per user signal: "the starting bank balance
    // is 1000cc for some reason. this is meant to
    // be the custom about set for the current
    // season". The admin's NEW-SEASON form
    // should pre-fill with the current season's
    // value so consecutive seasons stay consistent
    // (or the admin can override).
    // 2026-06-24: default to 1000 (sensible
    // fallback). The body's .onAppear hook
    // syncs from appState.activeSeason
    // when the view appears (AppState is
    // @Environment-injected, not a singleton,
    // so init() can't read it — the environment
    // isn't available yet at init time).
    @State private var startingChipAllocation: Int = 1000
    @State private var isSubmitting = false
    @State private var submitError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $number, in: 1...100) {
                        HStack {
                            Text("Season number")
                            Spacer()
                            Text("\(number)")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Number")
                } footer: {
                    Text("A unique number across seasons. Used as the v0 display name (e.g. 'S1', 'S2') and the SortOrder in the standings view.")
                }

                Section {
                    TextField("Season name (optional)", text: $name)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Name")
                } footer: {
                    Text("Optional. Defaults to 'Season N' where N is the number.")
                }

                Section {
                    Picker("Length", selection: $lengthDays) {
                        Text("Quarterly (90 days)").tag(90)
                        Text("Biannually (180 days)").tag(180)
                        Text("Annually (365 days)").tag(365)
                    }
                    .pickerStyle(.menu)
                } header: {
                    Text("Length")
                } footer: {
                    Text("How long the season runs. Affects the season calendar (end date = start + length), the standings reset, and the badge award at season close.")
                }

                Section {
                    TextField(
                        "Starting chips",
                        value: $startingChipAllocation,
                        format: .number
                    )
                    .keyboardType(.numberPad)
                } header: {
                    Text("Starting chip allocation")
                } footer: {
                    Text("Each member gets this amount when the season opens (or when a new member joins). Changes to this apply to FUTURE member additions, not retroactively to existing members' net worth.")
                }

                if let error = submitError {
                    Section {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New season")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .tint(.gold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Create").fontWeight(.semibold)
                        }
                    }
                    .disabled(isSubmitting)
                    .tint(.gold)
                }
            }
        }
        .tint(.gold)
        // 2026-06-24: when the view first appears,
        // sync startingChipAllocation from the
        // active season (loaded by AppState's
        // refreshAuth + loadAllSeasons). If the
        // admin then edits the value, their edit
        // is preserved (we only overwrite if the
        // state hasn't been touched — but @State
        // defaults are static, so this is safe to
        // run once on appear).
        // 2026-06-24: use .onChange(of: appState.activeSeason)
        // to handle the race between view appearance
        // and the async loadActiveSeason(). The prior
        // .onAppear fired once when the modal opened,
        // but appState.activeSeason may still be nil
        // at that moment (refreshAuth is an async Task
        // in AppState.init). .onChange fires whenever
        // activeSeason transitions from nil to a
        // Season (or from one Season to another),
        // so the field syncs reliably.
        .onChange(of: appState.activeSeason) { _, newSeason in
            if let active = newSeason {
                startingChipAllocation = active.startingChipAllocation
            }
        }
        // Keep the .onAppear as a fallback for the
        // case where activeSeason is already loaded
        // by the time the view appears (cached state).
        .onAppear {
            if let active = appState.activeSeason {
                startingChipAllocation = active.startingChipAllocation
            }
        }
    }

    private func submit() async {
        isSubmitting = true
        submitError = nil
        defer { isSubmitting = false }

        do {
            try await appState.createSeason(
                number: number,
                name: name.isEmpty ? nil : name,
                lengthDays: lengthDays,
                startingChipAllocation: startingChipAllocation
            )
            dismiss()
        } catch {
            submitError = error.localizedDescription
        }
    }
}
