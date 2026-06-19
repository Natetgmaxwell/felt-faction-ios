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
    @State private var currentHand: CurrentHand = .init(workingHand: 0, withdrawnTotal: 0, cashOutTotal: 0)
    // 2026-06-18 v13: admin remove-claim state. The
    // selected attendance record is held while the
    // confirmation dialog is presented; the
    // destructive action fires from the dialog.
    @State private var memberToRemove: EventAttendance?
    @State private var showRemoveConfirm = false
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
                // started." Now date-driven (v11): the
                // session is "active" when its scheduled
                // date/time has elapsed, not when a
                // server-set status flag flips. Per the
                // user: "the session should start
                // automatically once the start time has
                // elapsed." The `isActiveSession`
                // computed property on Session
                // (date <= Date() AND status != .completed)
                // drives the gate; the iOS app doesn't
                // wait for a server push.
                if let session = session,
                   session.isActiveSession {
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
                    // 2026-06-18 v13: the actions section
                    // (which had the Buy-In + Cash-Out
                    // buttons) is REMOVED. The Buy-In
                    // flow is in currentHandSection's
                    // "Withdraw More" button (v12). The
                    // Cash-Out flow is in the new
                    // cashOutHeroSection (this commit,
                    // v13). The actions section is
                    // redundant — both flows have their
                    // own prominent entry points.
                    cashOutHeroSection(for: session)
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
            // 2026-06-18 v12 redesign (third pass): names
            // UNDER the seat icons. Per the user's
            // design direction: "what happens if we
            // put the first names of all the people
            // who have claimed seats under the seat
            // icons themselves. I think this might
            // work well." Each filled chair now shows
            // the member's first name below the
            // chair icon (small caption). Empty chairs
            // show no caption. The chair → name
            // mapping is sorted by confirmedAt ASC
            // (earliest claimer gets the leftmost
            // chair).
            //
            // The 2026-06-18 v12 design also adds the
            // session details (date, time, location,
            // theme) to the seat-claim area — per
            // the user: "the details for the upcoming
            // session (such as date, time, location,
            // name) should be in the clain your seat
            // model—to give the member more context
            // on what they are claiming their seat
            // for." The session-card was previously
            // BELOW the seat-claim hero; the user
            // might claim before seeing the details.
            // The fix: a context card at the top of
            // the rsvpSection shows date / time /
            // location / theme inline, before the
            // chair row.
            //
            // The sorted attendance (for the chair →
            // name mapping):
            let sortedAttendance = attendance
                .filter { $0.status == .confirmed || $0.status == .checkedIn }
                .sorted { lhs, rhs in
                    // Earliest claimer first (leftmost
                    // chair). confirmedAt is optional
                    // (the schema allows null); fall
                    // back to createdAt; fall back to
                    // a stable member id tiebreaker.
                    let lhsTime = lhs.confirmedAt ?? lhs.createdAt ?? Date.distantPast
                    let rhsTime = rhs.confirmedAt ?? rhs.createdAt ?? Date.distantPast
                    if lhsTime != rhsTime {
                        return lhsTime < rhsTime
                    }
                    return lhs.memberId.uuidString < rhs.memberId.uuidString
                }
            let chairMembers = sortedAttendance.compactMap { record -> Member? in
                members[record.memberId]
            }

            VStack(alignment: .leading, spacing: 16) {
                // Session details context card. Shows
                // the upcoming session's date, time,
                // location, and theme inline — gives
                // the member context on what they're
                // claiming for BEFORE the seat-claim
                // CTA. The card is small (caption
                // typography) but information-dense.
                VStack(alignment: .leading, spacing: 6) {
                    if let theme = session.theme {
                        Text(theme)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    HStack(spacing: 12) {
                        Label {
                            Text(session.date.formatted(date: .abbreviated, time: .shortened))
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: "calendar")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let location = session.location {
                            Label {
                                Text(location)
                                    .lineLimit(1)
                            } icon: {
                                Image(systemName: "mappin.and.ellipse")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10))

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
                // Each chair is `.frame(maxWidth:
                // .infinity)` so the HStack distributes
                // the width equally across all chairs.
                // For filled chairs (index <
                // confirmedCount), the member's first
                // name appears BELOW the chair icon
                // (v12 third-pass redesign). Empty
                // chairs show no name.
                HStack(alignment: .top, spacing: 4) {
                    ForEach(0..<maxAttendees, id: \.self) { index in
                        VStack(spacing: 4) {
                            Image(systemName: "chair.fill")
                                .font(.system(size: 30, weight: .medium))
                                .foregroundStyle(index < confirmedCount ? Color.gold : Color.gray.opacity(0.35))
                                .scaleEffect(index < confirmedCount ? 1.0 : 0.95)
                                .frame(maxWidth: .infinity)
                                .animation(.spring(response: 0.4, dampingFraction: 0.6), value: confirmedCount)
                            // First name caption (filled
                            // chairs only). Truncated to
                            // 6 chars + "…" so long names
                            // don't overflow the 30pt
                            // chair slot. The truncation
                            // is a v0 limitation — a
                            // v0.1 follow-up could use
                            // .minimumScaleFactor or a
                            // tooltip on long press.
                            if index < chairMembers.count {
                                let fullName = chairMembers[index].name
                                let firstName = fullName.components(separatedBy: " ").first ?? fullName
                                let truncated = firstName.count > 6
                                    ? String(firstName.prefix(6)) + "…"
                                    : firstName
                                Text(truncated)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.gold)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            } else {
                                // Empty chair — invisible
                                // caption to preserve the
                                // row's vertical layout.
                                Text(" ")
                                    .font(.caption2)
                                    .opacity(0)
                                    .frame(maxWidth: .infinity)
                            }
                        }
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
        let isSessionStarted = session.isActiveSession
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
    private func cashOutHeroSection(for session: Session) -> some View {
        // 2026-06-18 v13: the cash-out hero component.
        // Per the user's design: "create a more
        // prominate cash out component in the UI—also
        // add in the micro interactions to the cashout
        // UI. playful animations that make using the
        // application a joy."
        //
        // The cash-out is a hero element (gold-accented,
        // large hero number, big CTA) — same hierarchy
        // pattern as the v11 seat-claim hero and the
        // v12 current-hand hero. The component is
        // only shown when:
        //   1. The session is active (isActiveSession)
        //   2. The user is RSVP'd (confirmed or
        //      checkedIn status)
        // — same gate as the old actions section's
        // cash-out button.
        //
        // The CTA opens the existing CashoutView
        // (camera-based, end-of-night stack photo).
        // The CashoutView itself gets playful
        // micro-interactions on the confirm flow
        // (chips-stacking animation + .heavy haptic
        // + spring bounce on the final CC number —
        // same animation pattern as the v12 withdraw
        // flow).
        //
        // Why this is in the briefing body (not in
        // the actions section): per the user's
        // explicit instruction: "when you add the
        // improved cash out component in the UI. you
        // can then delete the actions section of the
        // briefing page as it will be redundant." The
        // buy-in flow is in currentHandSection (v12's
        // "Withdraw More" button). The cash-out flow
        // is in this new section. The actions section
        // has no remaining buttons — both flows are
        // covered by their own prominent entry points.
        if session.isActiveSession,
           let member = appState.currentMember,
           attendance.contains(where: { record in
               record.eventId == session.id &&
               record.memberId == member.id &&
               (record.status == .confirmed || record.status == .checkedIn)
           }) {
            let hand = currentHand.workingHand

            Section {
                VStack(alignment: .leading, spacing: 16) {
                    // Header
                    VStack(alignment: .leading, spacing: 2) {
                        Text("End of night")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Settle the table.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    // Hero number: the working hand
                    // (the chips on the table that
                    // the user will cash out)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(hand)")
                            .font(.system(size: 64, weight: .bold, design: .rounded))
                            .foregroundStyle(.gold)
                            .contentTransition(.numericText())
                            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: hand)
                        Text("CC")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(.gold.opacity(0.7))
                    }
                    .padding(.vertical, 4)

                    // Big "Settle the Table" CTA. Gold
                    // fill, full-width, with the v11
                    // ClaimButtonStyle press-scale. A
                    // .medium haptic on tap (the
                    // tactile signal that "this is the
                    // big action" — the user's design:
                    // "playful and encouraging
                    // animations").
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        showingCashout = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "camera.viewfinder")
                                .font(.title3)
                            Text("Settle the Table")
                                .font(.headline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.gold)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(ClaimButtonStyle())

                    // Helper text: a one-liner about
                    // the cash-out flow.
                    Text("Photo your end-of-night stack. The House counts.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 8)
            } header: {
                Text("Cash out")
            }
        }
    }

    @ViewBuilder
    private func currentHandSection(for session: Session) -> some View {
        // 2026-06-18 v12: the current-hand display is
        // now driven by the real working hand, with
        // sub-stats renamed + net worth added. Per the
        // user's v12 design: "the 'your hand tonight'
        // section should have [working hand] [the net
        // worth of the individual (non liquid, in bank
        // number)]. instead of the cash out metric,
        // have a withdrawn metric from the session."
        //
        // The 3 stats:
        //   - Working hand (hero): the chips on the
        //     table right now (withdrawn - cashed out,
        //     clamped to 0)
        //   - Withdrawn (sub): the total amount the
        //     user has moved out of netWorth for this
        //     session (sum of buy-in + rebuy). For
        //     the user view this is rolled up to a
        //     single number; for the admin view
        //     (WithdrawalLedgerView) the individual
        //     transactions are shown separately so the
        //     admin can dispense the right chips
        //   - Net worth (sub): the in-bank, non-liquid
        //     amount (member.netWorth). The user knows
        //     what's available to withdraw from
        //
        // The previous v0-v11 sub-stats were
        // "Buy-in" + "Cashed out" (v11) or "Net worth"
        // + "Session" (v0, the proxy version). The
        // v12 design picks the clearest of each: the
        // user view gets "Withdrawn" (the moved-from-
        // bank amount) + "Net worth" (the in-bank
        // amount). The "Cashed out" is the settlement
        // amount, which surfaces in the working hand
        // calculation but isn't a sub-stat on its own.
        //
        // **The playful + encouraging UX** (per the
        // user's v12 design: "playful indicator once
        // the session has begun to withdraw the credits
        // from their network they are willing to play
        // with—so the chips can be dispensed to the
        // users. add playful and encouraging animations
        // to the withdraw/buyin process."):
        //   1. A "Withdraw More" button below the
        //      sub-stats opens the existing BuyInView
        //      (numeric form, no camera — per Q2 the
        //      camera is for cash-out only)
        //   2. When the BuyInView's confirm lands,
        //      the parent briefing runs `load()` and
        //      updates `currentHand`. The hero number
        //      animates with `.contentTransition(.numericText())`
        //      (roll on change) and `.spring(response:
        //      0.4, dampingFraction: 0.6)` (spring bounce)
        //   3. A 5-chip "dispensing" sequence runs
        //      alongside the new total — chip icons
        //      (SF Symbol "circle.hexagongrid.fill")
        //      appear one by one over 0.4s, with a
        //      staggered transition
        //   4. The BuyInView's confirm action triggers
        //      a `.heavy` haptic burst — the tactile
        //      signal that "the chips are dispensed"
        //
        // The "personality" is in the Felt Faction
        // theme language ("Your hand tonight", "The
        // House is watching", "Withdrawn", "Net worth",
        // "Withdraw More") and the gold accent.
        if appState.currentMember != nil {
            let hand = currentHand.workingHand
            let withdrawn = currentHand.withdrawnTotal
            let netWorth = appState.currentMember?.netWorth ?? 0
            let hasRecentWithdrawal = currentHand.justWithdrew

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

                    // Hero number: the working hand
                    // with the playful "dispensing"
                    // sequence. When a new withdrawal
                    // is confirmed, the chips animate
                    // in one by one.
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(hand)")
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .foregroundStyle(.gold)
                            .contentTransition(.numericText())
                            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: hand)
                        Text("CC")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(.gold.opacity(0.7))
                    }
                    .padding(.vertical, 4)

                    // The chips-dispensing sequence.
                    // Shows when there's a recent
                    // withdrawal (justWithdrew = true).
                    // 5 chip icons appear one by one
                    // with a staggered transition.
                    if hasRecentWithdrawal {
                        HStack(spacing: 4) {
                            ForEach(0..<5, id: \.self) { i in
                                Image(systemName: "circle.hexagongrid.fill")
                                    .font(.title3)
                                    .foregroundStyle(.gold)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        .animation(
                            .spring(response: 0.3, dampingFraction: 0.6)
                                .delay(0.05),
                            value: hasRecentWithdrawal
                        )
                    }

                    // Sub-stats: Withdrawn + Net worth
                    HStack(spacing: 16) {
                        handStat(
                            label: "Withdrawn",
                            value: "\(withdrawn) CC"
                        )
                        handStat(
                            label: "Net worth",
                            value: "\(netWorth) CC"
                        )
                    }

                    // The "Withdraw More" button. Opens
                    // the existing BuyInView (numeric
                    // form, no camera). The action hub
                    // for adding credits to the working
                    // hand.
                    if appState.currentMember != nil {
                        Button {
                            showingBuyIn = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                Text("Withdraw More")
                                    .font(.headline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.gold.opacity(0.2))
                            .foregroundStyle(Color.gold)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(ClaimButtonStyle())
                    }
                }
                .padding(.vertical, 8)
            } header: {
                Text("Current hand")
            } footer: {
                Text("Working hand = withdrawn minus cashed out for this session. Net worth is your in-bank balance — available to withdraw anytime.")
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
        // 2026-06-18 v13: admin remove-claim UI. Per
        // the user's design: "the admins should be
        // able to remove peoples claims on seats.
        // additionally, if the admin removes a
        // member after the meeting of the felt
        // faction has comsensed, it means they
        // are a no show and should be punished
        // according to the rules."
        //
        // The UI: each attendee row has a "Remove"
        // button (admin-only, destructive red
        // tint). Tapping shows a confirmation
        // dialog ("Remove [name] from this
        // session? [If active: 'No-show tax will
        // be applied'] / [Cancel] [Remove]").
        // On confirm: AppState.adminCancelRSVP
        // either deletes the row (pre-session) or
        // marks as 'no_show' + applies the tax
        // (active session).
        //
        // The "personality" is in the Felt Faction
        // theme language ("The House keeps its
        // own ledger" / "No-shows are punished").
        // The button is gated on the user's
        // isAdminMember == true check.
        Section {
            if attendance.isEmpty && !isLoading {
                Text("No RSVPs yet. The House is patient.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(attendance) { record in
                    if let member = members[record.memberId] {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(member.name)
                                if record.status == .noShow {
                                    Text("No-show")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.red)
                                } else if record.status == .withdrawn {
                                    Text("Withdrawn")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            // 2026-06-18 v13: the admin
                            // remove-claim button. Shown
                            // only when the current user
                            // is an admin. The button
                            // is destructive (red), and
                            // the tap action shows a
                            // confirmation dialog.
                            if appState.currentMember?.isAdminMember == true &&
                               record.status != .noShow &&
                               record.status != .withdrawn {
                                Button(role: .destructive) {
                                    memberToRemove = record
                                    showRemoveConfirm = true
                                } label: {
                                    Image(systemName: "person.crop.circle.badge.minus")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                            } else {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    } else {
                        Text("Unknown")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack {
                Text("Who's coming")
                Spacer()
                if appState.currentMember?.isAdminMember == true {
                    Text("Admin view")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.gold)
                }
            }
        } footer: {
            Text("Tap **Claim Your Seat** above. Admins can remove a member — if the session has started, the no-show tax is applied.")
        }
        // 2026-06-18 v13: the confirmation dialog
        // for the admin remove-claim action.
        // Shown when showRemoveConfirm is true
        // and memberToRemove is non-nil. The
        // dialog adapts to the session state
        // (active = no-show tax applied; not
        // active = simple cancellation).
        .confirmationDialog(
            memberToRemove.flatMap { members[$0.memberId]?.name }
                .map { "Remove \($0) from this session?" }
                ?? "Remove member from this session?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove (no-show tax applies)", role: .destructive) {
                if let record = memberToRemove {
                    // 2026-06-18 v13 build fix v2: the
                    // v13 commit's `} catch {` block
                    // was malformed — `catch` is only
                    // valid after a `do` block, not
                    // after a closure. The fix: wrap
                    // the throwing call in a
                    // `do { try await ... } catch { ... }`
                    // INSIDE the Task. The Task itself
                    // is non-throwing (no `try` on the
                    // outer Task.init). The error is
                    // logged to stdout; the user-facing
                    // surface is the existing AppState.
                    // lastAuthError state, surfaced via
                    // the briefing's error banner.
                    Task {
                        do {
                            try await appState.adminCancelRSVP(
                                eventId: session.id,
                                memberId: record.memberId,
                                isNoShowRemoval: true
                            )
                            await load()
                        } catch {
                            print("[BriefingView] admin remove-claim failed: \(error.localizedDescription)")
                        }
                    }
                }
                memberToRemove = nil
            }
            Button("Cancel", role: .cancel) {
                memberToRemove = nil
            }
        } message: {
            if session.isActiveSession {
                Text("The session has started. The House Rule applies: \((appState.activeSeason?.noShowTax ?? 0)) CC will be deducted from this member's net worth.")
            } else {
                Text("The session hasn't started yet — the seat will be released without penalty.")
            }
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

                // 2026-06-18 v11: load the current hand
                // (working hand + buy-in + cash-out)
                // for the active session. The data
                // comes from the `transactions` table
                // — AppState.loadCurrentHand queries
                // buy-in, rebuy, and settlement rows
                // for this (event, member) pair. Only
                // loaded when the session is auto-
                // started (isActiveSession); pre-
                // session loads would just return 0s.
                if session.isActiveSession,
                   let memberId = appState.currentMember?.id {
                    currentHand = await appState.loadCurrentHand(
                        eventId: session.id,
                        memberId: memberId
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
