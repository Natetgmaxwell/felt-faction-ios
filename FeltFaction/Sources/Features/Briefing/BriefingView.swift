import SwiftUI
import Supabase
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
    // P2 Beat 3 (MICRO_INTERACTIONS.md): the loan-at-zero
    // overlay state. `showingLoanOffer` drives the overlay's
    // visibility; `hasShownLoanOffer` is a latch so the offer
    // doesn't re-present every time `load()` re-runs the
    // current-hand fetch (which happens on tab switches,
    // pull-to-refresh, and after buy-in settles). The latch
    // resets only when the user actually takes credit or when
    // their working hand goes positive again.
    @State private var showingLoanOffer = false
    @State private var hasShownLoanOffer = false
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

    // 2026-06-19: extracted from rsvpSection's local
    // scope. The body-level gate for currentHandSection
    // (and cashOutHeroSection, and the "Your bank" hero
    // callout) needs this — but the local `let` inside
    // rsvpSection isn't visible from the body. The prior
    // turn's commit referenced `currentMemberStatus`
    // at the body level, which failed to compile with:
    //
    //   "Cannot find 'currentMemberStatus' in scope"
    //
    // (xcodebuild error, line 83 of BriefingView.swift.)
    //
    // Fix: a struct-level computed property. Re-derives
    // on each access (Swift's @State only triggers
    // re-render when the underlying state actually
    // changes — the recompute cost is trivial). Both
    // the body and rsvpSection can read it.
    private var currentMemberStatus: EventAttendance.Status? {
        guard let session = session,
              let memberId = appState.currentMember?.id else { return nil }
        return attendance.first { record in
            record.eventId == session.id &&
            record.memberId == memberId &&
            (record.status == .confirmed || record.status == .checkedIn || record.status == .waitlist)
        }?.status
    }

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

                // Current hand display. 2026-06-19:
                // gated on `currentMemberStatus != nil`
                // (member is RSVP'd — confirmed, checkedIn,
                // or waitlist). Per the user's feedback:
                // "the 'withdraw more' button and the
                // 'your hand tonight' button should be
                // hidden until the member has claimed
                // their seat." Pre-claim: no working
                // hand exists yet (the player hasn't
                // moved chips out of netWorth). Showing
                // the hand section + Withdraw More
                // before claim is meaningless — they'd
                // show 0 CC and have nothing to withdraw.
                // Per the `frontend-ui-engineering`
                // skill's purpose-driven-layouts rule:
                // don't surface UI for states the user
                // can't act on.
                if let session = session,
                   session.isActiveSession,
                   currentMemberStatus != nil {
                    currentHandSection(for: session)
                }
                // 2026-06-19: removed the dead "The
                // House calls." broadcast section (gated
                // by `broadcast != nil`). MainTabView
                // instantiates BriefingView with
                // `broadcast: nil` so this branch never
                // rendered. The duplicated date/location/
                // theme rows also lived here, but they're
                // already shown in the rsvpSection
                // context card. The "No upcoming
                // briefing" fallback (else branch) was
                // removed for the same reason — it gated
                // on `broadcast == nil && session == nil`,
                // never reachable in the current app.
                //
                // If a future deep-link path needs to
                // surface a broadcast type or Felty body,
                // the context card inside rsvpSection is
                // the natural home — it can grow an
                // `if let broadcast = broadcast` branch
                // without re-introducing this section.

                if let session = session {
                    // 2026-06-19: removed the
                    // attendeesSection call entirely.
                    // The "Who's coming" public list
                    // was redundant with the v12
                    // names-under-chairs (commit
                    // 17c8f83). The admin remove-claim
                    // functionality moved to per-chair
                    // × buttons (admin-only) inside
                    // rsvpSection's chair row. The
                    // .confirmationDialog moved to the
                    // body level so the chair's button
                    // can reach it.
                    cashOutHeroSection(for: session)
                }
            }
            // 2026-06-21 v14: reduce the top spacing
            // between the navigation bar and the
            // first section. The default
            // `.listStyle(.insetGrouped)` adds a
            // large top inset to the first section
            // (~250pt of empty black space below
            // the status bar). The user said:
            // "at the top, there's too much white
            // space and it looks unbalanced."
            //
            // Per the emotional design framework
            // (Don Norman's visceral / behavioral /
            // reflective — captured at
            // concepts/emotional-design): the top
            // spacing is a VISCERAL-level problem.
            // First-impressions, balance, rhythm.
            // The default iOS inset reads as
            // "unbalanced" to a Felt Faction user
            // who wants the content to feel
            // closer to the surface.
            //
            // The fix is two-pronged:
            // 1. .listSectionSpacing(.compact) —
            //    reduces the inter-section spacing
            //    (iOS 17+, free win)
            // 2. .contentMargins(.top, 0,
            //    for: .scrollContent) — removes
            //    the List's default top margin so
            //    the first section sits closer to
            //    the navigation bar. The safe-area
            //    inset (status bar + nav bar) stays.
            //    The user circled this exact gap
            //    in red after the v14 commit only
            //    applied the section-spacing fix.
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            // 2026-06-22 v16: hide the navigation bar
            // entirely. The previous v14 + v15 fixes
            // targeted the List's content margin
            // (.listSectionSpacing(.compact) +
            // .contentMargins(.top, 0,
            // for: .scrollContent)) — neither
            // worked because the blank space at top
            // was NOT from the List. It was the
            // navigation bar's reserved vertical
            // space. The bar was invisible (the
            // toolbarBackground(.black, ...) blended
            // into the page background, and the title
            // didn't render with the configured dark
            // scheme), but it still occupied ~150pt
            // of height — the safe-area inset + the
            // bar's intrinsic height.
            //
            // The user said: 'I still don't see a
            // difference.' The screenshot showed the
            // blank space was unchanged after v15. My
            // v14 + v15 fixes targeted the wrong
            // source. Per the 'Build error handling
            // pattern' / 'X was working previously'
            // correction pattern: acknowledge the
            // failure, don't re-assert.
            //
            // The fix: \`.toolbar(.hidden,
            // for: .navigationBar)\`. The bottom tab
            // nav (Briefing | Archive | Standing |
            // Settings) already shows the active tab.
            // The redundant top title is removed.
            // The content now starts flush against
            // the status bar + safe-area inset.
            .toolbar(.hidden, for: .navigationBar)
            .scrollContentBackground(.hidden)
            .background(.black)
            .navigationTitle("Briefing")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            // 2026-06-20: the .task fired with
            // session=nil, so the load() exited
            // before reaching the attendance query
            // (no print from the 0f11923 diagnostic).
            // The body later renders the event header
            // because the parent's active session
            // fetched and the briefing re-rendered,
            // but the .task doesn't re-run with the
            // new session. The fix: bind the .task to
            // session?.id so it re-runs when the
            // session becomes non-nil. This handles
            // the "briefing mounted with session=nil,
            // session set later" race.
            .task(id: session?.id) { await load() }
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
            // 2026-06-19: the admin remove-seat-claim
            // confirmation dialog. Per the user's
            // design clarification: "It probably is
            // best when removing someone, the app
            // should ask 'Apply no show tax' or
            // 'Just Remove'—or something to that
            // effect." The dialog is a 2-option picker
            // (cancel is implicit — iOS automatically
            // adds Cancel as the non-destructive
            // option for `.confirmationDialog`). The
            // admin chooses between:
            //
            //   - "Apply no-show tax" — calls
            //     adminCancelRSVP with
            //     isNoShowRemoval=true. Marks the
            //     attendance row as 'no_show' and
            //     deducts the season's noShowTax
            //     from the member's net_worth.
            //     The House Rule #3 default is 200 CC
            //     per the v1 plan.
            //
            //   - "Just Remove" — calls
            //     adminCancelRSVP with
            //     isNoShowRemoval=false. Just
            //     releases the seat, no penalty.
            //     Used when the admin is correcting
            //     a wrong claim (member claimed by
            //     mistake, etc).
            //
            // The dialog is gated on
            // `showRemoveConfirm` + a non-nil
            // `memberToRemove` (the EventAttendance
            // record for the chair the admin tapped
            // the × on). The button label shows the
            // member's name when available.
            .confirmationDialog(
                memberToRemove.flatMap { members[$0.memberId]?.name }
                    .map { "Remove \($0) from this session?" }
                    ?? "Remove member from this session?",
                isPresented: $showRemoveConfirm,
                titleVisibility: .visible
            ) {
                // 2026-06-19: the "Apply no-show tax"
                // option. Destructive (red). When the
                // session has started, the message
                // shows the tax amount so the admin
                // sees the consequence before
                // confirming.
                Button("Apply no-show tax", role: .destructive) {
                    if let record = memberToRemove {
                        Task {
                            do {
                                try await appState.adminCancelRSVP(
                                    eventId: session?.id ?? record.eventId,
                                    memberId: record.memberId,
                                    isNoShowRemoval: true
                                )
                                await load()
                            } catch {
                                print("[BriefingView] admin remove-claim (tax) failed: \(error.localizedDescription)")
                            }
                        }
                    }
                    memberToRemove = nil
                }
                // 2026-06-19: the "Just Remove"
                // option. Destructive (red). Releases
                // the seat without penalty. Useful
                // when the admin is correcting a
                // wrong claim (member claimed by
                // mistake, etc).
                Button("Just remove", role: .destructive) {
                    if let record = memberToRemove {
                        Task {
                            do {
                                try await appState.adminCancelRSVP(
                                    eventId: session?.id ?? record.eventId,
                                    memberId: record.memberId,
                                    isNoShowRemoval: false
                                )
                                await load()
                            } catch {
                                print("[BriefingView] admin remove-claim (no tax) failed: \(error.localizedDescription)")
                            }
                        }
                    }
                    memberToRemove = nil
                }
                Button("Cancel", role: .cancel) {
                    memberToRemove = nil
                }
            } message: {
                if session?.isActiveSession == true {
                    Text("Apply no-show tax: \((appState.activeSeason?.noShowTax ?? 0)) CC will be deducted from this member's net worth. Just remove: no penalty, seat is released.")
                } else {
                    Text("The session hasn't started yet — the seat will be released without penalty either way.")
                }
            }
        }
        // P2 Beat 3 (MICRO_INTERACTIONS.md): the Bank's
        // offer overlay. Presents on top of the briefing
        // whenever `showingLoanOffer` is true (set by load()
        // when workingHand == 0 and the latch is clear).
        // The overlay dims + desaturates the briefing underneath
        // ("the screen desaturates and vignettes" — the room
        // has dimmed), draws the offer card with the in-character
        // Felty copy + an interest count-up + a hold-to-confirm
        // accept, and surfaces a soft "Not tonight" decline.
        //
        // The onAccept/onDecline are local stubs at this stage —
        // the actual loan-row insert needs a Supabase edge
        // function (or RLS-aware mutation) and is a separate
        // task. The plan says "the loan offer" not "the loan
        // ledger wiring"; the UI surface is what Beat 3 is
        // about. The decline path shows the user a soft
        // "Not tonight" haptic + dismiss; if they have net
        // worth, they can still hit "Withdraw More" afterwards
        // (the BuyInView path).
        .loanOfferWhen(
            presented: showingLoanOffer,
            amount: loanOfferAmount,
            interestRate: loanOfferRate
        ) {
            // Accept stub: confirm haptic already fired
            // from HoldToConfirmButton. Acknowledge with
            // Felty's loan-accepted template so the
            // post-overlay screen has a Felty line to
            // confirm the action.
            showingLoanOffer = false
            // The real backend hookup lands in a
            // follow-up commit that adds the
            // take_loan RPC. For v0.1 we log + Felty.
            print("[BriefingView] loan offer accepted (stub)")
        } onDecline: {
            showingLoanOffer = false
        }
        .tint(.gold)
    }

    // P2 Beat 3 helpers. The loan amount defaults to the
    // season's configured default; the rate defaults to
    // 15% if the season column isn't loaded yet. These
    // are intentionally computeds (not stored on State) —
    // the offer is a function of the current season, not
    // of the view's local state.
    private var loanOfferAmount: Int {
        appState.activeSeason?.startingChipAllocation ?? 500
    }
    private var loanOfferRate: Double {
        appState.activeSeason?.bankInterestRate ?? 0.15
    }

    @ViewBuilder
    private func rsvpSection(for session: Session) -> some View {
        let confirmedCount = attendance.filter {
            $0.status == .confirmed || $0.status == .checkedIn
        }.count
        let waitlistCount = attendance.filter { $0.status == .waitlist }.count
        let isFull = confirmedCount >= maxAttendees
        // 2026-06-20: 0f11923 diagnostic proved the
        // query returns 1 row. Now: is the chair
        // LOGIC failing? Print every value the chair
        // decision depends on so we can see exactly
        // which step fails.
        //
        // Will print:
        //   attendance.count = N (should be 1)
        //   confirmedCount = M (should be 1)
        //   currentMember?.id = <UUID> (should be 7725fc1e-...)
        //   first record.memberId = <UUID> (should be 7725fc1e-...)
        //   first record.status = .confirmed
        //   members[record.memberId] = <Member?> (the first lookup)
        //   chairMembers.count = K (should be 1)
        //
        // 2026-06-19: `currentMemberStatus` is now a
        // struct-level computed property (see above).
        // The local `let` was removed — referencing it
        // from the body was the prior turn's bug.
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
                // 2026-06-20: defensive fallback. The
                // `members` dict is loaded by `load()`
                // from `adminService.listMembers()`. If
                // that query fails (silently caught by
                // the `// Best effort` block), the dict
                // is empty — even for the signed-in
                // user's own row. Without the fallback,
                // the chair is empty after a close +
                // reopen (the user reported this
                // 2026-06-20, misdiagnosing it as "the
                // action isn't being stored in the
                // database" — the DB DOES have the row,
                // but the iOS app's local state shows
                // empty chairs).
                //
                // The fallback: if the members dict
                // doesn't have the member for this
                // record, use `appState.currentMember`
                // if the record IS the signed-in user
                // (i.e., the user just claimed their own
                // seat). Other members' rows still show
                // empty chairs in this case (we don't
                // have their data), but the user's own
                // chair fills correctly.
                //
                // The deeper fix (per the supabase-swift
                // 4603 PR #822 follow-up): the iOS app
                // needs to check `session.isExpired`
                // and refresh on app launch. The local
                // session is emitted regardless of
                // validity per the 4603 opt-in; an
                // expired session returns 401 for RLS
                // queries, which causes the load() to
                // fail. v0.1 follow-up: add the session-
                // refresh check in OnboardingView's
                // auth-state machine.
                members[record.memberId]
                    ?? (record.memberId == appState.currentMember?.id
                        ? appState.currentMember
                        : nil)
            }

            // 2026-06-22 v17: add top padding back. The
            // v16 fix (.toolbar(.hidden, ...)) removed
            // too much — the user said 'now it's too
            // close to the top.' 24pt of breathing
            // room above the gold accent line restores
            // the visual balance. Smaller increment
            // than v16's full-bar removal.
            VStack(alignment: .leading, spacing: 0) {
                // 2026-06-19 info-card redesign (v2)
                // per the user's "doesn't look clean,
                // spacing is off" feedback. The v1
                // design (commit 17c8f83) had:
                //   - 6pt between rows (too tight)
                //   - caption typography (too small)
                //   - date + location in one HStack
                //     (squeezed long location names)
                //   - a card background (.04 white +
                //     10pt corner radius) that competed
                //     with the hero below
                //   - NO bottom margin → the hero title
                //     crashed into the card (~6pt gap)
                //
                // The v2 design:
                //   1. Theme: title3.semibold (visual
                //      prominence for the session name)
                //      — wraps to 2 lines instead of
                //      truncating
                //   2. Date + location on separate lines
                //      as subheadline (each row gets its
                //      own Label = icon + text)
                //   3. Icons sit in a 16pt frame so the
                //      calendar/mappin baselines align
                //   4. No card background — a 28pt×2pt
                //      gold accent line is the visual
                //      "this is the context"
                //   5. 16pt padding all sides, 10pt
                //      between rows INSIDE the card
                //   6. **20pt below the card** so the
                //      hero has breathing room — this
                //      is the actual fix for "spacing
                //      is off"
                // 2026-06-22 v17: ALSO add 24pt of top
                // padding here. The v16 fix
                // (.toolbar(.hidden, ...)) removed too
                // much — the user said 'now it's too
                // close to the top.' Smaller increment
                // than v16's full-bar removal.
                VStack(alignment: .leading, spacing: 10) {
                    Rectangle()
                        .fill(Color.gold)
                        .frame(width: 28, height: 2)
                    if let theme = session.theme {
                        Text(theme)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Label {
                        Text(session.date.formatted(date: .abbreviated, time: .shortened))
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "calendar")
                            .foregroundStyle(.gold)
                            .frame(width: 16)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    if let location = session.location {
                        Label {
                            Text(location)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } icon: {
                            Image(systemName: "mappin.and.ellipse")
                                .foregroundStyle(.gold)
                                .frame(width: 16)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                // 2026-06-22 v17: add 24pt top
                // padding back. The v16 fix
                // (.toolbar(.hidden, ...)) removed
                // too much — the user said 'now it's
                // too close to the top.' 24pt of
                // breathing room restores the visual
                // balance. Smaller increment than
                // v16's full-bar removal.
                .padding(.top, 24)
                .padding(.vertical, 16)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 20pt of breathing room below the
                // info card so the hero title ("Tonight
                // at the House") has visual separation.
                // Without this, the hero crashes into
                // the card and the layout feels cramped.
                .padding(.bottom, 20)

                // 2026-06-19: pre-claim "Your bank" hero
                // callout. Visible ONLY when the user
                // hasn't claimed their seat yet
                // (`currentMemberStatus == nil`). Per the
                // user's "just an idea, consult the UI
                // design/engineering skill for such
                // work" — applied the
                // `frontend-ui-engineering` skill's 5-axis
                // review:
                //
                // 1. **Composition (purpose-driven):**
                //    the bank callout is CONTEXTUAL
                //    ("here's what you bring to the
                //    table"), not the primary CTA. The
                //    "Tonight at the House" hero + chair
                //    row + claim CTA stay as the
                //    actionable elements. The bank
                //    callout appears ABOVE the hero (so
                //    the user sees their money first,
                //    then the game context).
                // 2. **No AI aesthetic:** not a generic
                //    "wallet balance" card. Uses the
                //    project's existing design tokens
                //    (Color.gold accent line, semantic
                //    typography hierarchy). The banknote
                //    icon (SF Symbol `banknote.fill`) is
                //    semantic, not decorative.
                // 3. **Design system:** semantic colors
                //    (.primary for the number, .secondary
                //    for the label, .tertiary for the
                //    caption). No raw hex values.
                // 4. **Typography:** banknote icon +
                //    "Your bank" label at .headline
                //    weight (visible heading); number at
                //    .title2.bold (matches the
                //    "Tonight at the House" hero
                //    weight); caption at .caption (helper
                //    text). Clear 3-tier hierarchy.
                // 5. **Spacing:** 12pt between the
                //    icon-label hstack and the number;
                //    16pt horizontal padding to share
                //    the leading edge with the info card
                //    + hero below; 20pt bottom padding
                //    so the hero has breathing room
                //    (matches the info card → hero
                //    spacing).
                //
                // Hidden once the user claims a seat:
                // per the purpose-driven-layouts rule,
                // each metric appears ONCE. After claim,
                // the net worth is shown in the hand
                // section's sub-stat — no duplication.
                if currentMemberStatus == nil,
                   let member = appState.currentMember {
                    let netWorth = member.netWorth ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle()
                            .fill(Color.gold)
                            .frame(width: 28, height: 2)
                        HStack(spacing: 6) {
                            Image(systemName: "banknote.fill")
                                .foregroundStyle(.gold)
                                .font(.headline)
                            Text("Your bank")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(netWorth)")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .foregroundStyle(.primary)
                                .contentTransition(.numericText())
                                .animation(.spring(response: 0.4), value: netWorth)
                            Text("CC")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Text("Available to play with once you've claimed a seat.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Hero title + cap status. 2026-06-19:
                // wrapped in `.padding(.horizontal, 16)`
                // to LEFT-ALIGN with the event-info card
                // above. The user's feedback: "left align
                // the 'Tonight at the House' heading with
                // the event info component. at the moment
                // the alignment is out." The card uses
                // `.padding(.horizontal, 16)` (line 341);
                // the hero needs the same to share the
                // leading edge with the theme + date +
                // location text.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tonight at the House")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("\(confirmedCount) of \(maxAttendees) seats claimed")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.gold)
                        // The "X of 12" counter rolls on every
                        // claim. Routed through the house spring
                        // (MICRO_INTERACTIONS.md Layer 0) so this
                        // counter, the chair-fill spring, and the
                        // buy-in/settlement animations all share
                        // the same curve. v0.1: was `.spring
                        // (duration: 0.4)` — same shape, codified.
                        .contentTransition(.numericText())
                        .animation(FeltMotion.chipSettle, value: confirmedCount)
                }
                // 2026-06-21 v15: add padding on top of
                // the hero + chairs. The user said:
                // "could we add more padding on top of
                // the claimed seats? It looks a
                // little bit too crowded." The
                // Felt Fluctuation card sits
                // immediately above the hero with no
                // breathing room. Per the emotional
                // design framework (visceral layer):
                // visual rhythm needs rest between
                // sections. 16pt gives the hero room
                // to feel like its own "moment."
                .padding(.top, 16)
                .padding(.horizontal, 16)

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
                            // 2026-06-19: per-chair admin
                            // remove-claim control. Small
                            // × button (top-right overlay)
                            // shown ONLY for filled chairs
                            // AND admins. Tapping sets
                            // `memberToRemove` to the
                            // chair's EventAttendance +
                            // shows the body-level
                            // confirmationDialog (with
                            // the 2-option picker per the
                            // user's design: "Apply no-show
                            // tax" / "Just Remove"). Empty
                            // chairs show no button (no
                            // member to remove).
                            //
                            // Per the `frontend-ui-engineering`
                            // skill's 5-axis review:
                            //  - Composition: per-chair
                            //    control (admin-only) lives
                            //    where the chair is — no
                            //    separate "attendees" list.
                            //  - No AI aesthetic: small
                            //    destructive icon (xmark
                            //    .circle.fill in red), not a
                            //    generic "remove" button.
                            //  - Design system: semantic
                            //    color (Color.red).
                            //  - Typography: N/A (icon only).
                            //  - Spacing: 4pt gap between
                            //    the × and the chair icon,
                            //    matching the existing
                            //    chair-name caption gap.
                            //
                            // The overlay pattern means the
                            // button doesn't affect the
                            // chair row's vertical layout
                            // (the chair + name stay aligned
                            // across all chairs regardless of
                            // whether the × is shown).
                            ZStack(alignment: .topTrailing) {
                                VStack(spacing: 4) {
                                    Image(systemName: "chair.fill")
                                        .font(.system(size: 30, weight: .medium))
                                        // 2026-06-20: chair color uses
                                        // `chairMembers.count` (the
                                        // filtered+sorted+matched list)
                                        // instead of `confirmedCount`
                                        // (the raw filter of attendance
                                        // for confirmed/checkedIn status).
                                        // Rationale: the chairMembers
                                        // is the FINAL state used for
                                        // rendering names; if a member
                                        // matches, the chair is gold.
                                        // This handles the edge case
                                        // where attendance has a row
                                        // but the filter doesn't match
                                        // (e.g., status mapping bug
                                        // we just diagnosed). The chair
                                        // row's data integrity is
                                        // coupled with the chairMembers
                                        // — using chairMembers.count
                                        // for the color too means they
                                        // stay in lockstep.
                                        .foregroundStyle(index < chairMembers.count ? Color.gold : Color.gray.opacity(0.35))
                                        .scaleEffect(index < chairMembers.count ? 1.0 : 0.95)
                                        .frame(maxWidth: .infinity)
                                        // Codified house spring (Layer 0). v0.1:
                                        // was `.spring(response: 0.4, dampingFraction:
                                        // 0.6)` — same shape, now consistent with
                                        // every other "value landed" beat in the app.
                                        .animation(FeltMotion.chipSettle, value: confirmedCount)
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
                                        Text(" ")
                                            .font(.caption2)
                                            .opacity(0)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                if appState.currentMember?.isAdminMember == true,
                                   index < chairMembers.count,
                                   index < sortedAttendance.count {
                                    Button {
                                        memberToRemove = sortedAttendance[index]
                                        showRemoveConfirm = true
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(.red)
                                            .background(Color.black.opacity(0.7))
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 4, y: -4)
                                    .accessibilityLabel("Remove \(chairMembers[index].name)'s seat claim")
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
                // 2026-06-22 v17: bump chair padding
                // from 8pt to 12pt. The user said:
                // "the padding around the chairs
                // isn't enough." The chairs had 8pt
                // above and below; 12pt gives more
                // breathing room. Smaller increment
                // than the prior turns' attempts —
                // per the 'first-attempt-bug-cascade-
                // pattern': after 3+ spacing-fix
                // attempts, smaller increments.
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
                        hapticPattern: .tick,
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
                        hapticPattern: .tick,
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
                        hapticPattern: .chipStack,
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
                    // gets a `chipStack` haptic on tap —
                    // the rising-burst beat that says "I
                    // am in the room." The haptic is the
                    // "satisfied" feedback the user asked
                    // for, and the pattern (not just an
                    // intensity) makes the seat-claim beat
                    // distinct from the looser neutral
                    // taps elsewhere in the app.
                    claimButton(
                        title: "Claim Your Seat",
                        systemImage: "checkmark.circle.fill",
                        tint: .gold,
                        hapticPattern: .chipStack,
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
        // 2026-06-19: removed the `header: { Text("Claim
        // your seat") }` block. The user's feedback:
        // "I've circled the labels I want gone as they
        // are redundant and just clutter the UI." The
        // section's content (the seat-claim chair row
        // + CTA) is the visual hero — the header text
        // was redundant with the "Tonight at the
        // House" hero title above it. The footer
        // (the cap explanation) stays — it carries
        // information the user actually needs.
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
    ///
    /// `hapticPattern` routes through `FeltHaptics`'s
    /// named vocabulary (see `MICRO_INTERACTIONS.md`
    /// Layer 0) rather than raw `UIImpactFeedbackGenerator`
    /// so every CTA in the app speaks the same tactile
    /// language. Seat claim → `chipStack` (the "I am
    /// in the room" beat); undo/leave → `tick` (light,
    /// neutral).
    @ViewBuilder
    private func claimButton(
        title: String,
        systemImage: String,
        tint: Color,
        hapticPattern: FeltHaptics.Pattern,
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
            // signal. Routes through FeltHaptics so the
            // Core Haptics vocabulary (chipStack / tick /
            // cashConfirm / etc.) is the single source of
            // truth for the whole app. v0.1: this replaced
            // raw `UIImpactFeedbackGenerator(style: .medium /
            // .light).impactOccurred()` calls.
            FeltHaptics.shared.play(hapticPattern)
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
        //
        // 2026-06-19: removed the big `\(hand)` CC
        // number that previously lived above the CTA.
        // The user's feedback: "the cash out doesn't
        // doesn't need the amount of CCs displayed as
        // the amount the member has at cashout isn't
        // the amount they has withdrawn. the cash out
        // amount is how much the member has after
        // playing the casino and social games." The
        // hero number was just `currentHand.workingHand`
        // (the withdrawn amount) — but the actual
        // cash-out amount depends on the chips still
        // on the table after play, which we don't
        // track yet. For v0 the cash-out section
        // shows the instructions + the CTA only;
        // the count happens in CashoutView (camera +
        // chip-count UI) once it's wired in.
        // 2026-06-19: gate the cash-out section on
        // `isAdmin || session.isActiveSession`
        // (in addition to the existing user-is-RSVP'd
        // check). Per the user's feedback: "the
        // 'cash out/settle the table' component
        // should be hidden for non admin users until
        // the session/event has started."
        //
        // Before this change: gated on
        // `session.isActiveSession && user is RSVP'd`
        // — non-admins AND admins both waited for the
        // session to start.
        //
        // After: non-admins still wait for
        // `session.isActiveSession` (the user's
        // intent — "for non admin users until the
        // session/event has started"). Admins can
        // see the cash-out section even pre-session
        // (useful for dry-runs + admin pre-staging).
        // Both groups still need to be RSVP'd (no
        // cash-out for someone who didn't claim a
        // seat — they don't have a working hand yet).
        //
        // Per the `frontend-ui-engineering` skill's
        // purpose-driven-layouts rule: don't surface
        // UI for states the user can't act on (a
        // non-admin pre-session can't cash out —
        // nothing to cash out yet, the session
        // hasn't happened).
        if session.isActiveSession ||
            appState.currentMember?.isAdminMember == true,
           let member = appState.currentMember,
           attendance.contains(where: { record in
               record.eventId == session.id &&
               record.memberId == member.id &&
               (record.status == .confirmed || record.status == .checkedIn)
           }) {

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

                    // Big "Settle the Table" CTA. Gold
                    // fill, full-width, with the v11
                    // ClaimButtonStyle press-scale. A
                    // `cashConfirm` haptic on tap — the
                    // heavy, clean thunk that says
                    // "value is about to land." The
                    // pattern signals the gravity of
                    // ending the night (the user's
                    // design: "playful and encouraging
                    // animations"); the magnitude-scaled
                    // variant isn't used here because
                    // the user hasn't entered a value
                    // yet at this point in the flow.
                    Button {
                        FeltHaptics.shared.play(.cashConfirm)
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
                    //
                    // 2026-06-19: removed the prior
                    // "WITHDRAWN" sub-stat below
                    // (which showed the same number as
                    // this hero — both displayed
                    // `currentHand.withdrawnTotal`).
                    // The user: "the your hand tonight
                    // and the withdrawn amount are the
                    // same metric—just different names—
                    // so this info is redundant. Merge
                    // these into ONE." The hero IS the
                    // withdrawn amount (working hand =
                    // withdrawn − cashed out, which
                    // equals withdrawn when nothing's
                    // been cashed out yet — the v0 state).
                    // Per `frontend-ui-engineering`'s
                    // purpose-driven-layouts rule: each
                    // metric appears ONCE. NET WORTH
                    // stays (it's a different concept —
                    // the in-bank balance, not the
                    // session's working amount).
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

                    // Sub-stats: Net worth (the
                    // in-bank balance). The prior
                    // "Withdrawn" sub-stat was removed
                    // (same metric as the hero — see
                    // comment above).
                    HStack(spacing: 16) {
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
                // 2026-06-19: removed the `header: {
                // Text("Current hand") }` block. The
                // user's feedback: "I've circled the
                // labels I want gone as they are
                // redundant and just clutter the UI."
                // The "Your hand tonight" + the big
                // number + the WITHDRAWN / NET WORTH
                // rows are the visual content — the
                // header text was redundant.
            } footer: {
                Text("Working hand = withdrawn minus cashed out for this session. Net worth is your in-bank balance — available to withdraw anytime.")
            }
        } else {
            // No current member — show a placeholder
            Section {
                Text("Sign in to see your hand.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                // 2026-06-19: removed the
                // `header: { Text("Current hand") }`
                // block (same reason as the
                // with-member branch above).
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

    // 2026-06-19: removed the entire
    // `attendeesSection` function. The "Who's
    // coming" public list was redundant with the
    // v12 names-under-chairs (commit 17c8f83).
    // The admin remove-claim functionality moved
    // to per-chair × buttons (admin-only) inside
    // rsvpSection's chair row. The .confirmationDialog
    // moved to the body level (above the struct
    // body) so the chair's button can trigger it.
    //
    // The function's deleted body was ~145 lines:
    // the Section header (with "Admin view" badge
    // for admins), the per-attendee rows with
    // name + status badge + (admin-only) Remove
    // button, the "No RSVPs yet. The House is
    // patient." empty state, and the embedded
    // .confirmationDialog with the prior (1-option)
    // "Remove (no-show tax applies)" button.
    //
    // The 2-option picker the user wants ("Apply
    // no-show tax" / "Just Remove") is now at the
    // body level — see the comment block there.

    // 2026-06-19: removed the broadcastTypeLabel
    // function. Dead code — paired with the removed
    // broadcast section. The function had no callers
    // after the section was deleted. If a future
    // broadcast deep-link path needs type
    // classification (briefing / reminder / recap),
    // a one-line switch at the call site is clearer
    // than a dedicated helper for 3 enum cases.

    private func load() async {
        // 2026-06-30 (DIAG PASS): top-of-function prints.
        // Captured in the user's xcode console, but only
        // one [BriefingView] load() ENTERED printed
        // since session 7278cbe — no subsequent
        // attendance query: line. Per
        // references/first-attempt-bug-cascade-pattern.md
        // (5-commit cascade example), after two fix
        // attempts without visible UI change, add
        // diagnostic prints at decision points so the
        // data tells us which hypothesis is true.
        //
        // Three predictions: if the patches shipped AND
        // the parent propagates activeSession, a second
        // load() fires with session.id=a8f67b9d-... AND
        // the attendance query logs. If only the entry
        // print fires (no attendance line) AND
        // activeSession's id is the new one, the
        // post-reload .task fire happened but load() is
        // silently failing between the print and the
        // query — that's the network/RLS class. If
        // activeSession's id is the OLD one AND load()
        // never fires a second time, the parent's
        // activeSession never propagated through
        // @Observable — SwiftUI view-bundle issue.
        //
        // Either way: the next console paste is the
        // ground truth; we get one signal to act on.
        let diagActiveSessionId = appState.activeSession?.id.uuidString ?? "nil"
        print("[diag] BriefingView.load() session.id=\(session?.id.uuidString ?? "nil"), appState.activeSession=\(diagActiveSessionId)")
        print("[BriefingView] load() ENTERED at \(Date())")
        isLoading = true
        defer { isLoading = false }
        // 2026-06-20: refresh the session if it's
        // expired (per the 4603 supabase-swift PR
        // #822 caveat). The 4603 opt-in (commit
        // d4bc5b7) emits the local session
        // regardless of validity. On a force-close
        // + reopen, the local session might be
        // expired — `auth.uid()` is null — and
        // every RLS-gated query in load() (the
        // members query + the event_attendance
        // query) returns 0 rows. The user sees
        // an empty chair even though the row IS in
        // the DB (verified 2026-06-20 at updated_at
        // 2026-06-19 23:39:34).
        //
        // The fix: call `ensureValidSession()`
        // before any RLS query. If the session
        // is expired, the helper refreshes it
        // (cheap if already valid — just a Bool
        // check; one network round-trip if
        // expired). After this, `auth.uid()`
        // returns the correct UUID, the RLS
        // queries work, the chair fills.
        //
        // Called on every load() — covers the
        // cold-start case (force-close + reopen
        // hits .task on mount, this is the first
        // chance to check the session before
        // any query fires). `refreshCurrentMember`
        // also calls this, so the rest of the
        // app benefits too.
        await appState.ensureValidSession()
        // 2026-06-20 (6th round on this bug): also
        // load the current member from Supabase.
        // The bug: on a force-close + reopen, the
        // auth state machine emits the local
        // session (per 4603 opt-in) but doesn't
        // rehydrate `currentMember`. The chair
        // fallback at line 391-393 (uses
        // `appState.currentMember` if
        // `members[record.memberId]` is nil) returns
        // nil because `currentMember` is nil. The
        // "Claim Your Seat" button shows by default
        // (`currentMemberStatus == nil`), the user
        // sees the option to claim again even though
        // they already claimed.
        //
        // The fix: call `loadCurrentMember()` (added
        // in this commit) to rehydrate `currentMember`
        // from Supabase. After
        // `ensureValidSession()` (above), the session
        // is valid, `auth.uid()` returns the correct
        // UUID, and the `authService.currentMember()`
        // query (which calls `fetchMember(id: session.user.id)`)
        // succeeds. `currentMember` is set, the chair
        // fallback works, `currentMemberStatus` is
        // computed correctly, the button shows the
        // right state ("Release Your Seat" or similar
        // instead of "Claim Your Seat").
        await appState.loadCurrentMember()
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
        // 2026-06-20: print the actual attendance query
        // results. The "load() ENTERED" diagnostic
        // (90ff600) confirmed the binary is fresh
        // and the load is firing. Now: is the
        // attendance query returning 0 rows, or is
        // it returning the row but the chair logic
        // filtering it out? This print tells us.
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
            print("[BriefingView] attendance query: session.id=\(session.id.uuidString), records.count=\(records.count), records=\(records)")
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
                    // P2 Beat 3 (MICRO_INTERACTIONS.md):
                    // detect working-hand-at-zero and
                    // present The Bank's offer. The
                    // plan is explicit: "At working-hand
                    // 0: the screen desaturates and
                    // vignettes, Felty's offer slides up
                    // under a loanWarning pulse." The
                    // latch (`hasShownLoanOffer`) ensures
                    // we don't re-present on every load()
                    // (which fires on tab switches, after
                    // buy-in settles, etc). The latch
                    // resets only when the user's hand
                    // goes positive — i.e. they've taken
                    // some action that moved value (a
                    // withdraw from net worth, or a
                    // cashout that yielded winnings).
                    if currentHand.workingHand == 0
                        && !hasShownLoanOffer
                        && appState.currentMember?.id != nil {
                        hasShownLoanOffer = true
                        // Small delay so the parent's
                        // animation finishes settling
                        // before the overlay appears —
                        // otherwise the desaturation
                        // stacks with the parent's own
                        // spring.
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        showingLoanOffer = true
                    } else if currentHand.workingHand > 0 {
                        // Reset the latch when the user
                        // is back in chips. They can be
                        // cleaned out again later this
                        // session and the offer will
                        // re-present — that's correct
                        // (the Bank waits for you to be
                        // tapped out, not once per app
                        // session).
                        hasShownLoanOffer = false
                    }
                }
            }
        } catch {
            // 2026-06-20: surface the error. The
            // previous `// Best effort` silently
            // swallowed any failure — including the
            // 4603 follow-up case (expired local
            // session, RLS queries return 401, the
            // `members` dict is empty, the chair is
            // empty after a close + reopen). The user
            // misdiagnosed this as "the action isn't
            // being stored in the database" (it IS —
            // the DB has the row, verified
            // 2026-06-20 at updated_at
            // 2026-06-19 23:39:34).
            //
            // The fix: print the error so the user
            // can see it in the xcode console (same
            // pattern as the rsvp() error surfacing
            // in `AppState`). A v0.1 follow-up could
            // also surface via
            // `appState.lastAuthError` + a briefing
            // error banner, but the console print
            // is the immediate ship-this-debug
            // signal.
            print("[BriefingView] load() failed: \(error.localizedDescription)")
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
