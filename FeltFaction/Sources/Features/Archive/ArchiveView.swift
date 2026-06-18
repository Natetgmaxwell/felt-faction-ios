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
    @State private var isLoading = true
    @State private var loadError: String?
    // 2026-06-18 v11: admin can create a new session
    // from the archive page. The sheet is gated on
    // the toolbar + button which is admin-only.
    @State private var showingCreateSession = false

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
                }
                .sheet(isPresented: $showingCreateSession) {
                    CreateSessionView()
                        .presentationDetents([.medium, .large])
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
        sessions = result
        isLoading = false
    }
}
