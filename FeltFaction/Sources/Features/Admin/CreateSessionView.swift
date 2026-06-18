import SwiftUI

/// Admin form to create a new session (event) for the
/// active season. Per the user's v11 design (2026-06-18):
/// "the admins should be able to create new session
/// from the archive page, with date & time, location,
/// numbers of seats (event capacity) etc."
///
/// **The form fields:**
/// 1. Date & time (combined `DatePicker`)
/// 2. Location (TextField, optional but recommended)
/// 3. Capacity (Stepper 2..50, the cap on RSVPs for
///    the event — matches the per-season `member_cap`
///    in v11's settings)
///
/// **The save path:**
/// The form calls `AppState.createEvent(...)` on
/// submit. The AppState method writes a new row to
/// the `events` table with `status: "planned"`. The
/// new event is then visible in the Archive (after
/// the admin settles it — v0 doesn't auto-show planned
/// events; the Archive query filters by status IN
/// ('settled', 'closed')).
///
/// **Admin-only access:**
/// The form is only reachable from the Archive's
/// toolbar `+` button, which is conditionally shown
/// when `appState.currentMember?.isAdmin == true`.
/// Non-admins never see the entry point.
///
/// **v0 limitations:**
/// - No theme field (the v1 plan's events table has
///   `theme` as nullable; the user's design didn't
///   ask for it; can be added in a follow-up)
/// - No broadcast field (v0 events don't have a
///   pre-broadcast — the admin's later "Start session"
///   button would be the trigger)
/// - No editing of existing events (the v1 plan has
///   UPDATE RLS; the iOS app would need an
///   `EditSessionView` for that — out of scope for v0)
struct CreateSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    // Form state
    @State private var date: Date = Date()
    @State private var location: String = ""
    @State private var capacity: Int = 12
    @State private var isSubmitting: Bool = false
    @State private var submitError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        "When",
                        selection: $date,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.compact)
                } header: {
                    Text("Date & time")
                }

                Section {
                    TextField("e.g., Nate's place", text: $location)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Location")
                } footer: {
                    Text("Where the table is set. Optional but recommended for the briefing card.")
                }

                Section {
                    Stepper(value: $capacity, in: 2...50) {
                        HStack {
                            Text("Seats")
                            Spacer()
                            Text("\(capacity)")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Capacity")
                } footer: {
                    Text("The cap on RSVPs for this session. Members can claim a seat up to this limit; once full, the waitlist opens.")
                }

                if let error = submitError {
                    Section {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New session")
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
    }

    private func submit() async {
        isSubmitting = true
        submitError = nil
        defer { isSubmitting = false }

        do {
            // CreateSessionView is admin-only (the
            // toolbar entry point is gated on isAdmin).
            // The session is created with status "planned"
            // — the admin can later settle it (v0.1
            // follow-up: an "End session" button on the
            // admin surface).
            _ = try await appState.createEvent(
                date: date,
                location: location.isEmpty ? nil : location,
                capacity: capacity
            )
            dismiss()
        } catch {
            submitError = error.localizedDescription
        }
    }
}
