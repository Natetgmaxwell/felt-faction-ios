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
                if let member = appState.currentMember, let activeSession = session {
                    NavigationStack {
                        BuyInView(member: member, session: activeSession, appState: appState)
                    }
                }
            }
            .sheet(isPresented: $showingCashout) {
                if let member = appState.currentMember, let activeSession = session {
                    NavigationStack {
                        CashoutView(member: member, session: activeSession)
                    }
                }
            }
        }
        .tint(.gold)
    }

    @ViewBuilder
    private func rsvpSection(for session: Session) -> some View {
        let confirmedCount = attendance.filter {
            $0.status == .confirmed || $0.status == .checkedIn
        }.count
        let waitlistCount = attendance.filter { $0.status == .waitlist }.count
        let isFull = confirmedCount >= maxAttendees
        let currentMemberStatus: EventAttendance.Status? = {
            guard let memberId = appState.currentMember?.id else { return nil }
            return attendance.first { record in
                record.eventId == session.id &&
                record.memberId == memberId &&
                (record.status == .confirmed || record.status == .checkedIn || record.status == .waitlist)
            }?.status
        }()
        Section {
            // 2026-06-18 v11 redesign: the seat-claim flow
            // is now the visual focal point. The user's
            // design direction was to drop the generic
            // "RSVP" terminology (which sounds like a
            // meeting invite) and replace it with
            // "claim your seat" / "release your seat"
            // language that's specific to Felt Faction's
            // table metaphor. The redesign uses:
            //
            //   1. A bold "X of N seats claimed" headline
            //      that gives the user immediate context
            //      (no guessing, no scrolling).
            //   2. The seat visual with `.animation(.spring())`
            //      on the color transition so the seat
            //      fills with a satisfying spring when the
            //      user claims (no abrupt color change).
            //   3. The "X on the waitlist" line as a small
            //      secondary detail (not a competing
            //      visual element).
            //   4. The primary CTA as a FULL-WIDTH,
            //      large-height, tinted-gold button with
            //      haptic feedback on tap. The button is
            //      the dominant visual element — it
            //      entices the user to claim.
            //   5. Footer text moved to a smaller,
            //      secondary role (the cap + waitlist
            //      explanation is for edge cases, not
            //      primary attention).
            //
            // The HStack's `.animation(.spring())` is the
            // key micro-interaction. When the user taps
            // "Claim Your Seat", `load()` runs, the seat
            // count increments, and the seat visual
            // animates gold with a spring. The HStack is
            // marked with `contentTransition(.numericText())`
            // to also animate the count number. Together
            // these create the "emotional feedback loop"
            // the user asked for: tap → see seat fill
            // → feel validated.
            VStack(alignment: .leading, spacing: 12) {
                Text("\(confirmedCount) of \(maxAttendees) seats claimed")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.gold)
                    .contentTransition(.numericText())
                    .animation(.spring(duration: 0.4), value: confirmedCount)

                // Seat visual with spring animation. The
                // ForEach's foregroundStyle animates per
                // index — when confirmedCount increments,
                // the newly-gold seat's color transition
                // is animated.
                HStack(spacing: 6) {
                    ForEach(0..<maxAttendees, id: \.self) { index in
                        Image(systemName: "chair.fill")
                            .font(.title2)
                            .foregroundStyle(index < confirmedCount ? Color.gold : Color.gray.opacity(0.35))
                            .scaleEffect(index < confirmedCount ? 1.0 : 0.95)
                            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: confirmedCount)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityLabel("\(confirmedCount) of \(maxAttendees) seats taken")
            }

            // Waitlist badge — only shown if there's a
            // queue. Smaller / less prominent than the
            // seat visual (the waitlist is secondary
            // information; the primary CTA is the seat
            // claim).
            if waitlistCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.badge.clock")
                        .foregroundStyle(.secondary)
                    Text(waitlistCount == 1
                         ? "1 on the waitlist"
                         : "\(waitlistCount) on the waitlist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            // Primary CTA — the visual focal point. The
            // user's design direction: "use hierarchy,
            // size etc to direct the members attention
            // and entice them to claim their seat." The
            // button is full-width, tinted-gold for the
            // primary claim action, with a haptic on
            // tap (.medium impact) for tactile feedback.
            // The button has a `.scaleEffect` tap
            // animation (subtle 0.97 → 1.0 press) for
            // the satisfying micro-interaction.
            if let currentMember = appState.currentMember {
                if currentMemberStatus == .confirmed {
                    claimButton(
                        title: "Release Your Seat",
                        systemImage: "xmark.circle.fill",
                        tint: .gray,
                        hapticStyle: .light,
                        role: .destructive
                    ) {
                        Task {
                            await appState.cancelRSVP(
                                eventId: session.id,
                                memberId: currentMember.id
                            )
                            await load()
                        }
                    }
                } else if currentMemberStatus == .waitlist {
                    claimButton(
                        title: "Leave the Waitlist",
                        systemImage: "hourglass",
                        tint: .gray,
                        hapticStyle: .light,
                        role: .destructive
                    ) {
                        Task {
                            await appState.cancelRSVP(
                                eventId: session.id,
                                memberId: currentMember.id
                            )
                            await load()
                        }
                    }
                } else if isFull {
                    // The table is full. The CTA changes
                    // from "Claim Your Seat" to "Join the
                    // Waitlist" — the user is invited
                    // (not rejected). Orange tint to
                    // distinguish from the gold claim
                    // action.
                    claimButton(
                        title: "Join the Waitlist",
                        systemImage: "hourglass.bottomhalf.filled",
                        tint: .orange,
                        hapticStyle: .medium,
                        role: nil
                    ) {
                        Task {
                            await appState.rsvp(
                                eventId: session.id,
                                memberId: currentMember.id,
                                status: "waitlist"
                            )
                            await load()
                        }
                    }
                } else {
                    // The primary claim action. The
                    // button is tinted-gold, large, and
                    // gets a .medium haptic on tap. The
                    // haptic is the "satisfied" feedback
                    // the user asked for.
                    claimButton(
                        title: "Claim Your Seat",
                        systemImage: "checkmark.circle.fill",
                        tint: .gold,
                        hapticStyle: .medium,
                        role: nil
                    ) {
                        Task {
                            await appState.rsvp(
                                eventId: session.id,
                                memberId: currentMember.id,
                                status: "confirmed"
                            )
                            await load()
                        }
                    }
                }
            }
        } header: {
            Text("Claim your seat")
        } footer: {
            Text("The table is capped at \(maxAttendees). When full, you can join the waitlist — the next cancellation moves you to confirmed.")
        }
    }

    /// A full-width primary CTA for the seat-claim
    /// flow. Centralizes the gold/orange/gray tinting,
    /// the haptic feedback, and the press-scale
    /// animation. Used by all 4 RSVP states (claim /
    /// release / join waitlist / leave waitlist).
    ///
    /// The user's design direction: "use hierarchy,
    /// size etc to direct the members attention." The
    /// button is the dominant element in the section
    /// — large height, full-width, tinted to match
    /// the action. The haptic gives tactile feedback
    /// for the press (the "satisfied" micro-interaction
    /// the user asked for).
    @ViewBuilder
    private func claimButton(
        title: String,
        systemImage: String,
        tint: Color,
        hapticStyle: UIImpactFeedbackGenerator.FeedbackStyle,
        role: ButtonRole?,
        action: @escaping () -> Void
    ) -> some View {
        // The button is wrapped in a ButtonState for
        // the press animation (scale 0.97 → 1.0).
        // SwiftUI's Button already has a default press
        // animation, but the custom scale gives a more
        // pronounced "punch" that's appropriate for a
        // high-stakes action (claiming a seat).
        Button(role: role, action: {
            // Haptic feedback — the "satisfied" tactile
            // signal. .medium for the primary claim
            // action (positive), .light for cancel
            // actions (neutral).
            UIImpactFeedbackGenerator(style: hapticStyle).impactOccurred()
            action()
        }) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.title3)
                Text(title)
                    .font(.headline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(tint.opacity(role == .destructive ? 0.15 : 0.25))
            .foregroundStyle(role == .destructive ? Color.red : tint)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(ClaimButtonStyle())
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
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
            Text("Tap **Claim Your Seat** above. Cancellable until the House opens the doors.")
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
            // (including waitlist, added 2026-06-18 per
            // TARS additional idea #1). The query
            // selects all three valid RSVP statuses
            // and maps them to the EventAttendance
            // enum.
            if let session = session {
                struct AttendanceLite: Codable {
                    let id: UUID
                    let member_id: UUID
                    let status: String
                }
                let records: [AttendanceLite] = try await supabase
                    .from("event_attendance")
                    .select("id, member_id, status")
                    .in("status", values: ["confirmed", "checked_in", "waitlist"])
                    .eq("event_id", value: session.id.uuidString)
                    .execute()
                    .value
                attendance = records.map { r in
                    EventAttendance(
                        id: r.id,
                        memberId: r.member_id,
                        eventId: session.id,
                        status: r.status == "checked_in" ? .checkedIn
                              : r.status == "waitlist" ? .waitlist
                              : .confirmed,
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

/// 2026-06-18 v11: a custom button style for the seat-claim
/// CTA. Adds a press-scale animation (0.97 → 1.0) on
/// touchDown, giving the button a "punch" feel that
/// matches the user's design direction: "create
/// emotional feedback loop that feel satisfying." The
/// default SwiftUI button style has a subtle press
/// effect, but the custom 0.97 scale is more pronounced
/// and reinforces the high-stakes action of claiming
/// a seat at the table.
///
/// Implementation note: the scale is applied via
/// `scaleEffect(_:anchor:)` and animated with a spring
/// for a satisfying bounce on release. The press is
/// driven by SwiftUI's ButtonStyleConfiguration's
/// `isPressed` property (passed in by SwiftUI when
/// the user touches the button).
private struct ClaimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(
                configuration.isPressed
                    ? .easeInOut(duration: 0.1)
                    : .spring(response: 0.3, dampingFraction: 0.6),
                value: configuration.isPressed
            )
    }
}
