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
        }
        .tint(.gold)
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
            Text("Tap RSVP in the Session tab to claim your seat.")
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
                    .in("status", values: ["confirmed", "checked_in"])
                    .select("id, member_id, status")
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
