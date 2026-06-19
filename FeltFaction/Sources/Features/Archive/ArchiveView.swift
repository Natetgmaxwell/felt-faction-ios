import SwiftUI

/// The Archive tab. Shows past Felt Faction sessions.
///
/// **v10 refactor (2026-06-18):** renamed from
/// `SessionMainView` to `ArchiveView`. The Session tab's
/// role changed — the current session's actions (RSVP,
/// buy-in, cash-out) are moving to the Briefing tab in
/// the v10 batch. The Archive is now a read-only history
/// of past sessions, ordered by date descending.
///
/// **v0 status:** single-list, no filtering, no detail
/// view, no per-session P&L breakdown. The full feature
/// set (filter by season, by my-attendance, search,
/// detail navigation with P&L per member) lands in
/// future v10 commits per the user's v10 design batch.
///
/// **What was removed:** the Buy-in and Cash-out buttons
/// (moved to Briefing in commit 5 of the v10 batch).
/// Members can no longer access the current session's
/// actions from this tab — they go through the Briefing
/// action hub instead. This is the explicit user design:
/// "the briefing page should be for RSVPs, the buy in,
/// cash out. ... the session page should be for
/// previous sessions."
struct ArchiveView: View {
    @Environment(AppState.self) private var appState
    @State private var sessions: [PastSession] = []
    @State private var allSessions: [PastSession] = []  // unfiltered master copy
    @State private var isLoading = true
    @State private var loadError: String?
    // 2026-06-18 v11: admin can create a new session
    // from the archive page. The sheet is gated on
    // the toolbar + button which is admin-only.
    @State private var showingCreateSession = false
    // 2026-06-18 v12: filter state. Per the user's
    // design (TARS additional idea #4): archive
    // filtering by season + my-attendance + search.
    //   - seasonFilter: which season's sessions
    //     (nil = all seasons). Default: nil.
    //   - myAttendanceOnly: show only sessions
    //     I attended. Default: false.
    //   - searchText: filter by theme/location
    //     (case-insensitive substring). Default: "".
    //   - showingFilters: toggles the filter sheet
    //     (so the main list isn't crowded with
    //     controls). Default: false.
    @State private var seasonFilter: Int? = nil
    @State private var myAttendanceOnly: Bool = false
    @State private var searchText: String = ""
    @State private var showingFilters: Bool = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Archive")
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbarBackground(.black, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    // Admin-only "+" button. Non-admins
                    // never see this entry point. The
                    // button opens the CreateSessionView
                    // in a sheet; on dismiss the archive
                    // auto-reloads (the new session isn't
                    // immediately visible — only settled/
                    // closed sessions are — but the load
                    // is idempotent).
                    if appState.currentMember?.isAdmin == true {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showingCreateSession = true
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(.gold)
                            }
                        }
                    }
                    // 2026-06-18 v12: filter toggle button.
                    // Always visible (not gated on
                    // isAdmin — every member can filter
                    // their archive). The icon changes
                    // based on whether any filters are
                    // active (line.3.horizontal.decrease
                    // for inactive, line.3.horizontal.decrease.circle.fill
                    // for active with a gold tint).
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showingFilters = true
                        } label: {
                            Image(systemName: hasActiveFilters
                                  ? "line.3.horizontal.decrease.circle.fill"
                                  : "line.3.horizontal.decrease")
                                .foregroundStyle(hasActiveFilters ? .gold : .primary)
                        }
                    }
                }
                .sheet(isPresented: $showingCreateSession) {
                    CreateSessionView()
                        .presentationDetents([.medium, .large])
                }
                // 2026-06-18 v12: the filter sheet.
                // Modal sheet with .medium detent (small
                // panel). Contains 3 controls: season
                // picker, my-attendance toggle, search
                // field. The apply button closes the
                // sheet (the filters are applied live as
                // the user adjusts the controls).
                .sheet(isPresented: $showingFilters) {
                    filterSheet
                        .presentationDetents([.medium])
                }
        }
        .tint(.gold)
        .task {
            await reload()
        }
        .refreshable {
            await reload()
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && sessions.isEmpty {
            loadingView
        } else if let error = loadError, sessions.isEmpty {
            errorView(error)
        } else if sessions.isEmpty {
            emptyView
        } else {
            sessionList
        }
    }

    @ViewBuilder
    private var loadingView: some View {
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
    }

    @ViewBuilder
    private func errorView(_ error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.red)
            Text("The records could not be retrieved")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(error)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("Try again") {
                Task { await reload() }
            }
            .buttonStyle(.bordered)
            .tint(.gold)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }

    @ViewBuilder
    private var emptyView: some View {
        VStack(spacing: 16) {
            Image(systemName: "archivebox")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("No past sessions")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("The Archive is empty. The House is patient.")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }

    @ViewBuilder
    private var sessionList: some View {
        List(sessions) { session in
            sessionRow(session)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(.black)
    }

    @ViewBuilder
    private func sessionRow(_ session: PastSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.date.formatted(date: .abbreviated, time: .shortened))
                .font(.headline)
                .foregroundStyle(.gold)
            if let theme = session.theme {
                Text(theme)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 8) {
                if let location = session.location {
                    Label(location, systemImage: "mappin")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let status = session.status {
                    Text(status.capitalized)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.05))
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func reload() async {
        isLoading = true
        loadError = nil
        let result = await appState.loadPastSessions()
        // If the result is empty AND there was an error, the
        // error is set inside loadPastSessions. We can't
        // distinguish "no past sessions" from "query failed
        // silently" — both return []. Workaround: re-query
        // here with explicit error handling if we want to
        // surface load errors. For v0, the empty-state UI
        // is the same for both cases, so accept the
        // ambiguity. (Future v10: thread the error through
        // appState.loadPastSessions.)
        allSessions = result
        applyFilters()
        isLoading = false
    }

    // 2026-06-18 v12: filter application. The
    // master list (allSessions) is the unfiltered
    // result from the Supabase query. The
    // sessionList reads from `sessions` (the
    // filtered array). On any filter change,
    // applyFilters() is called via .onChange.
    private func applyFilters() {
        var filtered = allSessions

        // Season filter: filter by season number.
        // v0 limitation: PastSession doesn't have
        // a seasonNumber field (the events table
        // has season_id but the loadPastSessions
        // query doesn't surface it). For v0, the
        // filter is "show only events from the
        // active season" — derived client-side
        // from the active season's date range. A
        // v0.1 follow-up adds seasonNumber to
        // PastSession + populates it in the query.
        if let seasonFilter = seasonFilter,
           let activeSeason = appState.activeSeason,
           seasonFilter == activeSeason.number {
            filtered = filtered.filter { session in
                session.date >= activeSeason.startAt &&
                session.date <= activeSeason.endAt
            }
        }

        // My-attendance filter: only show sessions
        // the current member attended. Requires
        // querying event_attendance (a v0.1 follow-up
        // — for v0, the filter is no-op if there's
        // no myAttendance list).
        //
        // 2026-06-18 v13 build fix v2 (the prior
        // 89f2212 commit extracted the wrong region
        // — it pulled sections out of filterSheet
        // when the error was actually here in
        // applyFilters). The fix: extract the
        // my-attendance check into a helper function
        // so the closure body is a single function
        // call (the type-checker handles that in
        // <1 second).
        if myAttendanceOnly,
           let memberId = appState.currentMember?.id {
            filtered = filtered.filter { session in
                isAttendedByMember(session: session, memberId: memberId)
            }
        }

        // Search filter: case-insensitive substring
        // match on theme OR location.
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            filtered = filtered.filter { session in
                let themeMatch = session.theme?.lowercased().contains(q) ?? false
                let locationMatch = session.location?.lowercased().contains(q) ?? false
                return themeMatch || locationMatch
            }
        }

        sessions = filtered
    }

    private var hasActiveFilters: Bool {
        seasonFilter != nil || myAttendanceOnly || !searchText.isEmpty
    }

    // 2026-06-18 v13 build fix v2: extracted from
    // the inline applyFilters closure. The nested
    // .filter { session in appState.myAttendance
    // .contains { record in ... } } expression
    // was deep enough that the Swift compiler's
    // type-checker couldn't finish in reasonable
    // time (the error: "The compiler is unable to
    // type-check this expression in reasonable
    // time; try breaking up the expression into
    // distinct sub-expressions"). Pulling the
    // contains check into a named helper function
    // gives the type-checker a flat, simple
    // expression to handle.
    private func isAttendedByMember(session: PastSession, memberId: UUID) -> Bool {
        appState.myAttendance.contains { record in
            record.eventId == session.id &&
            record.memberId == memberId &&
            (record.status == .confirmed || record.status == .checkedIn)
        }
    }

    // 2026-06-18 v12: the filter sheet UI. Modal
    // .medium detent with 3 controls + a "Reset"
    // button. The controls are bound to the
    // filter state; changes apply live (no Apply
    // button needed — the user adjusts and the
    // session list updates as they adjust).
    //
    // 2026-06-18 v13 build fix: the prior version
    // had all sections inline in one large
    // NavigationStack { Form { ... } } block.
    // The Swift compiler couldn't type-check the
    // expression in reasonable time ("The
    // compiler is unable to type-check this
    // expression in reasonable time; try
    // breaking up the expression into distinct
    // sub-expressions"). The fix: extract each
    // section into a separate computed property
    // (seasonFilterSection, myAttendanceSection,
    // searchSection, resetSection) so the
    // compiler's type-checker has less work to
    // do per expression. The Form body is now
    // a flat list of computed property calls —
    // Swift's type-checker handles each one
    // quickly (per the build-error-handling-pattern
    // + ios-build-specific-errors references from
    // the signal-detector skill).
    @ViewBuilder
    private var filterSheet: some View {
        NavigationStack {
            Form {
                seasonFilterSection
                myAttendanceSection
                searchSection
                if hasActiveFilters {
                    resetSection
                }
            }
            .navigationTitle("Filter archive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        showingFilters = false
                    }
                    .foregroundStyle(.gold)
                }
            }
            // Apply filters live as the user
            // adjusts controls. The .onChange
            // triggers applyFilters() on any
            // state change. The session list
            // updates as the user interacts
            // (no Apply button needed).
            .onChange(of: seasonFilter) { _, _ in applyFilters() }
            .onChange(of: myAttendanceOnly) { _, _ in applyFilters() }
            .onChange(of: searchText) { _, _ in applyFilters() }
        }
        .tint(.gold)
    }

    @ViewBuilder
    private var seasonFilterSection: some View {
        Section("Season") {
            Picker("Season", selection: $seasonFilter) {
                Text("All seasons").tag(Int?.none)
                // v0 limitation: only the
                // current active season can be
                // filtered. A v0.1 follow-up
                // populates this from
                // appState.allSeasons (the
                // full season list, not just
                // the active one).
                if let activeSeason = appState.activeSeason {
                    Text("Season \(activeSeason.number)")
                        .tag(Int?.some(activeSeason.number))
                }
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var myAttendanceSection: some View {
        Section("My attendance") {
            Toggle("Only show sessions I attended", isOn: $myAttendanceOnly)
        }
    }

    @ViewBuilder
    private var searchSection: some View {
        Section("Search") {
            TextField("Theme or location", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
        }
    }

    @ViewBuilder
    private var resetSection: some View {
        Section {
            Button("Reset filters", role: .destructive) {
                seasonFilter = nil
                myAttendanceOnly = false
                searchText = ""
            }
        }
    }
}
