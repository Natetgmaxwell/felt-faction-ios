import SwiftUI
import UIKit

/// The Briefing content view. When a member taps a "The House
/// calls" push, the app deep-links here. Shows the upcoming
/// session's theme, who's confirmed, and the directives (the
/// "presence over pacing" House Rule #1).
///
/// v1: the Briefing content is derived from a `broadcasts` row +
/// the corresponding `event_attendance` + the directive list.
/// v1.1: when the v1 plan's `directives` table exists, the
/// directive set comes from there.
struct BriefingView: View {
    let session: Session?
    let broadcast: Broadcast?
    @State private var attendance: [EventAttendance] = []
    @State private var members: [UUID: Member] = [:]
    @State private var isLoading = false
    @State private var showingBuyIn = false
    @State private var showingCashout = false
    @Environment(AppState.self) private var appState

    // 2026-06-18 v10: cap is now dynamic (read from
    // the active season's member_cap column, which the
    // user persisted via SQL migration on 2026-06-18).
    // The Settings → Season settings section writes
    // through appState.updateMemberCap(). The hardcoded
    // 12 is the fallback when the column is null (for
    // backward compatibility with pre-migration seasons).
    private var maxAttendees: Int { appState.activeSeason?.resolvedMemberCap ?? 12 }

    private let supabase = AppSupabase.client
    private let adminService = AdminService()

