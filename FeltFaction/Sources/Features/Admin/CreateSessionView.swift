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
/// the `events` table with `status: "planned"` via
/// the `create_event` RPC (migration 20260622_0003).
///
/// After the RPC succeeds, the form calls
/// `AppState.loadActiveSession()` to re-fetch the
/// upcoming events list — `loadActiveSession()` filters
/// on `status IN ('planned', 'active', 'settling')` AND
/// `date <= now + 24h`, so the freshly-created event
/// lands in `appState.activeSession`. SwiftUI's
/// `@Observable` propagates the change to BriefingView
/// (which is bound to `appState.activeSession` from
/// `MainTabView`), and BriefingView's
/// `.task(id: session?.id) { await load() }` re-fires
/// the attendance query for the new event's id.
///
/// 2026-06-30: prior to this fix, CreateSessionView
/// dismissed immediately after `createEvent(...)` and
/// never reloaded `activeSession`. The new event landed
/// in the DB but BriefingView kept showing the prior
/// `activeSession` (a stale seat-claim session, often
/// `nil` if the admin hadn't claimed a seat anywhere).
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
            // Reload activeSession so BriefingView
            // (bound to appState.activeSession in
            // MainTabView) re-fetches with the new
            // event as its session parameter. Without
            // this, the new event lands in the DB but
            // BriefingView keeps showing whatever
            // activeSession held before (often a stale
            // seat-claim session, or nil if no seat
            // had been claimed anywhere).
            //
            // 2026-06-30: the modal-dismissal race fix.
            // SwiftUI's @Observable mutation propagation
            // to BriefingView is async (one runloop cycle);
            // calling dismiss() synchronously immediately
            // after the reload causes the sheet to tear
            // down before the @Observable update reaches
            // MainTabView, so BriefingView's
            // .task(id: session?.id) never re-fires. Per
            // references/view-bundled-events-trap.md:
            // schedule the dismiss on a fresh Task AFTER
            // the reload returns + a 300ms grace (covers
            // SwiftUI's view-bundle diff/paint cycle). The
            // reload result IS captured by the await; the
            // Task wrapper only defers dismiss().
            await appState.loadActiveSession()
            Task { @MainActor in
                // 300ms: long enough for SwiftUI's
                // MainTabView body re-render + BriefingView's
                // .task(id: session?.id) re-firing + the
                // attendance query's first network round-trip
                // to dispatch; short enough that the user
                // doesn't notice the modal linger.
                try? await Task.sleep(nanoseconds: 300_000_000)
                dismiss()
            }
        } catch {
            submitError = error.localizedDescription
        }
    }
}
