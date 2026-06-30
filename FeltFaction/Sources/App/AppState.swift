import Foundation
import AuthenticationServices
import CryptoKit
import Observation
import os
import Supabase

private let appLog = Logger(subsystem: "com.feltfaction.app", category: "app")

/// The global app state. Single source of truth for auth, role,
/// active season, and active session.
///
/// Driven by `@Observable` (iOS 17+). Inject via `.environment(appState)`
/// at the WindowGroup root.
@Observable
@MainActor
final class AppState {
    /// Auth state for the current user.
    ///
    /// **State machine (2026-06-17, post `d6879b4`):**
    /// - `.unknown` — initial, before `refreshAuth()` runs
    /// - `.signedOut` — no user session; WelcomeView
    /// - `.signedIn(Role)` — session exists, member has an
    ///   `invite_key` set; full access to MainTabView
    /// - `.vaultLocked(Role)` — session exists, member has NO
    ///   `invite_key`; InvitationGateView ("the vault") blocks
    ///   access to MainTabView until the user enters a valid
    ///   code
    ///
    /// The vault state replaces the previous "must enter the
    /// code BEFORE Sign in with Apple" pattern. Returning
    /// users whose Supabase session expired re-sign in and
    /// land in `.signedIn` directly (the DB remembers their
    /// `invite_key`). New users sign in and land in
    /// `.vaultLocked` — they enter the code, the DB updates,
    /// they unlock to `.signedIn`.
    enum AuthState: Equatable {
        case unknown                  // not yet determined (boot)
        case signedOut                // no user session
        case signedIn(Role)           // session exists, member is fully onboarded
        case vaultLocked(Role)        // session exists, but invite_key is nil
    }

    /// User role. Drives the navigation (admin sees admin tabs).
    enum Role: String, Codable, Equatable {
        case member
        case admin
    }

    /// Current auth state.
    var authState: AuthState = .unknown

    /// The current member (after sign-in). Populated from Supabase.
    var currentMember: Member?
    /// The Apple identity token from the most recent
    /// The Apple identity token from the most recent
    /// Sign in with Apple. Used by the rsvp Edge
    /// Function (which validates the Apple JWT
    /// server-side, bypassing Supabase RLS).
    /// Cleared on signOut.
    var storedAppleIDToken: String?  // internal: AppleSignInDelegate reads/writes


    /// The pending invite, set when a Universal Link / manual code
    /// is validated. Cleared after the user signs in (or if the
    /// invite is invalid).
    var pendingInvite: Invite?

    /// The active season (populated from Supabase on sign-in).
    var activeSeason: Season?

    /// 2026-06-18 v11: all available seasons (for the
    /// admin's "set active season" picker in Settings).
    /// Populated by `loadAllSeasons()` on sign-in and on
    /// `setActiveSeason()`. Includes both active and
    /// pending seasons; the picker shows all of them.
    var allSeasons: [Season] = []

    /// The per-session member cap. v10 design (2026-06-18):
    /// "set by the adimins in the settings page" + "have
    /// a visual of seats where the gold ones represent
    /// the ones that are taken and the grey ones are the
    /// ones the members can RSVP to claim."
    ///
    /// **2026-06-18 update:** the cap is now persisted to
    /// `seasons.member_cap` (the user ran the SQL migration).
    /// The in-memory default of 12 is the fallback when
    /// the column is null (for backward compatibility with
    /// pre-migration seasons). The BriefingView reads from
    /// `appState.activeSeason?.resolvedMemberCap` (which
    /// is `member_cap ?? 12`), and the Settings → Season
    /// settings Stepper writes through
    /// `appState.updateMemberCap(seasonId:newCap:)`.
    ///
    /// This `memberCap` property is retained as a
    /// write-cache: when the Stepper updates the cap, it
    /// first updates this property (so the UI reflects
    /// the change instantly), then writes to the DB
    /// (the persisted value lands via loadActiveSeason's
    /// refresh). After the loadActiveSeason refresh,
    /// the in-memory copy is reconciled with the DB.
    /// The 12 default is the v1 plan's "Felt Faction's
    /// 12-person cap" hard cap.
    var memberCap: Int = 12

    /// The active session — the most recent event with status 'active'
    /// or 'planned' in the near future.
    var activeSession: Session?

    /// The auth service.
    let authService: AuthService  // internal — AppleSignInDelegate (sibling class) needs access

    /// The sign-in manager (for Apple/Google flows).
    let signInManager = SignInManager()

    /// The last auth error to surface in the UI.
    var lastAuthError: String?

    /// Whether a sign-in is in progress.
    var isSigningIn: Bool = false

    init(authService: AuthService = AuthService()) {
        self.authService = authService
        signInManager.delegate = self
        Task { await refreshAuth() }
    }

    // MARK: - Auth lifecycle

    /// Re-check the auth state with Supabase. Called on app launch
    /// and after sign-in / sign-out events.
    ///
    /// Routes the user to the right landing screen based on
    /// their `invite_key`:
    /// - Has `invite_key` → `.signedIn(role)` → MainTabView
    /// - No `invite_key` → `.vaultLocked(role)` → InvitationGateView
    func refreshAuth() async {
        do {
            // 2026-06-24: use the OAuth-identity lookup
            // path instead of fetchMember(id: session.user.id).
            // The session.user.id is the Apple subject UUID;
            // the member row's id may be a DIFFERENT UUID
            // (the original onboarding UUID from when
            // the row was created). Per commit 1631211's
            // pattern, the OAuth identity is the natural
            // cross-table key.
            // For users who signed in with a prior broken
            // build (oauth_subject=""), there's an
            // orphan row in the DB — the OAuth-identity
            // lookup won't find it (subject is empty),
            // but the row will be cleaned up by a
            // follow-up migration. For NEW sign-ins
            // (after commit 0f47d55 fixed the subject
            // flow), the lookup finds the row and
            // refreshAuth routes correctly.
            let session = try await authService.client.auth.session
            // 2026-06-24 (revised): the OAuth subject is
            // NOT session.user.id (which is the Supabase
            // auth.users UUID). It's in
            // identities[].identityData["sub"] — the
            // value the OAuth provider (Apple) sent as
            // the stable subject. For Apple sign-in, this
            // is a string like
            // "000417.a617028500354e038cda2d22d8a3dbad.0229".
            // This must match the value written to
            // members.oauth_subject by the sign-in flow.
            // (Discovered via user's diagnostic query
            // showing oauth_subject = that format.)
            let identity = session.user.identities?.first { $0.provider == "apple" }
            let subject: String = identity?.identityData?["sub"]?.value as? String ?? session.user.id.uuidString
            let provider = identity?.provider ?? "apple"
            // Try OAuth-identity lookup first; fall back
            // to id lookup for backwards compatibility
            // with prior sign-ins where the subject was
            // empty (those rows have id = the Apple
            // subject).
            //
            // 2026-06-24: can't use ?? here because
            // currentMemberByID() is async and ??'s
            // right-hand side is an autoclosure (not
            // concurrent). Use if let instead.
            var member = try await authService.fetchMemberByOAuth(
                provider: provider,
                subject: subject
            )
            if member == nil {
                member = try await authService.currentMemberByID()
            }
            if let member = member {
                self.currentMember = member
                let role: Role = member.isAdmin == true ? .admin : .member
                if member.inviteKey == nil {
                    // Returning user with no invite on file (or
                    // brand-new user who just signed in) → vault.
                    self.authState = .vaultLocked(role)
                } else {
                    // Returning user with a valid invite → straight
                    // in. The DB remembers.
                    self.authState = .signedIn(role)
                }
                await loadActiveSeason()
                // 2026-06-18 v11: also load all
                // available seasons for the "set
                // active season" picker in Settings.
                await loadAllSeasons()
                await loadActiveSession()
            } else {
                self.authState = .signedOut
            }
        } catch {
            self.authState = .signedOut
        }
    }

    /// Sign out the current user.
    ///
    /// **The 2026-06-17 sign-out→sign-in bug fix:** the original
    /// signOut cleared currentMember / activeSeason / activeSession
    /// and set authState = .signedOut, but did NOT reset three
    /// session-stateful flags. After signOut, the WelcomeView's
    /// Sign in with Apple button was `.disabled(appState.isSigningIn)`,
    /// and `isSigningIn` could be left in `true` from a hung prior
    /// signIn (defer never ran, e.g., a network call that timed out
    /// silently). The user would see the gold button stay greyed
    /// out. Same class of bug: a stale `pendingInvite` from a prior
    /// Universal Link would also carry over, and a stale
    /// `lastAuthError` from a failed prior signIn would be visible
    /// on the next sign-in attempt. All three are session-scoped
    /// and must be cleared at signOut.
    func signOut() async {
        do {
            try await authService.signOut()
        } catch {
            // Logged but not surfaced — sign-out should be best-effort.
        }
        // Reset ALL session-scoped state. The four below are
        // explicitly cleared; isSigningIn / pendingInvite /
        // lastAuthError were the bug — they were session-leak
        // risks because nothing else in the lifecycle resets them.
        self.currentMember = nil
        self.activeSeason = nil
        self.activeSession = nil
        self.isSigningIn = false
        self.pendingInvite = nil
        self.lastAuthError = nil
        self.authState = .signedOut
    }

    // MARK: - Active season + session

    /// Load the active season from Supabase. Called on sign-in
    /// and on pull-to-refresh in the Standings view.
    func loadActiveSeason() async {
        do {
            let adminService = AdminService()
            let seasons = try await adminService.listSeasons()
            self.activeSeason = seasons.first { $0.status == .active }
                ?? seasons.first { $0.status == .pending }
        } catch {
            // Best effort — Standings view handles the missing-season case
        }
    }

