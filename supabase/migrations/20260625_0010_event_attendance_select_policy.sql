-- 2026-06-25: add the missing SELECT policy for event_attendance
--
-- User signal (2026-06-25):
--   "[AppState.rsvp] succeeded via Edge Function" but
--   "the seat still doesn't appear claimed in the UI."
--   Xcode console:
--     [BriefingView] attendance query:
--       session.id=CE6F5848-...,
--       records.count=0, records=[]
--
-- **Root cause:** the seat-claim WRITE goes through the
-- `rsvp-seat` Edge Function, which uses the service role
-- and therefore bypasses RLS — the row IS written. But the
-- Briefing tab READS event_attendance with the authenticated
-- iOS client (AppSupabase.client, `authenticated` role). RLS
-- is enabled on event_attendance and there is NO permissive
-- SELECT policy, so every authenticated read returns an empty
-- set (HTTP 200, []), not an error. The chair renders 0 seats.
--
-- Verified 2026-06-25 via REST:
--   GET /rest/v1/event_attendance (anon + authenticated)
--   -> 200 []   (RLS default-deny on SELECT)
--
-- Migration 20260624_0005 added INSERT / UPDATE / DELETE
-- policies but explicitly skipped SELECT on the assumption
-- that "SELECT for event_attendance is already permissive
-- (public read for the Briefing tab's chair visualization)."
-- That assumption was wrong for the live schema — no such
-- policy exists.
--
-- **The fix:** add a SELECT policy for authenticated users
-- with USING (true). The Briefing chair visualization shows
-- ALL members who have claimed a seat for an event ("11 of 12
-- seats claimed", each occupied chair), so the read is NOT
-- scoped to the calling member — every signed-in member needs
-- to see the full chair for the event. This matches the
-- original design intent. PERMISSIVE policies are OR'd, so if
-- a narrower SELECT policy is ever added later, this one keeps
-- the chair visible.
--
-- Wrapped in a DO block with a pg_policies check for
-- idempotency (CREATE POLICY has no IF NOT EXISTS), matching
-- the pattern in 20260624_0005_event_attendance_rls.sql.

-- =============================================================================
-- SELECT policy: authenticated members can read the full chair
-- =============================================================================
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Members can view event attendance'
      AND tablename = 'event_attendance'
  ) THEN
    CREATE POLICY "Members can view event attendance"
    ON public.event_attendance
    FOR SELECT
    TO authenticated
    USING (true);
  END IF;
END
$$;

-- =============================================================================
-- Verify
-- =============================================================================
--
-- After applying, run:
--   SELECT policyname, cmd, qual
--   FROM pg_policies
--   WHERE tablename = 'event_attendance'
--   ORDER BY policyname;
--
-- Expected: the 3 policies from 0005 (INSERT/UPDATE/DELETE)
-- + this SELECT policy. Then re-tap "Claim Your Seat" in the
-- iOS app — the BriefingView attendance query should return
-- records.count >= 1 and the chair should show the claimed seat.
--
-- =============================================================================
-- End of 20260625_0010_event_attendance_select_policy.sql
-- =============================================================================