    var body: some View {
        NavigationStack {
            List {
                if let broadcast = broadcast {
                    Section {
                        if let type = broadcastTypeLabel(broadcast) {
                            Text(type)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.gold)
                        }
                        if let date = session?.date {
                            HStack {
                                Image(systemName: "calendar")
                                Text(date.formatted(date: .complete, time: .shortened))
                            }
                        }
                        if let location = session?.location {
                            HStack {
                                Image(systemName: "mappin.and.ellipse")
                                Text(location)
                            }
                        }
                        if let theme = session?.theme {
                            HStack {
                                Image(systemName: "sparkles")
                                Text(theme)
                            }
                        }
                    } header: {
                        Text("The House calls.")
                    }
                } else if let session = session {
                    SessionCard(session: session)
                } else {
                    Section {
                        Text("No upcoming briefing. The House is patient.")
                            .foregroundStyle(.secondary)
                    }
                }

                if let session = session {
                    attendeesSection(for: session)
                    rsvpSection(for: session)
                    actionsSection(for: session)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(.black)
            .navigationTitle("Briefing")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task { await load() }
            .sheet(isPresented: $showingBuyIn) {
                if let member = appState.currentMember {
                    NavigationStack {
                        BuyInView(member: member, session: session, appState: appState)
                    }
                }
            }
            .sheet(isPresented: $showingCashout) {
                if let member = appState.currentMember {
                    NavigationStack {
                        CashoutView(member: member, session: session)
                    }
                }
            }
        }
        .tint(.gold)
    }

    @ViewBuilder
    private func rsvpSection(for session: Session) -> some View {
        let confirmedCount = attendance.filter { $0.status == .confirmed || $0.status == .checkedIn }.count
        let isFull = confirmedCount >= maxAttendees
        let currentMemberRSVP = attendance.first { record in
            guard record.eventId == session.id,
                  record.memberId == appState.currentMember?.id else { return false }
            return record.status == .confirmed || record.status == .checkedIn
        }
        Section {
            // Seat visual: gold for taken, grey for available.
            // 12 seats total (the v0 hardcoded cap). The order
            // is left-to-right; the first N seats are gold
            // (N = confirmed count), the rest are grey.
            HStack(spacing: 6) {
                ForEach(0..<maxAttendees, id: \.self) { index in
                    Image(systemName: "chair.fill")
                        .font(.title3)
                        .foregroundStyle(index < confirmedCount ? Color.gold : Color.gray.opacity(0.35))
                }
            }
            .padding(.vertical, 4)
            .accessibilityLabel("\(confirmedCount) of \(maxAttendees) seats taken")

            // RSVP button — primary CTA for the current member.
            if let currentMember = appState.currentMember {
                if currentMemberRSVP != nil {
                    // Already RSVP'd → show Cancel button
                    Button(role: .destructive) {
                        Task {
                            await appState.cancelRSVP(
                                eventId: session.id,
                                memberId: currentMember.id
                            )
                            await load()
                        }
                    } label: {
                        Label("Cancel RSVP", systemImage: "xmark.circle.fill")
                    }
                } else if isFull {
                    // Cap reached → "Session full" disabled state
                    Label("Session full", systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                } else {
                    // Not RSVP'd and seats available → primary CTA
                    Button {
                        Task {
                            await appState.rsvp(
                                eventId: session.id,
                                memberId: currentMember.id
                            )
                            await load()
                        }
                    } label: {
                        Label("RSVP", systemImage: "checkmark.circle.fill")
                    }
                    .tint(.gold)
                }
            }
        } header: {
            Text("Claim your seat")
        } footer: {
            Text("The table is capped at \(maxAttendees). Gold seats are taken; grey seats are open.")
        }
    }

    @ViewBuilder
    private func actionsSection(for session: Session) -> some View {
        // The action surface — Buy-in and Cash-out. Per the
        // v10 design, the Briefing is the action hub; the
        // Session tab is now the Archive (read-only history).
        //
        // Buy-in gate: enabled only after RSVP'd. The
        // button-level check mirrors the BuyInView's
        // view-level check (commit 5/6 of the v10 batch).
        // Cash-out gate: enabled only after the session has
        // started (status = .active), unless the user is an
        // admin (the user explicitly said "unless the user
        // is an admin, because they need to test").
        let isRSVPd = attendance.contains { record in
            record.eventId == session.id &&
            record.memberId == appState.currentMember?.id &&
            (record.status == .confirmed || record.status == .checkedIn)
        }
        let isSessionStarted = session.status == .active
        let isAdmin = appState.currentMember?.isAdminMember == true
        let canCashOut = isSessionStarted || isAdmin

        Section {
            Button {
                showingBuyIn = true
            } label: {
                Label("Buy In", systemImage: "arrow.up.circle.fill")
            }
            .disabled(!isRSVPd)

            Button {
                showingCashout = true
            } label: {
                Label("Cash Out", systemImage: "arrow.down.circle.fill")
            }
            .disabled(!canCashOut)
        } header: {
            Text("Actions")
        } footer: {
            if !isRSVPd {
                Text("RSVP above to unlock Buy-In. Cash-Out unlocks when the session starts. Admins can test now.")
            } else if !canCashOut {
                Text("Cash-Out unlocks when the session starts. Admins can test now.")
            } else {
                Text("Buy-In deducts from net worth, adds to working hand. Cash-Out is the end-of-night stack photo.")
            }
        }
    }

    @ViewBuilder
    private func attendeesSection(for session: Session) -> some View {
        Section {
            if attendance.isEmpty && !isLoading {
                Text("No RSVPs yet. The House is patient.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(attendance) { record in
                    if let member = members[record.memberId] {
                        HStack {
                            Text(member.name)
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    } else {
                        Text("Unknown")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Who's coming")
        } footer: {
            Text("Tap RSVP above to claim your seat. Cancellable until the House opens the doors.")
        }
    }

    private func broadcastTypeLabel(_ broadcast: Broadcast) -> String? {
        switch broadcast.type {
        case "briefing": return "BRIEFING"
        case "reminder": return "REMINDER"
        case "recap": return "RECAP"
        default: return nil
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            // Load members for the directory
            let allMembers = try await adminService.listMembers()
            members = Dictionary(uniqueKeysWithValues: allMembers.map { ($0.id, $0) })

            // Load attendance for the session
            if let session = session {
                struct AttendanceLite: Codable {
                    let id: UUID
                    let member_id: UUID
                    let status: String
                }
                let records: [AttendanceLite] = try await supabase
                    .from("event_attendance")
                    .select("id, member_id, status")
                    .in("status", values: ["confirmed", "checked_in"])
                    .eq("event_id", value: session.id.uuidString)
                    .execute()
                    .value
                attendance = records.map { r in
                    EventAttendance(
                        id: r.id,
                        memberId: r.member_id,
                        eventId: session.id,
                        status: r.status == "checked_in" ? .checkedIn : .confirmed,
                        confirmedAt: nil,
                        confirmedVia: nil,
                        notes: nil,
                        createdAt: nil,
                        updatedAt: nil
                    )
                }
            }
        } catch {
            // Best effort
        }
    }
}

private struct SessionCard: View {
    let session: Session

    var body: some View {
        Section {
            HStack {
                Image(systemName: "calendar")
                Text(session.date.formatted(date: .complete, time: .shortened))
            }
            if let location = session.location {
                HStack {
                    Image(systemName: "mappin.and.ellipse")
                    Text(location)
                }
            }
            if let theme = session.theme {
                HStack {
                    Image(systemName: "sparkles")
                    Text(theme)
                }
            }
        } header: {
            Text("Upcoming session")
        }
    }
}