    /// Load the active session from Supabase. The active session
    /// is the most recent event with status 'active' or 'planned'
    /// in the near future (next 24h).
    func loadActiveSession() async {
        do {
            struct EventLite: Codable {
                let id: UUID
                let date: Date
                let theme: String?
                let location: String?
                let status: String?
                let current_phase: String?
                let phase_started_at: Date?
                let broadcast_status: String?
                let last_broadcast_at: Date?
                let created_at: Date?
                let updated_at: Date?
            }
            // Get the next 24h of events with status 'active' or 'planned'
            let now = Date()
            let tomorrow = now.addingTimeInterval(86_400)
            let events: [EventLite] = try await authService.client
                .from("events")
                .select("id, date, theme, location, status, current_phase, phase_started_at, broadcast_status, last_broadcast_at, created_at, updated_at")
                .in("status", values: ["planned", "active", "settling"])
                .lte("date", value: tomorrow)
                .order("date", ascending: true)
                .limit(1)
                .execute()
                .value
            if let event = events.first {
                self.activeSession = Session(
                    id: event.id,
                    date: event.date,
                    theme: event.theme,
                    location: event.location,
                    status: Session.Status(rawValue: event.status ?? ""),
                    createdAt: event.created_at,
                    broadcastStatus: event.broadcast_status,
                    lastBroadcastAt: event.last_broadcast_at,
                    currentPhase: event.current_phase.flatMap { Session.Phase(rawValue: $0) },
                    phaseStartedAt: event.phase_started_at,
                    updatedAt: event.updated_at
                )
            } else {
                self.activeSession = nil
            }
        } catch {
            self.activeSession = nil
        }
    }

    // MARK: - RSVP (v10)

