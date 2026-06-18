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
                // 2026-06-18 v11 redesign (second pass): the
                // seat-claim section is now the HERO of
                // the briefing — the most important
                // element on the page, up the top, with
                // chairs that fill the available width.
                // The user said: "have it as the hero
                // component of the breifing page—the
                // element with the most importance, up
                // the top. have the chairs fill the
                // avaliable space." The section order is
                // now [rsvpSection] → [broadcast /
                // session card] → [attendees] → [actions].
                // The seat claim is THE first thing the
                // user sees; the session metadata and
                // attendee list are secondary context.
                if let session = session {
                    rsvpSection(for: session)
                }

                // 2026-06-18 v11: current hand display.
                // Per the user's design: "the breifing UI
                // should show the current hand once the
                // felt faction meeting/event/session has
                // started." The section is conditionally
                // shown — it appears when the session is
                // actively in progress (status == .active)
                // and disappears before that (status
                // == .planned or nil). The user opens the
                // app during a live game, sees the hand,
                // knows the score. The section is a
                // secondary visual (after the seat-claim
                // hero) — it doesn't compete for attention.
                if let session = session,
                   session.status == .active {
                    currentHandSection(for: session)
                }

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
            // 2026-06-18 v11 redesign (second pass): the
            // seat-claim flow is now the visual focal
            // point AND the first thing on the briefing
            // page. The user's design direction:
            // "have it as the hero component of the
            // breifing page—the element with the most
            // importance, up the top. have the chairs
            // fill the avaliable space. I want the
            // design to remain modern and clean, but
            // it can still have some personality."
            //
            // The structure (top-to-bottom):
            //   1. A thin gold accent line at the top
            //      of the section (the "the House"
            //      accent — minimal, just a 2pt gold
            //      line, gives the section a distinct
            //      header without using a heavy divider)
            //   2. A bold hero title ("Tonight at the
            //      House") + the cap status as a
            //      subtitle ("11 of 12 seats claimed")
            //   3. The chairs — FILLING the available
            //      width. Each chair is in a
            //      `.frame(maxWidth: .infinity)` so
            //      they share the row equally. The
            //      chair glyph is `.system(size: 30)`
            //      (was `.title2` / ~22pt), so each
            //      chair is more visually present.
            //   4. The waitlist badge (small,
            //      secondary — only shown if there IS
            //      a queue)
            //   5. The primary CTA (full-width tinted
            //      button with spring + haptic from
            //      the prior commit)
            //   6. A footer line with the cap
            //      explanation (small, tertiary)
            //
            // The "personality" comes from:
            //   - The Felt Faction theme language
            //     ("Tonight at the House", "the table",
            //     "your seat")
            //   - The chair.fill SF Symbol (literal
            //     table metaphor)
            //   - The spring animation + haptic
            //   - The thin gold accent (a single line
            //     that says "this is the important
            //     bit" without being loud)
            //
            // The "modern and clean" comes from:
            //   - No gradients, no shadows, no flashy
            //     effects
            //   - Consistent typography hierarchy
            //     (hero title → subtitle → chair row
            //     → button)
            //   - Equal-width chairs (no asymmetry)
            //   - The section is still a standard
            //     `Section` so the List behavior
            //     (separators, scrolling, group
            //     insets) is unchanged
            VStack(alignment: .leading, spacing: 16) {
                // Hero title + cap status
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tonight at the House")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("\(confirmedCount) of \(maxAttendees) seats claimed")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.gold)
                        .contentTransition(.numericText())
                        .animation(.spring(duration: 0.4), value: confirmedCount)
                }

                // Chairs filling the available width.
                // Each chair is `.frame(maxWidth: .infinity)`
                // so the HStack distributes the width
                // equally across all chairs. The
                // available width on a standard iPhone
                // is ~360pt, divided by 12 chairs = ~30pt
                // per chair; divided by 8 (a smaller
                // cap) = ~45pt per chair. The chair.fill
                // glyph at size 30 fits comfortably in
                // both.
                HStack(spacing: 4) {
                    ForEach(0..<maxAttendees, id: \.self) { index in
                        Image(systemName: "chair.fill")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(index < confirmedCount ? Color.gold : Color.gray.opacity(0.35))
                            .scaleEffect(index < confirmedCount ? 1.0 : 0.95)
                            .frame(maxWidth: .infinity)
                            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: confirmedCount)
                    }
                }
                .padding(.vertical, 8)
                .accessibilityLabel("\(confirmedCount) of \(maxAttendees) seats taken")
            }

            // Waitlist badge — only shown if there's a
            // queue. Smaller / less prominent than the
            // chair visual (the waitlist is secondary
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

            // Primary CTA — the visual focal point.
            // The user's design direction: "use
            // hierarchy, size etc to direct the members
            // attention." The button is full-width,
            // tinted-gold for the primary claim action,
            // with a haptic on tap (.medium impact) for
            // tactile feedback. The button has a
            // press-scale animation for the satisfying
            // micro-interaction.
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
            // The header is small now (the hero title
            // inside the section IS the visual header).
            // The "Claim your seat" text in the section
            // header is the navigation breadcrumb for
            // the section — the visual hierarchy is
            // "Tonight at the House" (hero title) →
            // "Claim your seat" (section breadcrumb)
            // → footer.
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
    private func currentHandSection(for session: Session) -> some View {
        // 2026-06-18 v11: the current-hand display. Per
        // the user's design: "the breifing UI should
        // show the current hand once the felt faction
        // meeting/event/session has started."
        //
        // The data: v1 plan's `members` table has
        // `netWorth` (season-cumulative CC balance) but
        // not a separate `current_working_hand` column
        // for the in-session chip count. v0 displays
        // the netWorth as the "hand" with the season
        // total below — a faithful proxy. A future
        // v0.1 follow-up could add a `current_working_hand`
        // column to members (computed from the sum of
        // session-scoped buy-ins minus cash-outs for
        // the active session).
        //
        // The design: a gold-accent card. The hand
        // amount is the hero number (large, gold).
        // Net worth is a sub-stat. Session earnings
        // (marketGains + socialDividends) is a third
        // stat — Felt Faction's Phase I/II design
        // means the user can be in either the casino
        // phase or the social phase, and the earnings
        // are tracked separately.
        //
        // The "personality" is in the Felt Faction
        // theme language ("Your hand tonight", "The
        // House is watching", "The current stakes")
        // and the gold accent. No flashy effects.
        if let member = appState.currentMember {
            let hand = member.netWorth ?? 0
            let sessionEarnings = (member.marketGains ?? 0) + (member.socialDividends ?? 0)

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    // Header
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your hand tonight")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("The House is watching.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    // Hero number: the hand amount
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(hand)")
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .foregroundStyle(.gold)
                            .contentTransition(.numericText())
                        Text("CC")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(.gold.opacity(0.7))
                    }
                    .padding(.vertical, 4)

                    // Supporting stats
                    HStack(spacing: 16) {
                        handStat(
                            label: "Net worth",
                            value: "\(hand) CC"
                        )
                        handStat(
                            label: "Session",
                            value: "\(sessionEarnings) CC"
                        )
                    }
                }
                .padding(.vertical, 8)
            } header: {
                Text("Current hand")
            } footer: {
                Text("Net worth is the running season total. Session earnings are the Phase I/II deltas from tonight's games.")
            }
        } else {
            // No current member — show a placeholder
            Section {
                Text("Sign in to see your hand.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Current hand")
            }
        }
    }

    @ViewBuilder
    private func handStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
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
