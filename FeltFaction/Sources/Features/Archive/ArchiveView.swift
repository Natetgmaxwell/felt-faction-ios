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
///
/// **2026-06-18 v13 cascade rewrite (this commit):**
/// the prior commits (89f2212 + 45c79f1) extracted
/// filterSheet sections and the my-attendance check
/// into helpers, but the Swift type-checker kept
/// timing out at the next-deep expression. Per the
/// signal-detector skill's first-attempt-bug-cascade-
/// pattern reference ("After 3 follow-up patches, the
/// cumulative change has been re-touched 4 times — the
/// chance of the final state matching the original
/// intent is lower than a clean rewrite"), this file
/// is rewritten from scratch with ALL 3 filter closure
/// bodies reduced to single function calls.
/// Per the reference: "prefer write_file for any change
/// that touches more than 2 sections of a file."
struct ArchiveView: View {
    @Environment(AppState.self) private var appState
    @State private var sessions: [PastSession] = []
    @State private var allSessions: [PastSession] = []
    // 2026-06-18 v13 build fix v7: local cache for
    // the current member's attendance rows. Loaded
    // via appState.loadMyAttendance(memberId:) in
    // reload() (parallel with loadPastSessions). The
    // my-attendance filter in applyFilters() reads
    // this array directly (no appState.X property
    // needed). The v12 commit's filter referenced
    // `appState.myAttendance` which didn't exist
    // — that was the v0 limitation. v13 surfaces
    // the data so the filter works end-to-end.
    @State private var myAttendance: [EventAttendance] = []  // 2026-06-18 v13: removed stray "/ 100" artifact
    @State private var isLoading = true
    @State private var loadError: String?
    // 2026-06-18 v11: admin can create a new session
    // from the archive page. The sheet is gated on
    // the toolbar + button which is admin-only.
    @State private var showingCreateSession = false
    // 2026-06-18 v12: filter state. Per the user's
    // design (TARS additional idea #4): archive
    // filtering by season + my-attendance + search.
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
                    // The icon changes based on whether
                    // any filters are active.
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

    // MARK: - View state machine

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

    // MARK: - Data loading + filtering

    private func reload() async {
        isLoading = true
        loadError = nil
        // 2026-06-18 v13 build fix v7: parallel-load
        // both the past sessions list AND the current
        // member's attendance. The async let syntax
        // runs both queries concurrently (per the
        // signal-detector skill's swift-task-async-
        // gotchas reference + the existing codebase
        // pattern in loadAttendanceCounts).
        async let sessionsTask = appState.loadPastSessions()
        if let memberId = appState.currentMember?.id {
            async let attendanceTask = appState.loadMyAttendance(memberId: memberId)
            // Await both. Sequential await on the result
            // (NOT on the queries themselves — those
            // already ran in parallel).
            let (sessionsResult, attendanceResult) = await (sessionsTask, attendanceTask)
            allSessions = sessionsResult
            myAttendance = attendanceResult
        } else {
            // Not signed in: no attendance to filter by.
            allSessions = await sessionsTask
            myAttendance = []
        }
        applyFilters()
        isLoading = false
    }

    // 2026-06-18 v12: filter application. The
    // master list (allSessions) is the unfiltered
    // result from the Supabase query. Each .filter
    // closure body is a SINGLE function call (per
    // the v13 cascade rewrite) — the type-checker
    // handles each one in <1 second.
    private func applyFilters() {
        var filtered = allSessions

        // Season filter: filter by season number.
        // v0 limitation: PastSession doesn't have
        // a seasonNumber field; we use the active
        // season's date range client-side.
        if let seasonFilter = seasonFilter,
           let activeSeason = appState.activeSeason,
           seasonFilter == activeSeason.number {
            filtered = filtered.filter { session in
                isInActiveSeason(session: session, activeSeason: activeSeason)
            }
        }

        // My-attendance filter: only show sessions
        // the current member attended.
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
                matchesSearch(session: session, query: q)
            }
        }

        sessions = filtered
    }

    private var hasActiveFilters: Bool {
        seasonFilter != nil || myAttendanceOnly || !searchText.isEmpty
    }

    // MARK: - Filter predicate helpers
    //
    // 2026-06-18 v13 cascade rewrite: extracted per
    // the signal-detector skill's
    // first-attempt-bug-cascade-pattern reference.
    // Each .filter closure body is now a single
    // function call (flat expression). The prior
    // pattern of extracting one helper at a time
    // just moved the type-checker timeout to the
    // next-deep expression. The fix is to extract
    // EVERYTHING that could be deep, in one pass.

    private func isInActiveSeason(session: PastSession, activeSeason: Season) -> Bool {
        session.date >= activeSeason.startAt &&
        session.date <= activeSeason.endAt
    }

    private func isAttendedByMember(session: PastSession, memberId: UUID) -> Bool {
        // 2026-06-18 v13 build fix v7: the
        // my-attendance data is now a local @State
        // (loaded in reload()), not a property on
        // AppState. The previous reference to
        // `appState.myAttendance` was the source of
        // the `Value of type 'AppState' has no
        // member 'myAttendance'` build error.
        myAttendance.contains { record in
            isMyAttendanceRecord(record: record, sessionId: session.id, memberId: memberId)
        }
    }

    private func isMyAttendanceRecord(record: EventAttendance, sessionId: UUID, memberId: UUID) -> Bool {
        record.eventId == sessionId &&
        record.memberId == memberId &&
        (record.status == .confirmed || record.status == .checkedIn)
    }

    private func matchesSearch(session: PastSession, query: String) -> Bool {
        let themeMatch = session.theme?.lowercased().contains(query) ?? false
        let locationMatch = session.location?.lowercased().contains(query) ?? false
        return themeMatch || locationMatch
    }

    // MARK: - Filter sheet UI
    //
    // 2026-06-18 v13: the Form body is a flat list
    // of computed property calls (per the v13 build
    // fix to break up the type-checker timeout in the
    // filterSheet itself). Each computed property is
    // a single Section, so the type-checker handles
    // each in <1 second.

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