    /// RSVP a member to an event. Writes a row to
    /// `event_attendance` (the production Felt Faction
    /// table that backs the Briefing's "Who's coming"
    /// list). Idempotent: if the member is already RSVP'd,
    /// the call is a no-op (the `event_attendance` table
    /// is expected to have a unique constraint on
    /// `(event_id, member_id)`).
    ///
    /// **v10 waitlist (2026-06-18):** the `status`
    /// parameter is the new piece. When the cap is full,
    /// the caller (BriefingView) passes `status: "waitlist"`
    /// and the row goes into the queue. The queue is
    /// FIFO-ordered by `created_at` (oldest first). The
    /// auto-promote trigger is a follow-up — for v0,
    /// manual promotion is the operator's job (or a
    /// future Postgres trigger).
    ///
    /// **v0 schema:** the existing `event_attendance.status`
    /// is a string column, so 'waitlist' is a value-level
    /// addition (no migration needed). The iOS code
    /// supports 'confirmed' and 'waitlist' as the two
    /// valid RSVP statuses. 'checked_in' is the post-
    /// session status, set by the admin's live
    /// settlement flow.
    /// Fetch the current Supabase access token (the JWT minted
    /// at sign-in), refreshing the session first if it has
    /// expired. Returns nil if there is no valid session — i.e.
    /// the user is not signed in, or the refresh token is also
    /// dead. Unlike the Apple identity token, the Supabase
    /// session IS persisted by the SDK across cold starts, so
    /// this works even when `storedAppleIDToken` is empty.
    private func fetchAccessToken() async -> String? {
        do {
            var session = try await authService.client.auth.session
            if session.isExpired {
                _ = try await authService.client.auth.refreshSession()
                session = try await authService.client.auth.session
            }
            return session.accessToken
        } catch {
            appLog.error("fetchAccessToken failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func rsvp(eventId: UUID, memberId: UUID, status: String = "confirmed") async {
        // 2026-06-25 (take 5): per concepts/diag-full-jwt-empty-jwt-
        // context-confirmed, the iOS SDK's persisted Supabase
        // session has a valid JWT, but the Apple identity
        // token (which `storedAppleIDToken` captures) is
        // NOT persisted — only the Supabase tokens are.
        // The fix: use the Supabase access token (read from
        // the session) as the primary, drop the apple_token
        // path entirely. The Edge Function accepts the
        // access_token and decodes the sub claim to identify
        // the member.
        let accessToken = await fetchAccessToken()
        guard let accessToken = accessToken else {
            appLog.error("rsvp failed: no Supabase access token (user not signed in)")
            return
        }

        let supabaseURL = BuildConfig.supabaseURL
        guard let url = URL(string: "\(supabaseURL)/functions/v1/rsvp-seat") else {
            appLog.error("rsvp failed: invalid Edge Function URL")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The Functions gateway's verify_jwt requires a real
        // `Authorization: Bearer <jwt>` — the raw anon key with no
        // "Bearer " prefix is rejected with UNAUTHORIZED_INVALID_
        // JWT_FORMAT. Use the user's access token as the Bearer
        // (a valid project-signed JWT); apikey stays the anon key.
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(BuildConfig.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let body: [String: String] = [
            "event_id": eventId.uuidString,
            "access_token": accessToken,
            "status": status
        ]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            appLog.error("rsvp failed: could not encode request body — \(error, privacy: .public)")
            return
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                appLog.error("rsvp failed: invalid HTTP response")
                return
            }
            if httpResponse.statusCode != 200 {
                let bodyText = String(data: data, encoding: .utf8) ?? "<no body>"
                appLog.error("rsvp failed: HTTP \(httpResponse.statusCode, privacy: .public) — \(bodyText, privacy: .public)")
                return
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = json["ok"] as? Bool, ok {
                appLog.info("rsvp succeeded via Edge Function")
            } else {
                let bodyText = String(data: data, encoding: .utf8) ?? "<no body>"
                appLog.error("rsvp failed: Edge Function returned not-ok — \(bodyText, privacy: .public)")
            }
        } catch {
            appLog.error("rsvp failed: URLSession error — \(error, privacy: .public)")
        }
    }

        /// Cancel an RSVP. Deletes the `event_attendance` row
    /// for `(eventId, memberId)`. Idempotent: if no row
    /// exists, the delete is a no-op.
    func cancelRSVP(eventId: UUID, memberId: UUID) async {
        do {
            try await authService.client
                .from("event_attendance")
                .delete()
                .eq("event_id", value: eventId.uuidString)
                .eq("member_id", value: memberId.uuidString)
                .execute()
        } catch {
            appLog.error("cancelRSVP failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Check if a member is currently RSVP'd to an event.
    /// Returns true iff a row exists in `event_attendance`
    /// with `event_id = X AND member_id = Y AND status IN
    /// ('confirmed', 'checked_in', 'waitlist')`.
    ///
    /// The `'waitlist'` inclusion (added 2026-06-18) is
    /// critical: a member on the waitlist is ALSO RSVP'd
    /// (they've claimed a queue spot). Excluding waitlist
    /// would let a user accidentally double-RSVP (going
    /// from "join waitlist" to "confirm" by re-tapping).
    /// The view distinguishes confirmed vs. waitlist by
    /// looking at the specific status (via the attendance
    /// array's `status` field), not by this boolean.
    ///
    /// Used by `BuyInView` for the view-level RSVP gate
    /// (per the v10 design: "the buy in option should be
    /// avaliable until the user has rsvp'd"). The Briefing
    /// tab also has a button-level gate, but the view-level
    /// check is the durable enforcement — even if a stale
    /// Briefing re-enables the button somehow, the BuyInView
    /// itself will refuse the write.
    func isRSVPd(eventId: UUID, memberId: UUID) async -> Bool {
        do {
            struct AttendanceCheck: Codable {
                let id: UUID
            }
            let rows: [AttendanceCheck] = try await authService.client
                .from("event_attendance")
                .select("id")
                .eq("event_id", value: eventId.uuidString)
                .eq("member_id", value: memberId.uuidString)
                .in("status", values: ["confirmed", "checked_in", "waitlist"])
                .limit(1)
                .execute()
                .value
            return !rows.isEmpty
        } catch {
            appLog.error("isRSVPd failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Count the waitlist size for an event. Used by
    /// the Briefing's "X waitlisted" badge (TARS
    /// additional idea #1).
    ///
    /// Returns the count of `event_attendance` rows with
    /// `event_id = X AND status = 'waitlist'`. The order
    /// (FIFO by `created_at`) is not used for the count,
    /// only for the per-position display (which v0
    /// doesn't render).
    func waitlistCount(eventId: UUID) async -> Int {
        do {
            struct CountRow: Codable {
                let id: UUID
            }
            let rows: [CountRow] = try await authService.client
                .from("event_attendance")
                .select("id")
                .eq("event_id", value: eventId.uuidString)
                .eq("status", value: "waitlist")
                .execute()
                .value
            return rows.count
        } catch {
            appLog.error("waitlistCount failed: \(error.localizedDescription, privacy: .public)")
            return 0
        }
    }

    /// Check the current member's RSVP status for an
    /// event. Returns the status string ('confirmed',
    /// 'waitlist', or nil if not RSVP'd). The view uses
    /// this to distinguish the three states for the RSVP
    /// button (no row → RSVP, confirmed → Cancel, waitlist
    /// → Leave waitlist).
    func currentRSVPStatus(eventId: UUID, memberId: UUID) async -> String? {
        do {
            struct StatusRow: Codable {
                let status: String
            }
            let rows: [StatusRow] = try await authService.client
                .from("event_attendance")
                .select("status")
                .eq("event_id", value: eventId.uuidString)
                .eq("member_id", value: memberId.uuidString)
                .in("status", values: ["confirmed", "checked_in", "waitlist"])
                .limit(1)
                .execute()
                .value
            return rows.first?.status
        } catch {
            appLog.error("currentRSVPStatus failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Pending invites (admin, v10)

    /// Load the pending (unused, unexpired) invite codes
    /// for the admin's "manage" view. The list is global
    /// (not filtered to the current admin) because the
    /// admin needs to see the full picture of who's been
    /// invited but hasn't joined yet.
    ///
    /// Per the v10 design (2026-06-18): "the admins should
    /// also be able to see the pending inviations on the
    /// invite screen. along with having the ability to
    /// cancel invitations."
    func loadPendingInvites() async -> [Invite] {
        do {
            // 2026-06-18 fix (was: v10 batch introduced a
            // .is("used_at", value: "null") call that
            // doesn't compile on supabase-swift v2 — the
            // v2 .is() overload only accepts Bool?, not
            // String "null"). Filter the "is null" / "is
            // expired" checks in Swift instead of SQL.
            // 50 rows is small; the client-side filter
            // cost is negligible.
            let allInvites: [Invite] = try await authService.client
                .from("felty_invite_codes")
                .select()
                .order("created_at", ascending: false)
                .limit(50)
                .execute()
                .value
            return allInvites.filter { invite in
                invite.usedAt == nil
                && (invite.expiresAt == nil || invite.expiresAt! > Date())
            }
        } catch {
            appLog.error("loadPendingInvites failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Cancel an invite. Deletes the row from
    /// `felty_invite_codes`. The user explicitly said
    /// "have the ability to cancel invitations."
    ///
    /// **Note on audit trail:** DELETE loses the audit
    /// trail (who cancelled what, when). If the user
    /// wants a real audit, the v10 follow-up is to add
    /// a `cancelled_at` column + a `cancelled_by` column
    /// and soft-delete instead. For v0, DELETE is the
    /// simplest semantic and matches the user's literal
    /// ask. If the production schema requires
    /// soft-delete (e.g., for compliance), this method
    /// would need to update instead of delete.
    func cancelInvite(inviteId: UUID) async {
        do {
            try await authService.client
                .from("felty_invite_codes")
                .delete()
                .eq("id", value: inviteId.uuidString)
                .execute()
        } catch {
            appLog.error("cancelInvite failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Season settings (v10)

    /// Update the season's starting chip allocation.
    /// v10 design (2026-06-18): "the admins can change
    /// the amount of CCs a new user starts with/the
    /// amount of CCs all members start with at the
    /// beginning of a season."
    ///
    /// This updates the existing `seasons.starting_chip_allocation`
    /// column (added in the v1 migration, commit
    /// `d6879b4` per the migration comment "X chips per
    /// member at season start"). The change is per-season
    /// — it does NOT retroactively update existing
    /// members' `net_worth` (that's a separate v10
    /// follow-up: "season reset" bulk action that sets
    /// all members' net_worth to the new amount).
    ///
    /// Errors are propagated (thrown) so the Settings
    /// view can surface them inline.
    func updateSeasonStart(seasonId: UUID, newStart: Int) async throws {
        struct SeasonStartUpdate: Encodable {
            let starting_chip_allocation: Int
        }
        try await authService.client
            .from("seasons")
            .update(SeasonStartUpdate(starting_chip_allocation: newStart))
            .eq("id", value: seasonId.uuidString)
            .execute()

        // Refresh the in-memory copy so the Settings view
        // reflects the new value without a manual reload.
        if activeSeason?.id == seasonId {
            // Update the local activeSeason's startingChipAllocation
            // by re-querying. The simplest path: re-call
            // loadActiveSeason. The heavier path: mutate
            // activeSeason directly. The re-query is safer
            // (no chance of a partial update) and the cost
            // is one extra network round-trip per save.
            await loadActiveSeason()
        }
    }

    /// Update the season's per-session member cap.
    /// v10 design (2026-06-18): "a cap for the number
    /// of members that can attend the session—set by
    /// the adimins in the settings page."
    ///
    /// Writes to `seasons.member_cap` (the column the
    /// user added via SQL migration on 2026-06-18).
    /// The BriefingView's seat visual reads from the
    /// active season's `resolvedMemberCap` (which is
    /// `member_cap ?? 12`).
    func updateMemberCap(seasonId: UUID, newCap: Int) async throws {
        struct MemberCapUpdate: Encodable {
            let member_cap: Int
        }
        try await authService.client
            .from("seasons")
            .update(MemberCapUpdate(member_cap: newCap))
            .eq("id", value: seasonId.uuidString)
            .execute()

        if activeSeason?.id == seasonId {
            await loadActiveSeason()
        }
    }

    /// Update the season's length (in days). v11
    /// design (2026-06-18, the user's "season controls
    /// in settings" ask): "length (quartly, biannually,
    /// annually) of season."
    ///
    /// Writes to `seasons.length_days` (the column
    /// added in the v1 plan's migration). The Picker
    /// in Settings → Season settings lets the admin
    /// pick from three presets (Quarterly = 90,
    /// Biannually = 180, Annually = 365) or any
    /// custom value via a Stepper in a follow-up.
    /// The length drives the season's calendar —
    /// the season_end_at is `start_at + length_days`,
    /// so this controls the deadlines for the buy-in
    /// / cash-out flow, the standings table reset,
    /// and the badge award at season close.
    func updateSeasonLength(seasonId: UUID, newLengthDays: Int) async throws {
        struct SeasonLengthUpdate: Encodable {
            let length_days: Int
        }
        try await authService.client
            .from("seasons")
            .update(SeasonLengthUpdate(length_days: newLengthDays))
            .eq("id", value: seasonId.uuidString)
            .execute()

        if activeSeason?.id == seasonId {
            await loadActiveSeason()
        }
    }

    // MARK: - Awards (v10)

    /// Compute the current front-runner for each of the
    /// four awards in the given season. Per the v10
    /// design (2026-06-18): "display on the standing the
    /// current front-runners for the badges like whale,
    /// phoenix etc—and update these as the badges shift
    /// hands."
    ///
    /// The four awards (per the v1 plan's SeasonAward):
    /// - **Whale:** highest net worth (just the top of
    ///   the leaderboard)
    /// - **Veteran:** most sessions attended (count of
    ///   `event_attendance` per member)
    /// - **Phoenix:** paid off a loan with interest
    ///   (the redemption arc; members with a paid_off
    ///   loan that had `accrued_interest > 0`)
    /// - **Drowning:** most outstanding loan balance
    ///   (the bottom of the loan table; the most debt)
    ///
    /// Returns a dictionary keyed by award type. The
    /// value is optional — an award type with no
    /// eligible member (e.g., no paid-off loans for
    /// Phoenix, or no loans at all for Drowning) has
    /// `nil`. The StandingView handles the nil case
    /// (shows "—" or hides the row).
    ///
    /// v0 limitation: this is computed on every
    /// `load()` call (not subscribed in real time).
    /// A future v10 follow-up could add a Supabase
    /// Realtime subscription for live updates.
    func loadAwardFrontRunners(seasonId: UUID) async -> [SeasonAward.AwardType: [AwardFrontRunner]] {
        // 2026-06-21 v13: option D (split the badge) —
        // when there's a tie, return ALL tied members
        // instead of just the first. The StandingsView
        // renders one row per tied member ("co-leader"
        // caption if 2+). The user's prior first-match-wins
        // behavior hid the second tied leader entirely.
        //
        // The diagnostic also flipped — the
        // "non-nil count" metric doesn't apply when the
        // value is an array. We use
        // "awards-with-runners" instead (count of awards
        // whose runner array is non-empty).
        appLog.debug("loadAwardFrontRunners ENTERED seasonId=\(seasonId.uuidString, privacy: .public)")
        var result: [SeasonAward.AwardType: [AwardFrontRunner]] = [:]

        // Whale: highest net worth. Find ALL members tied
        // for the max (option D — split the badge).
        do {
            let adminService = AdminService(client: authService.client)
            let allMembers = try await adminService.listMembers()
            let maxCC = (allMembers.map { $0.netWorth ?? 0 }.max() ?? 0)
            let topMembers = allMembers.filter { ($0.netWorth ?? 0) == maxCC }
            result[.whale] = topMembers.map { member in
                AwardFrontRunner(
                    awardType: .whale,
                    memberId: member.id,
                    memberName: member.name,
                    value: Double(member.netWorth ?? 0),
                    contextLabel: "Net worth"
                )
            }
        } catch {
            appLog.error("loadAwardFrontRunners whale: \(error.localizedDescription, privacy: .public)")
        }

        // Veteran: most sessions attended. Find ALL members
        // tied for the max attendance count.
        do {
            struct AttendanceRow: Codable {
                let member_id: UUID
            }
            let rows: [AttendanceRow] = try await authService.client
                .from("event_attendance")
                .select("member_id")
                .in("status", values: ["confirmed", "checked_in"])
                .execute()
                .value
            var counts: [UUID: Int] = [:]
            for row in rows {
                counts[row.member_id, default: 0] += 1
            }
            let maxCount = counts.values.max() ?? 0
            let topIds = counts.filter { $0.value == maxCount }.map { $0.key }

            let adminService = AdminService(client: authService.client)
            let members = try await adminService.listMembers()
            let topMembers = members.filter { topIds.contains($0.id) }
            result[.veteran] = topMembers.map { member in
                AwardFrontRunner(
                    awardType: .veteran,
                    memberId: member.id,
                    memberName: member.name,
                    value: Double(counts[member.id] ?? 0),
                    contextLabel: "Sessions attended"
                )
            }
        } catch {
            appLog.error("loadAwardFrontRunners veteran: \(error.localizedDescription, privacy: .public)")
        }

        // Phoenix: paid off a loan with interest. The
        // redemption arc. Find ALL members tied for the
        // highest total interest paid.
        do {
            struct PaidOffLoan: Codable {
                let member_id: UUID
                let accrued_interest: Int
                let principal: Int
            }
            let rows: [PaidOffLoan] = try await authService.client
                .from("loans")
                .select("member_id, accrued_interest, principal")
                .eq("season_id", value: seasonId.uuidString)
                .eq("is_paid_off", value: "true")
                .gt("accrued_interest", value: 0)
                .execute()
                .value
            var totals: [UUID: Int] = [:]
            for row in rows {
                totals[row.member_id, default: 0] += row.accrued_interest
            }
            let maxInterest = totals.values.max() ?? 0
            let topIds = totals.filter { $0.value == maxInterest }.map { $0.key }

            let adminService = AdminService(client: authService.client)
            let members = try await adminService.listMembers()
            let topMembers = members.filter { topIds.contains($0.id) }
            result[.phoenix] = topMembers.map { member in
                AwardFrontRunner(
                    awardType: .phoenix,
                    memberId: member.id,
                    memberName: member.name,
                    value: Double(totals[member.id] ?? 0),
                    contextLabel: "CC of interest paid off"
                )
            }
        } catch {
            appLog.error("loadAwardFrontRunners phoenix: \(error.localizedDescription, privacy: .public)")
        }

        // Drowning: most outstanding loan balance. Find ALL
        // members tied for the highest debt.
        do {
            struct ActiveLoan: Codable {
                let member_id: UUID
                let principal: Int
                let accrued_interest: Int
                let outstanding_balance: Int?
            }
            let rows: [ActiveLoan] = try await authService.client
                .from("loans")
                .select("member_id, principal, accrued_interest, outstanding_balance")
                .eq("season_id", value: seasonId.uuidString)
                .eq("is_paid_off", value: "false")
                .execute()
                .value
            var totals: [UUID: Int] = [:]
            for row in rows {
                let outstanding = row.outstanding_balance
                    ?? (row.principal + row.accrued_interest)
                totals[row.member_id, default: 0] += outstanding
            }
            let maxDebt = totals.values.max() ?? 0
            let topIds = totals.filter { $0.value == maxDebt }.map { $0.key }

            let adminService = AdminService(client: authService.client)
            let members = try await adminService.listMembers()
            let topMembers = members.filter { topIds.contains($0.id) }
            result[.drowning] = topMembers.map { member in
                AwardFrontRunner(
                    awardType: .drowning,
                    memberId: member.id,
                    memberName: member.name,
                    value: Double(totals[member.id] ?? 0),
                    contextLabel: "CC of outstanding debt"
                )
            }
        } catch {
            appLog.error("loadAwardFrontRunners drowning: \(error.localizedDescription, privacy: .public)")
        }

        return result
        // 2026-06-21 v13: diagnostic print to confirm
        // what the dictionary looks like at exit. If
        // this shows 4 nils despite the prior whale/
        // veteran queries succeeding, the bug is in
        // the merge into self.awardFrontRunners.
    }

    /// Load the season-end "permanent" awards (the hall
    /// of fame). Reads from `season_awards` (the v1
    /// plan's table that records the final winner per
    /// (season, award_type) at season close).
    ///
    /// Per the user's v10 design: "once the season is
    /// over the badges become perminate and get awarded
    /// like the whale of season 1 (2026)—to add a sense
    /// of rapport."
    ///
    /// Returns a list of `PermanentAward` (flattened
    /// with the season + member names for display).
    /// The StandingView renders these as "Whale of
    /// Season 1 (2026)" rows in the "Season hall of
    /// fame" section.
    ///
    /// **v0 limitation:** the season_awards table is
    /// written to by an external system (probably an
    /// admin-triggered Edge Function or a SQL trigger
    /// on season close). The iOS app only reads. If
    /// the table is empty (no season has ended yet),
    /// 2026-06-18 v13: per-member loan repayment totals
    /// for the Phoenix projection. Same query shape as
    /// the existing AppState methods (loadAwardFrontRunners,
    /// loadWithdrawalLedger, etc) — owns the Supabase
    /// access so the StandingsViewModel doesn't need
    /// to reach into authService (which is private).
    ///
    /// Returns `[UUID: Int]` (member_id → total loan
    /// repayment amount in CC) for the given season.
    /// Loan repayments are stored as negative amounts
    /// in the transactions table; we use abs() so the
    /// count is positive.
    ///
    /// On Supabase error, prints to stdout + returns
    /// an empty dict (graceful degradation — the v12
    /// projection falls back to the current leader
    /// when the query fails).
    ///
    /// The StandingsViewModel's projectPhoenix() calls
    /// this. The ownership boundary (AppState owns
    /// Supabase access, ViewModel owns presentation)
    /// follows the existing codebase pattern
    /// (loadAwardFrontRunners, loadWithdrawalLedger).
    func loadLoanRepaymentTotals(seasonId: UUID) async -> [UUID: Int] {
        struct TxnRow: Codable {
            let member_id: UUID
            let amount: Int
        }
        do {
            let rows: [TxnRow] = try await authService.client
                .from("transactions")
                .select("member_id, amount")
                .eq("season_id", value: seasonId.uuidString)
                .eq("category", value: "loan_repayment")
                .execute()
                .value
            var totals: [UUID: Int] = [:]
            for row in rows {
                totals[row.member_id, default: 0] += abs(row.amount)
            }
            return totals
        } catch {
            appLog.error("loadLoanRepaymentTotals failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    /// 2026-06-18 v13: per-member session attendance
    /// counts for the Veteran projection. Counts
    /// confirmed/checkedIn event_attendance rows
    /// for events within the given season.
    ///
    /// Returns `[UUID: Int]` (member_id → sessions
    /// attended count). Same error handling as
    /// loadLoanRepaymentTotals (print + return [:]).
    ///
    /// The join is client-side (event_attendance
    /// doesn't have season_id, but events does —
    /// same pattern as loadAwardFrontRunners' veteran
    /// query).
    /// 2026-06-18 v13 build fix v7: per-member
    /// attendance read for the current member.
    /// Used by ArchiveView's "only show sessions
    /// I attended" filter. Returns the list of
    /// confirmed/checkedIn attendance rows for
    /// the current member (across ALL events
    /// — the caller filters further if needed
    /// by season).
    ///
    /// The previous v12 commit's filter logic
    /// referenced `appState.myAttendance` which
    /// didn't exist — the v0 limitation was
    /// "filter is no-op if there's no
    /// myAttendance list." This method
    /// surfaces the data so the filter works
    /// end-to-end.
    ///
    /// Returns `[]` on Supabase error (graceful
    /// degradation — the filter just becomes
    /// a no-op if the load fails, same as the
    /// v0 behavior).
    func loadMyAttendance(memberId: UUID) async -> [EventAttendance] {
        struct AttendanceRow: Codable {
            let id: UUID
            let event_id: UUID
            let member_id: UUID
            let status: String
            let confirmed_at: Date?
            let confirmed_via: String?
            let notes: String?
            let created_at: Date?
            let updated_at: Date?
        }
        do {
            let rows: [AttendanceRow] = try await authService.client
                .from("event_attendance")
                .select("id, event_id, member_id, status, confirmed_at, confirmed_via, notes, created_at, updated_at")
                .eq("member_id", value: memberId.uuidString)
                .in("status", values: ["confirmed", "checked_in"])
                .execute()
                .value
            // Decode the JSON status strings into the
            // enum cases. The query returns "confirmed" /
            // "checked_in" / "no_show" / "withdrawn" /
            // "invited" — only confirmed + checkedIn
            // are returned by the filter, but the
            // decode is exhaustive for safety.
            return rows.compactMap { row in
                guard let status = EventAttendance.Status(rawValue: row.status) else { return nil }
                return EventAttendance(
                    id: row.id,
                    memberId: row.member_id,
                    eventId: row.event_id,
                    status: status,
                    confirmedAt: row.confirmed_at,
                    confirmedVia: row.confirmed_via,
                    notes: row.notes,
                    createdAt: row.created_at,
                    updatedAt: row.updated_at
                )
            }
        } catch {
            appLog.error("loadMyAttendance failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func loadAttendanceCounts(seasonId: UUID) async -> [UUID: Int] {
        struct AttendanceRow: Codable {
            let member_id: UUID
            let event_id: UUID
        }
        struct EventRow: Codable {
            let id: UUID
            let season_id: UUID?
        }
        do {
            // 2026-06-18 v13 follow-up: replaced the
            // prior `async let attendanceTask = ...
            // .execute()` pattern with sequential
            // `try await ... .execute().value`.
            //
            // Why: the async let pattern was failing
            // with "Cannot convert value of type
            // 'Void' to specified type '[AttendanceRow]'"
            // because `async let x = client...execute()`
            // without an explicit type annotation
            // infers T = Void for the
            // PostgrestResponseBuilder<T>. The result:
            // `attendanceTask.value` was `Void`, not
            // `[AttendanceRow]`.
            //
            // The sequential pattern is cleaner — it
            // reads `.execute().value` directly, which
            // forces the type inference to `[AttendanceRow]`
            // (the type of the `let attendance` binding).
            // Trade-off: 2 sequential round-trips instead
            // of 1 in parallel. The latency difference
            // is ~50-100ms (small queries on indexed
            // columns). The correctness gain is worth it.
            //
            // (The alternative — keep async let with
            // explicit PostgrestResponseBuilder<[AttendanceRow]>
            // type annotations — is more verbose and
            // harder to read. Sequential await is the
            // codebase's preferred pattern for this
            // size of query per loadAwardFrontRunners
            // + loadWithdrawalLedger.)
            let attendance: [AttendanceRow] = try await authService.client
                .from("event_attendance")
                .select("member_id, event_id")
                .in("status", values: ["confirmed", "checked_in"])
                .execute()
                .value
            let events: [EventRow] = try await authService.client
                .from("events")
                .select("id, season_id")
                .execute()
                .value

            // Filter to events in the target season
            let seasonEvents: Set<UUID> = Set(events
                .filter { $0.season_id == seasonId }
                .map { $0.id })
            var counts: [UUID: Int] = [:]
            for row in attendance where seasonEvents.contains(row.event_id) {
                counts[row.member_id, default: 0] += 1
            }
            return counts
        } catch {
            appLog.error("loadAttendanceCounts failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    func loadAwardHistory() async -> [PermanentAward] {
        do {
            // Get the season_awards rows, newest first.
            // The .select() must pass the explicit columns
            // (was: .select() with no args, which returns
            // PostgrestResponse<Void> — the wrong type).
            // The .value on the response is auto-decoded
            // to the array of [SeasonAward] (the
            // supabase-swift client infers from the type
            // annotation).
            let decoded: [SeasonAward] = try await authService.client
                .from("season_awards")
                .select("id, season_id, member_id, award_type, value, context, awarded_at")
                .order("awarded_at", ascending: false)
                .limit(20)
                .execute()
                .value

            // For each award, look up the season + member
            // names. N+1 queries (one per award) is the
            // v0 approach; a future v10 follow-up could
            // use a nested select (Supabase's
            // `select("*, season:seasons(name, number),
            // member:members(name)")` pattern).
            var result: [PermanentAward] = []
            let calendar = Calendar.current
            for award in decoded {
                let season: Season? = try? await authService.client
                    .from("seasons")
                    .select()
                    .eq("id", value: award.seasonId.uuidString)
                    .single()
                    .execute()
                    .value
                let member: Member? = try? await authService.client
                    .from("members")
                    .select()
                    .eq("id", value: award.memberId.uuidString)
                    .single()
                    .execute()
                    .value
                if let season = season, let member = member {
                    result.append(PermanentAward(
                        id: award.id,
                        seasonNumber: season.number,
                        seasonName: season.name,
                        year: calendar.component(.year, from: award.awardedAt),
                        awardType: award.awardType,
                        memberId: award.memberId,
                        memberName: member.name,
                        awardedAt: award.awardedAt
                    ))
                }
            }
            return result
        } catch {
            appLog.error("loadAwardHistory failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: - Archive (past sessions)

    /// Load the current working hand for the active
    /// event. Per the user's v11 design (2026-06-18):
    /// "the working hand of the player (how much
    /// they've cashed out and the chips they are
    /// actually playing with on the table)."
    ///
    /// The working hand is computed from the
    /// `transactions` table for the given
    /// (eventId, memberId) pair:
    ///   - buyInTotal = sum of |amount| for category
    ///     in ('buy_in', 'rebuy')
    ///   - cashOutTotal = sum of |amount| for category
    ///     = 'settlement'
    ///   - workingHand = buyInTotal - cashOutTotal
    ///     (the chips currently on the table)
    ///
    /// The v0 `currentHandSection` in BriefingView
    /// used `member.netWorth` as a proxy for the
    /// working hand (netWorth is season-cumulative,
    /// not session-scoped). This new method gives
    /// the actual working hand for the active
    /// session.
    ///
    /// v0 returns \`CurrentHand(workingHand: 0,
    /// buyInTotal: 0, cashOutTotal: 0)\` on error
    /// (graceful degradation). A v0.1 follow-up
    /// could surface the error to the user.
    func loadCurrentHand(eventId: UUID, memberId: UUID) async -> CurrentHand {
        do {
            struct TxnLite: Codable {
                let amount: Int
                let category: String
            }
            let txns: [TxnLite] = try await authService.client
                .from("transactions")
                .select("amount, category")
                .eq("event_id", value: eventId.uuidString)
                .eq("member_id", value: memberId.uuidString)
                .execute()
                .value

            let withdrawnTotal = txns.filter {
                $0.category == "buy_in" || $0.category == "rebuy"
            }.reduce(0) { $0 + abs($1.amount) }

            let cashOutTotal = txns.filter {
                $0.category == "settlement"
            }.reduce(0) { $0 + abs($1.amount) }

            // The working hand is the chips currently
            // on the table. If the member cashed out
            // more than they bought in (rare but
            // possible with rebuys + a single
            // settlement), the value is negative
            // (they're 'down'); clamp to 0 to avoid
            // showing a negative number on the
            // briefing.
            let workingHand = max(0, withdrawnTotal - cashOutTotal)

            return CurrentHand(
                workingHand: workingHand,
                withdrawnTotal: withdrawnTotal,
                cashOutTotal: cashOutTotal
            )
        } catch {
            appLog.error("loadCurrentHand failed: \(error.localizedDescription, privacy: .public)")
            return CurrentHand(workingHand: 0, withdrawnTotal: 0, cashOutTotal: 0)
        }
    }

    /// 2026-06-18 v13: the admin remove-claim
    /// action. Called by the BriefingView's
    /// attendeesSection confirmation dialog
    /// (admin-only). Per the user's v13 design:
    /// "the admins should be able to remove
    /// peoples claims on seats. additionally,
    /// if the admin removes a member after the
    /// meeting of the felt faction has
    /// comsensed, it means they are a no show
    /// and should be punished according to the
    /// rules."
    ///
    /// Two paths based on the session state:
    ///   1. **Active session** (the user said
    ///      "after the meeting has comsensed"):
    ///      the member is a NO-SHOW. The
    ///      season's no_show_tax is deducted
    ///      from the member's netWorth, a
    ///      'no_show_tax' transaction is
    ///      written, and the attendance status
    ///      is updated to 'no_show'.
    ///   2. **Non-active session** (the user
    ///      hasn't shown up yet, but admin
    ///      wants to clear the seat): the
    ///      attendance row is marked as
    ///      'withdrawn' (no tax — pre-session
    ///      cancellations are free).
    ///
    /// The season's no_show_tax is read from
    /// `seasons.no_show_tax` (a fixed amount
    /// per the user's design: "the no show
    /// tax is a fixed amount set for the
    /// season"). The Season model has the
    /// field as `noShowTax: Int` (the v1
    /// plan's House Rule #3 default is 200
    /// CC).
    ///
    /// Throws on Supabase errors. The
    /// briefing's `load()` is called by the
    /// caller after the action returns, so
    /// the UI reflects the new state.
    func adminCancelRSVP(
        eventId: UUID,
        memberId: UUID,
        isNoShowRemoval: Bool
    ) async throws {
        // 1. Compute the no-show tax. Read
        // the active season's no_show_tax
        // only if this is a no-show removal
        // (i.e., the session has started).
        // The Season model has the field as
        // a non-optional Int (the v1 plan's
        // House Rule #3 default is 200 CC).
        // We use the in-memory
        // appState.activeSeason.noShowTax
        // for the read (faster + avoids
        // a round-trip; the active season
        // is loaded on sign-in).
        let noShowTax: Int
        if isNoShowRemoval {
            noShowTax = activeSeason?.noShowTax ?? 0
        } else {
            noShowTax = 0
        }

        // 2. Apply the no-show tax. Two
        // writes: UPDATE members.net_worth
        // (subtract the tax) + INSERT a
        // 'no_show_tax' transaction. The
        // writes are not atomic — a v0.1
        // follow-up could move to a single
        // RPC + a Postgres trigger. For v0
        // the two-write pattern matches the
        // v12 withdrawCredits flow.
        if isNoShowRemoval, noShowTax > 0 {
            // Read the current netWorth.
            struct MemberLite: Codable {
                let netWorth: Int?
            }
            let member: MemberLite = try await authService.client
                .from("members")
                .select("netWorth")
                .eq("id", value: memberId.uuidString)
                .single()
                .execute()
                .value
            let currentNetWorth = member.netWorth ?? 0

            // Deduct the tax.
            struct NetWorthUpdate: Encodable {
                let netWorth: Int
                enum CodingKeys: String, CodingKey {
                    case netWorth = "net_worth"
                }
            }
            try await authService.client
                .from("members")
                .update(NetWorthUpdate(netWorth: currentNetWorth - noShowTax))
                .eq("id", value: memberId.uuidString)
                .execute()

            // Write a no_show_tax transaction
            // (the row in `transactions` is
            // what the standings view reads
            // for the "fees paid" stat).
            struct TxnCreate: Encodable {
                let memberId: UUID
                let eventId: UUID
                let amount: Int
                let category: String
                enum CodingKeys: String, CodingKey {
                    case amount, category
                    case memberId = "member_id"
                    case eventId = "event_id"
                }
            }
            try await authService.client
                .from("transactions")
                .insert(TxnCreate(
                    memberId: memberId,
                    eventId: eventId,
                    amount: -noShowTax,
                    category: "no_show_tax"
                ))
                .execute()
        }

        // 3. Update the attendance status.
        // 'no_show' for active-session
        // removals, 'withdrawn' for
        // pre-session removals. The status
        // string matches the
        // event_attendance.status column
        // (per the v1 plan + the v10
        // EventAttendance.Status enum's
        // noShow + withdrawn cases).
        let newStatus = isNoShowRemoval ? "no_show" : "withdrawn"
        struct AttendanceStatusUpdate: Encodable {
            let status: String
        }
        try await authService.client
            .from("event_attendance")
            .update(AttendanceStatusUpdate(status: newStatus))
            .eq("event_id", value: eventId.uuidString)
            .eq("member_id", value: memberId.uuidString)
            .execute()

        // 4. Refresh the current member to
        // reflect the new netWorth (if
        // applicable). The standings view
        // will also refresh on its next
        // pull.
        if isNoShowRemoval {
            await refreshCurrentMember()
        }
    }

    /// Withdraw credits from the user's netWorth
    /// for the active session. v12 design (2026-06-18):
    /// "users can withdrawn more credits from there
    /// networth to play with too." Per Q2: the camera
    /// is NOT used for this flow — only for cash-out.
    /// The user enters a numeric amount, confirms,
    /// and a `buy_in` transaction is created.
    /// The new amount adds to the working hand.
    ///
    /// Validates: amount > 0 AND amount <=
    /// (netWorth - currentWithdrawn). Throws on
    /// validation failure or Supabase error.
    func withdrawCredits(eventId: UUID, memberId: UUID, amount: Int) async throws {
        guard amount > 0 else {
            throw NSError(
                domain: "AppState.withdrawCredits",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Amount must be greater than zero."]
            )
        }

        // Read the current member to check netWorth.
        // If the member is the current user, we can
        // read from appState; otherwise we read
        // fresh from Supabase.
        struct MemberLite: Codable {
            let id: UUID
            let netWorth: Int?
        }
        let member: MemberLite = try await authService.client
            .from("members")
            .select("id, netWorth")
            .eq("id", value: memberId.uuidString)
            .single()
            .execute()
            .value

        let netWorth = member.netWorth ?? 0

        // The new buy-in transaction is for `amount`.
        // The validation is: netWorth >= amount
        // (the current buy-in is the new amount;
        // it's checked against netWorth, not against
        // currentWithdrawn, because the buy-in is
        // a one-time event — the previous buy-ins
        // already debited netWorth).
        guard netWorth >= amount else {
            throw NSError(
                domain: "AppState.withdrawCredits",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Insufficient net worth. You have \(netWorth) CC available."]
            )
        }

        // Create the buy-in transaction. The
        // `buy_in` category is reused from the v0
        // buy-in flow (the schema is the same;
        // the UX is the new "withdraw more"
        // surface). The new transaction is debited
        // from netWorth (the members.net_worth
        // column) and added to the working hand.
        // 2026-06-18 v13 build fix: explicit
        // CodingKeys to map the Swift camelCase
        // properties to the database snake_case
        // column names (member_id, event_id).
        // Same bug as the v12 createSeason:
        // sending camelCase keys to snake_case
        // columns fails the PostgREST schema
        // cache check.
        struct TxnCreate: Encodable {
            let memberId: UUID
            let eventId: UUID
            let amount: Int
            let category: String
            enum CodingKeys: String, CodingKey {
                case amount, category
                case memberId = "member_id"
                case eventId = "event_id"
            }
        }
        try await authService.client
            .from("transactions")
            .insert(TxnCreate(
                memberId: memberId,
                eventId: eventId,
                amount: -amount,
                category: "buy_in"
            ))
            .execute()

        // Update the member's net worth in a
        // separate write. (A v0.1 follow-up could
        // move this into a single RPC + a Postgres
        // trigger for atomicity, but for v0 the
        // two-write pattern matches the v0 buy-in
        // flow.)
        // 2026-06-18 v13 build fix: explicit
        // CodingKeys (netWorth → net_worth). Same
        // bug as the createSeason fix.
        struct NetWorthUpdate: Encodable {
            let netWorth: Int
            enum CodingKeys: String, CodingKey {
                case netWorth = "net_worth"
            }
        }
        try await authService.client
            .from("members")
            .update(NetWorthUpdate(netWorth: netWorth - amount))
            .eq("id", value: memberId.uuidString)
            .execute()

        // Reload the current member to reflect the
        // new netWorth in the briefing's display.
        await refreshCurrentMember()
    }

    /// 2026-06-18 v12: refresh the current member's
    /// data from Supabase. Called after a successful
    /// withdraw so the briefing's netWorth sub-stat
    /// is up to date.
    func refreshCurrentMember() async {
        // 2026-06-20: refresh the session first
        // (per the 4603 follow-up — the supabase-
        // swift PR #822 caveat about
        // `session.isExpired`). Cheap if already
        // valid (just a Bool check); required if
        // the local session is expired (one
        // network round-trip to get a fresh
        // access token from the refresh token).
        // After this, the iOS client's
        // `currentSession` is updated, RLS
        // queries return the correct rows.
        await ensureValidSession()
        guard let memberId = currentMember?.id else { return }
        do {
            let refreshed: Member = try await authService.client
                .from("members")
                .select()
                .eq("id", value: memberId.uuidString)
                .single()
                .execute()
                .value
            currentMember = refreshed
        } catch {
            appLog.error("refreshCurrentMember failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 2026-06-20 (6th round on the "claim seat doesn't
    /// persist" bug): load the current member from
    /// Supabase if not already set. The bug: on a
    /// force-close + reopen, the local session is
    /// emitted (per the 4603 opt-in) and the auth state
    /// transitions to `.signedIn`, BUT `currentMember`
    /// is `nil`. The fresh sign-in path
    /// (`completeSignInWithApple`) sets
    /// `currentMember`, but no code path rehydrates it
    /// on cold-start. The chair's fallback at line
    /// 391-393 (`record.memberId == appState.currentMember?.id
    /// ? appState.currentMember : nil`) returns `nil`
    /// because `currentMember` is `nil`. `currentMemberStatus`
    /// (the struct-level computed property) is also
    /// `nil`. The "Claim Your Seat" button is shown by
    /// default → the user sees the option to claim
    /// again, even though they already claimed.
    ///
    /// The fix: after `ensureValidSession()` (which
    /// refreshes the session if expired), re-fetch
    /// `currentMember` from Supabase if it's nil. The
    /// existing `authService.currentMember()` (verified
    /// at AuthService.swift: line ~280) does exactly
    /// this — calls `fetchMember(id: session.user.id)`
    /// which uses `auth.uid()` to query the members
    /// table. After `ensureValidSession()`, the
    /// session is valid and `auth.uid()` returns the
    /// correct UUID, so the query succeeds and
    /// `currentMember` is set.
    ///
    /// Called from `BriefingView.load()` (the briefing's
    /// `.task` on mount — covers the cold-start case
    /// before the briefing renders). Also called from
    /// `refreshCurrentMember()` for symmetry.
    func loadCurrentMember() async {
        await ensureValidSession()
        do {
            if let member = try await authService.currentMember() {
                self.currentMember = member
            }
        } catch {
            appLog.error("loadCurrentMember failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 2026-06-20: refresh the local session if it's
    /// expired. The 4603 supabase-swift PR #822
    /// caveat (verified at AuthClient.swift:1431):
    /// "If you rely on the initial session to opt
    /// users in, you need to add an additional check
    /// for `session.isExpired` in the session." The
    /// 4603 opt-in (commit d4bc5b7) makes the local
    /// session emit regardless of validity. On a
    /// force-close + reopen, the local session might
    /// be expired — `auth.uid()` is null, every
    /// RLS-gated query returns 0 rows, the
    /// briefing's `load()` fails silently, and the
    /// chair is empty even though the row IS in the
    /// DB (verified 2026-06-20 at updated_at
    /// 2026-06-19 23:39:34 — the user's actual tap
    /// after the f1aa47b rebuild DID persist, the
    /// iOS app just couldn't display it on reopen).
    ///
    /// The fix: before any RLS-gated query (e.g.,
    /// the briefing's `load()`,
    /// `refreshCurrentMember()`), check
    /// `session.isExpired`. If expired, call
    /// `authService.client.auth.refreshSession()`
    /// to get a fresh access token from the
    /// refresh token. After this, the iOS client's
    /// `currentSession` is updated, `auth.uid()`
    /// returns the correct UUID, RLS queries work.
    ///
    /// Called from:
    /// - `refreshCurrentMember()` (every time the
    ///   app refreshes the member state)
    /// - `loadCurrentMember()` (the cold-start path,
    ///   since the auth state machine doesn't
    ///   rehydrate `currentMember` automatically)
    /// - `BriefingView.load()` (the briefing's
    ///   .task on mount, covers the cold-start case
    ///   before the first refreshCurrentMember
    ///   call)
    ///
    /// Edge cases:
    /// - If the refresh token is also expired, the
    ///   refresh throws. The catch block logs the
    ///   error. A v0.1 follow-up should sign the
    ///   user out in this case (the refresh token
    ///   is fully dead, no recovery without a
    ///   fresh sign-in).
    /// - The session check is cheap (a Bool
    ///   comparison on the in-memory `Session`
    ///   struct, per Types.swift:112). No network
    ///   round-trip unless the session IS expired.
    func ensureValidSession() async {
        do {
            let session = try await authService.client.auth.session
            if session.isExpired {
                appLog.info("session expired, refreshing")
                _ = try await authService.client.auth.refreshSession()
                appLog.info("session refreshed successfully")
            }
        } catch {
            appLog.error("session refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Create a new event (session) for the active
    /// season. Called by `CreateSessionView` (admin
    /// form, accessible from the Archive's toolbar +
    /// button). v11 design (2026-06-18): "the admins
    /// should be able to create new session from the
    /// archive page, with date & time, location,
    /// numbers of seats (event capacity) etc."
    ///
    /// Inserts a row into the `events` table with
    /// `status: "planned"` (the session is scheduled
    /// but not started). The new event is then visible
    /// in the briefing (for the date) and the admin can
    /// later "Start" it (v0.1 follow-up — a Start button
    /// on the admin surface that updates status to
    /// "active").
    ///
    /// The active season's id is used as the `season_id`
    /// (linking the event to the season it belongs to).
    /// If there's no active season, the `season_id` is
    /// null — a v0.1 follow-up could enforce a season
    /// for new events.
    ///
    /// Returns the newly-created Session on success.
    /// Throws on Supabase errors (RLS denial, missing
    /// column, etc).
    /// 2026-06-26 (notification system, Slice 4): route event
    /// creation through the `create_event` RPC instead of a plain
    /// `events` insert. The RPC (migration 20260622_0003) does two
    /// things atomically:
    ///   1. inserts the `events` row (status 'planned')
    ///   2. inserts a `broadcasts` row (type 'event_created',
    ///      template 'event_invitation', recipients = active
    ///      non-admin members)
    /// The broadcasts INSERT is what the `send-broadcast` Edge
    /// Function fires on — so creating an event is what notifies
    /// the members and prompts them to claim a seat. The old plain
    /// insert never created a broadcast (no push) AND referenced
    /// `season_id` / `member_cap` columns that don't exist on the
    /// live `events` table (verified 2026-06-26), so it was broken.
    ///
    /// The RPC is admin-gated server-side (defense-in-depth): it
    /// throws if `auth.uid()` isn't an `is_admin` member. Returns
    /// the new event's id.
    func createEvent(date: Date, location: String?, capacity: Int) async throws -> UUID {
        struct CreateEventParams: Encodable {
            let p_starts_at: Date
            let p_location: String?
            let p_member_cap: Int
            // p_theme, p_felty_line, p_recipient_filter use the
            // RPC's defaults (recipients = active non-admins).
        }

        let eventId: UUID = try await authService.client
            .rpc("create_event", params: CreateEventParams(
                p_starts_at: date,
                p_location: location,
                p_member_cap: capacity
            ))
            .execute()
            .value
        return eventId
    }

    /// Set the active season. Called by the Settings
    /// → Season settings → "Set active season" picker
    /// (admin-only via the admin section). v11 design
    /// (2026-06-18): "admin users should have the
    /// ability to set the season in the settings
    /// page as well."
    ///
    /// Updates the chosen season's `status` to
    /// 'active' in the `seasons` table, then reloads
    /// `activeSeason` and `allSeasons` to reflect
    /// the new state. The previously active season
    /// is NOT auto-demoted (a v0.1 follow-up could
    /// add a cascade: demote the previous active
    /// season to 'closed' on the same write).
    ///
    /// Throws on Supabase errors (RLS, missing
    /// column, etc).
    func setActiveSeason(seasonId: UUID) async throws {
        struct SeasonStatusUpdate: Encodable {
            let status: String
        }
        try await authService.client
            .from("seasons")
            .update(SeasonStatusUpdate(status: "active"))
            .eq("id", value: seasonId.uuidString)
            .execute()

        // Reload activeSeason and allSeasons to reflect
        // the new state. Two reloads is the simplest
        // path; a v0.1 follow-up could batch into a
        // single query.
        await loadActiveSeason()
        await loadAllSeasons()
    }

    /// Load all available seasons (for the "set active
    /// season" picker). Called on sign-in and after
    /// `setActiveSeason()`.
    func loadAllSeasons() async {
        do {
            let adminService = AdminService(client: authService.client)
            let seasons = try await adminService.listSeasons()
            self.allSeasons = seasons
        } catch {
            appLog.error("loadAllSeasons failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Load the withdrawal ledger for the active
    /// session. Used by `WithdrawalLedgerView`
    /// (admin-only) — per the user's v12 design:
    /// "the admin should be able to see and
    /// amounts that all the users have
    /// withdrawn, so that we can give them the
    /// required chips to begin the session."
    ///
    /// Returns a flat list of transactions (NOT a
    /// per-member rollup). Each row: id,
    /// memberName, amount, createdAt, category
    /// ("buy_in" or "rebuy"). The admin view sorts
    /// chronologically (earliest first) so the
    /// admin can replay the session and dispense
    /// the right chips to each user.
    ///
    /// The query joins `transactions` to `members`
    /// (via the `member_id` foreign key) to surface
    /// the member's name alongside the transaction.
    /// v0 returns `[]` on error (graceful
    /// degradation; the admin sees the empty state
    /// in the view).
    func loadWithdrawalLedger(eventId: UUID) async -> [WithdrawalLedgerEntry] {
        do {
            struct TxnWithMember: Codable {
                let id: UUID
                let amount: Int
                let category: String
                let createdAt: Date?
                let member: LedgerMemberLite?
            }
            struct LedgerMemberLite: Codable {
                let name: String
            }
            let txns: [TxnWithMember] = try await authService.client
                .from("transactions")
                .select("id, amount, category, created_at, member:members(name)")
                .eq("event_id", value: eventId.uuidString)
                .in("category", values: ["buy_in", "rebuy"])
                .order("created_at", ascending: true)
                .execute()
                .value

            return txns.compactMap { t in
                guard let memberName = t.member?.name else { return nil }
                return WithdrawalLedgerEntry(
                    id: t.id,
                    memberName: memberName,
                    amount: abs(t.amount),
                    createdAt: t.createdAt ?? Date(),
                    category: t.category
                )
            }
        } catch {
            appLog.error("loadWithdrawalLedger failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Create a new season. Called by `NewSeasonView`
    /// (admin form, accessible from the Settings →
    /// Admin section). v12 design (2026-06-18):
    /// "I can't see any the UI for creating a new
    /// season (for the admins) in the settings
    /// panel."
    ///
    /// Inserts a row into the `seasons` table with
    /// `status: "pending"`. The new season is then
    /// visible in the existing "Set active season"
    /// picker (which lists `appState.allSeasons`).
    /// The admin must use that picker to mark the
    /// new season as active. A v0.1 follow-up could
    /// add a "create and activate" toggle.
    ///
    /// **2026-06-19 season-creation-error fix:** the
    /// prior version didn't write `start_at` or
    /// `end_at` to the INSERT payload. The schema
    /// marks both as non-null (per the v1 plan), so
    /// the INSERT failed with "null value in column
    /// 'start_at' of relation 'seasons' violates
    /// not-null constraint". The fix: compute
    /// startAt + endAt inside this method based
    /// on the lengthDays value.
    ///
    /// **The "annually = new year" rule (per the
    /// user, 2026-06-19):** when lengthDays == 365
    /// (the "Annually" picker option), the season
    /// starts on Jan 1 — the upcoming Jan 1 if
    /// today's past it, or this year's Jan 1 if
    /// we're on/before it. For other lengths
    /// (Quarterly 90, Biannually 180, Custom), the
    /// season starts today. endAt = startAt +
    /// lengthDays either way.
    ///
    /// Throws on Supabase errors (RLS, missing
    /// column, etc). The form surfaces the error
    /// inline.
    func createSeason(
        number: Int,
        name: String?,
        lengthDays: Int,
        startingChipAllocation: Int
    ) async throws {
        // 2026-06-18 v13 build fix: the inline struct
        // sends `lengthDays` (camelCase) and
        // `startingChipAllocation` (camelCase) to the
        // Supabase API, but the actual database columns
        // are `length_days` and `starting_chip_allocation`
        // (snake_case — per the v1 plan's schema).
        // The error reported by the user on 2026-06-18:
        //
        //   "Could not find the 'lengthDays' column
        //    of 'seasons' in the schema cache"
        //
        // PostgREST validates INSERT payloads against
        // the schema cache. When the request payload
        // has a key that doesn't match any column in
        // the cached schema, PostgREST returns this
        // error. The fix: explicit CodingKeys that
        // map the Swift camelCase properties to the
        // database snake_case column names. Same
        // pattern as the Season model's CodingKeys
        // (which maps lengthDays → length_days for
        // decoding).
        //
        // 2026-06-19 fix v2: added startAt + endAt
        // (the v13 commit was missing both — the
        // schema is non-null for both, the INSERT
        // failed with not-null violation). The
        // CodingKeys map startAt → start_at,
        // endAt → end_at.
        let calendar = Calendar.current
        let now = Date()
        let startAt: Date
        if lengthDays == 365 {
            // Annual: start on Jan 1 (the upcoming
            // Jan 1 if today's past it, or this
            // year's Jan 1 if we're on/before it).
            // Per the user's design intent (2026-06-19):
            // "obviously if the user picks annually
            // the season starts on the new year."
            let year = calendar.component(.year, from: now)
            var components = DateComponents()
            components.year = year
            components.month = 1
            components.day = 1
            let jan1OfCurrentYear = calendar.date(from: components) ?? now
            if jan1OfCurrentYear >= now {
                // On or before Jan 1 of current year
                // → use this year's Jan 1 (upcoming
                // or today). The >= catches the
                // edge case where today IS Jan 1
                // (the season should start today,
                // not a year from now).
                startAt = jan1OfCurrentYear
            } else {
                // Past Jan 1 → use next year's Jan 1
                // (upcoming)
                startAt = calendar.date(byAdding: .year, value: 1, to: jan1OfCurrentYear) ?? now
            }
        } else {
            // Quarterly / Biannually / Custom:
            // start today. The v0.1 follow-up is
            // a custom start-date picker.
            startAt = now
        }
        let endAt = calendar.date(byAdding: .day, value: lengthDays, to: startAt) ?? startAt
        struct SeasonCreate: Encodable {
            let number: Int
            let name: String?
            let lengthDays: Int
            let startingChipAllocation: Int
            let status: String
            let startAt: Date
            let endAt: Date
            enum CodingKeys: String, CodingKey {
                case number, name, status
                case lengthDays = "length_days"
                case startingChipAllocation = "starting_chip_allocation"
                case startAt = "start_at"
                case endAt = "end_at"
            }
        }
        try await authService.client
            .from("seasons")
            .insert(SeasonCreate(
                number: number,
                name: name,
                lengthDays: lengthDays,
                startingChipAllocation: startingChipAllocation,
                status: "pending",
                startAt: startAt,
                endAt: endAt
            ))
            .execute()

        // Reload all seasons so the existing
        // "Set active season" picker includes the
        // new row. The user (admin) can then
        // activate the new season from the picker.
        await loadAllSeasons()
    }

    /// Load the most recent past sessions for the Archive
    /// tab. The v10 refactor moved the read-only history
    /// view from the old Session tab to a dedicated
    /// Archive; this query is the data source.
    ///
    /// "Past" = status `settled` or `closed` (the v1 plan's
    /// session lifecycle states). Ordered by date descending
    /// so the most recent session is at the top of the
    /// list. Limit 50 — the cap matches the v1 plan's
    /// "show the last 50 sessions" pagination note.
    ///
    /// Errors are swallowed (returns empty array) — the
    /// Archive view handles the empty state. The actual
    /// error message is logged in the catch for debugging.
    func loadPastSessions() async -> [PastSession] {
        do {
            let events: [PastSession] = try await authService.client
                .from("events")
                .select("id, date, theme, location, status")
                .in("status", values: ["settled", "closed"])
                .order("date", ascending: false)
                .limit(50)
                .execute()
                .value
            return events
        } catch {
            appLog.error("loadPastSessions failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: - Invite flow

    /// Handle a Universal Link or custom URL scheme that points at
    /// an invitation. Extracts the code, validates it, and stores
    /// the result in `pendingInvite` for the sign-in flow.
    func handleInviteURL(_ url: URL) async {
        guard let code = InvitationURLParser.extractToken(from: url) else {
            return
        }
        await validateInviteCode(code)
    }

    /// Manually enter an invite code (typed by the user).
    func validateInviteCode(_ code: String) async {
        do {
            self.pendingInvite = try await authService.validateInvitation(code)
            self.lastAuthError = nil
        } catch {
            self.pendingInvite = nil
            self.lastAuthError = error.localizedDescription
        }
    }

    /// Clear the pending invite (e.g., user wants to sign in without
    /// an invite, or they want to use a different code).
    func clearPendingInvite() {
        self.pendingInvite = nil
        self.lastAuthError = nil
    }

    /// Unlock the vault. Called by `InvitationGateView` after
    /// the user enters their invitation code in the post-sign-in
    /// "vault" state.
    ///
    /// Two paths:
    /// 1. **`pendingInvite` is set** (from a Universal Link) — use
    ///    the already-validated invite. The user just taps Unlock
    ///    on the pre-filled code. This is the frictionless path.
    /// 2. **No `pendingInvite`** — validate the user-entered
    ///    `code` first (against `felty_invite_codes`), then
    ///    consume it.
    ///
    /// On success: the member's `invite_key` is updated in the
    /// DB, the invite is marked as used, the auth state
    /// transitions to `.signedIn(role)`, the season/session load,
    /// and push notifications register.
    func completeVaultUnlock(code: String? = nil) async {
        guard let member = currentMember else {
            lastAuthError = "No active member"
            return
        }

        // 1. Resolve the invite (either the pre-validated pending
        //    one, or validate the user-entered code)
        let invite: Invite
        if let pending = pendingInvite {
            invite = pending
        } else if let code = code,
                  !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                invite = try await authService.validateInvitation(code)
            } catch {
                lastAuthError = error.localizedDescription
                return
            }
        } else {
            lastAuthError = "Enter your invitation code"
            return
        }

        // 2. Link the invite to the member + mark as used
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            let updated = try await authService.linkInvitationToMember(
                memberId: member.id,
                invite: invite
            )
            self.currentMember = updated
            self.pendingInvite = nil
            self.lastAuthError = nil
            self.authState = .signedIn(updated.isAdmin == true ? .admin : .member)

            // 3. Load the active season + session
            await loadActiveSeason()
            await loadActiveSession()

            // 4. Register for push notifications now that we're signed in
            await PushNotificationManager.shared.requestAuthorizationAndRegister()
        } catch {
            self.lastAuthError = error.localizedDescription
        }
    }

    // MARK: - Sign-in flows

    /// Complete the Sign in with Apple flow. Called by the
    /// `SignInWithAppleButton.onCompletion` callback in
    /// `RootView.swift` with the identity token from the Apple ID
    /// sheet.
    ///
    /// Three paths from here:
    /// 1. **Pre-sign-in invite + existing user** — the user
    ///    entered a code in `WelcomeView` before tapping Sign in
    ///    with Apple (cold-opener path). The `consumeInvitation`
    ///    path creates the member row + marks the invite as used.
    /// 2. **Pre-sign-in invite + new user** — same as above, but
    ///    the member row is upserted from OAuth identity + invite
    ///    key. Lands in `.signedIn` (the invite is consumed).
    /// 3. **No pre-sign-in invite** — the user signed in without a
    ///    code (returning user with expired session, or brand
    ///    new user). The `createMemberFromOAuth` path creates the
    ///    member row from just the OAuth identity. The state
    ///    machine in `refreshAuth` (called below) routes to
    ///    `.signedIn` (returning user with `invite_key` already
    ///    set) or `.vaultLocked` (brand new user, or returning
    ///    user without `invite_key` — they enter the code in
    ///    `InvitationGateView` to unlock).
    /// 2026-06-24 (MVP Slice 1 — first principles):
    /// Inline Apple sign-in flow. The simplest
    /// possible Supabase pattern: generate a
    /// nonce, set up the Apple auth request,
    /// handle the credential, call
    /// signInWithIdToken directly with the
    /// raw nonce (NOT sha256 — Supabase hashes
    /// it server-side).
    func signInWithAppleInline() {
        let rawNonce = UUID().uuidString
        let hashedNonce = sha256(rawNonce)

        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = hashedNonce

        let controller = ASAuthorizationController(authorizationRequests: [request])
        let delegate = AppleSignInDelegate(
            rawNonce: rawNonce,
            appState: self
        )
        controller.delegate = delegate
        controller.presentationContextProvider = delegate
        controller.performRequests()
        // Keep the delegate alive — it's a
        // class type so we need to retain it.
        // Stored on the AppState for the
        // duration of the auth flow.
        self.appleSignInDelegate = delegate
    }

    /// Retained Apple Sign-In delegate (see
    /// signInWithAppleInline above).
    private var appleSignInDelegate: AppleSignInDelegate?

    /// SHA256 helper for the nonce (per
    /// Apple's recommendation).
    private func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hash = SHA256.hash(data: inputData)
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    func completeSignInWithApple(idToken: String, subject: String, displayName: String? = nil, email: String? = nil) async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            // 1. Exchange the identity token with Supabase
            // 2026-06-24: store the Apple identity token
            // for the rsvp Edge Function to validate
            // (the rsvp flow uses this token directly,
            // bypassing Supabase Auth).
            self.storedAppleIDToken = idToken
            try await authService.signInWithApple(idToken: idToken, nonce: "")

            // 2. Build the OAuthResult for member creation
            // 2026-06-24: subject is REQUIRED (was "").
            // The Apple subject UUID is the natural
            // cross-table key for the members row.
            // Empty subject = every sign-in creates a
            // new row + the row is empty-named + rsvp
            // fails RLS because auth.uid() doesn't
            // match the row's id.
            // (verified via diagnostic prints in
            // commit e69cb1a)
            let oauthResult = OAuthResult(
                provider: "apple",
                subject: subject,
                email: email,
                displayName: displayName
            )

            // 3. Create or update the member row
            if let invite = pendingInvite {
                // Universal Link or pre-typed code path: consume it
                let member = try await authService.consumeInvitation(invite, oauthResult: oauthResult)
                self.currentMember = member
                // After consume, invite_key is set → .signedIn
                self.authState = .signedIn(member.isAdmin == true ? .admin : .member)
                self.pendingInvite = nil
            } else {
                // New user or returning user without a pre-typed
                // code. createMemberFromOAuth handles both:
                // returning users keep their existing fields
                // (incl. invite_key if set), new users start with
                // invite_key = nil.
                let member = try await authService.createMemberFromOAuth(oauthResult)
                self.currentMember = member
                // Route based on whether the member already has
                // an invite_key. Returning user with one → straight
                // in. New user / no invite → vault.
                let role: Role = member.isAdmin == true ? .admin : .member
                if member.inviteKey == nil {
                    self.authState = .vaultLocked(role)
                } else {
                    self.authState = .signedIn(role)
                }
            }

            // 4. Load the active season + session
            await loadActiveSeason()
            await loadActiveSession()

            // 5. Register for push notifications now that we're signed in
            await PushNotificationManager.shared.requestAuthorizationAndRegister()
        } catch {
            self.lastAuthError = error.localizedDescription
        }
    }

    /// Complete the sign-in after OAuth credentials are received.
    /// Called by SignInManagerDelegate.
    ///
    /// **The 2026-06-17 fix:** this method had `defer { isSigningIn
    /// = false }` but was missing the matching `isSigningIn = true`
    /// at the top. Inconsistent with `completeSignInWithApple` and
    /// `completeVaultUnlock` which both set true + defer. Without
    /// the true, the `isSigningIn` flag is a no-op for this code
    /// path, the WelcomeView's SiwA button stays enabled during
    /// the network call (allowing double-tap double-fire), and
    /// `signInManager(_:didFailWith:)`'s direct `isSigningIn = false`
    /// only fixes half the bug (the failure path resets, but the
    /// success path never had a true to begin with).
    fileprivate func completeSignIn(oauthResult: OAuthResult, idToken: String, nonce: String) async {
        isSigningIn = true
        defer { isSigningIn = false }
        // 2026-06-24 (Slice 2 — Edge Function pivot):
        // The Supabase Auth exchange is still attempted
        // (so the iOS session has a token for the
        // BriefingView's other queries), but the
        // rsvp path no longer relies on it. The rsvp
        // uses the rsvp-seat Edge Function which
        // validates the Apple identity token directly.
        do {
            // 1. Exchange OAuth credentials with Supabase
            if oauthResult.provider == "apple" {
                self.storedAppleIDToken = idToken
                try await authService.signInWithApple(idToken: idToken, nonce: nonce)
            } else {
                try await authService.signInWithGoogle(idToken: idToken, nonce: nonce)
            }

            // 2. Resolve the current member
            if let invite = pendingInvite {
                self.currentMember = try await authService.consumeInvitation(invite, oauthResult: oauthResult)
            } else if let member = try await authService.currentMember() {
                self.currentMember = member
            }

            // 3. Load the active season + session
            await loadActiveSeason()
            await loadActiveSession()

            // 4. Transition to signed-in
            if let member = self.currentMember {
                self.authState = .signedIn(member.isAdmin == true ? .admin : .member)
                self.pendingInvite = nil
                self.lastAuthError = nil

                // 5. Register for push notifications
                await PushNotificationManager.shared.requestAuthorizationAndRegister()
            }
        } catch {
            self.lastAuthError = error.localizedDescription
        }
    }
}

// MARK: - SignInManagerDelegate

extension AppState: SignInManagerDelegate {
    func signInManager(_ manager: SignInManager, didCompleteAppleWith idToken: String, nonce: String, result: OAuthResult) {
        Task { await completeSignIn(oauthResult: result, idToken: idToken, nonce: nonce) }
    }

    func signInManager(_ manager: SignInManager, didCompleteGoogleWith idToken: String, nonce: String, result: OAuthResult) {
        Task { await completeSignIn(oauthResult: result, idToken: idToken, nonce: nonce) }
    }

    func signInManager(_ manager: SignInManager, didFailWith error: Error) {
        isSigningIn = false
        if let authError = error as? AuthError {
            lastAuthError = authError.errorDescription
        } else {
            lastAuthError = error.localizedDescription
        }
    }
}


// MARK: - AppleSignInDelegate (MVP Slice 1)
// Handles the Apple auth flow + calls signInWithIdToken directly.
// Lighter-weight than SignInManager for the MVP path.

@MainActor
final class AppleSignInDelegate: NSObject,
    ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    let rawNonce: String
    weak var appState: AppState?

    init(rawNonce: String, appState: AppState) {
        self.rawNonce = rawNonce
        self.appState = appState
    }

    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let identityTokenData = credential.identityToken,
              let identityToken = String(data: identityTokenData, encoding: .utf8) else {
            Task { @MainActor in
                self.appState?.lastAuthError = "Apple credential missing identity token"
            }
            return
        }

        let subject = credential.user
        let nameComponents = credential.fullName
        let given = nameComponents?.givenName
        let family = nameComponents?.familyName
        let displayName = [given, family].compactMap { $0 }.joined(separator: " ")
        let email = credential.email

        Task { @MainActor in
            guard let appState = self.appState else { return }
            appState.isSigningIn = true
            defer { appState.isSigningIn = false }

            do {
                // Exchange the Apple identity token with Supabase.
                // SDK hashes the nonce server-side, so pass RAW nonce.
                try await appState.authService.signInWithApple(
                    idToken: identityToken,
                    nonce: self.rawNonce
                )
                appState.storedAppleIDToken = identityToken
                try await appState.refreshAuth()
            } catch {
                appState.lastAuthError = error.localizedDescription
            }
        }
    }

    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithError error: Error) {
        Task { @MainActor in
            self.appState?.lastAuthError = error.localizedDescription
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
        let window = windowScene?.windows.first { $0.isKeyWindow } ?? windowScene?.windows.first
        return window ?? ASPresentationAnchor()
    }
}
