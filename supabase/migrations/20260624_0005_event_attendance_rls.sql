-- 2026-06-24: add RLS policies for event_attendance
--
-- User signal (2026-06-24):
-- "the claim seat action doesn't work."
-- Xcode console:
--   "[AppState.rsvp] failed: new row
--    violates row-level security
--    policy for table
--    'event_attendance'"
--
-- **Root cause:** the production
-- Felt Faction schema's RLS on
-- event_attendance only allows the
-- service role to INSERT (the
-- admin's Telegram-based flow uses
-- service role via Edge Functions).
-- The iOS app's anon-key call (the
-- standard iOS pattern for client-
-- initiated writes) is correctly
-- rejected by RLS.
--
-- The iOS code uses the standard
-- upsert pattern:
--   .from("event_attendance")
--   .upsert(payload,
--           onConflict: "member_id,event_id")
--   .execute()
--
-- This works for the FIRST seat claim
-- (when no row exists) IF the user
-- is allowed to INSERT their own
-- attendance. The RLS policy was
-- missing.
--
-- **The fix:** add 3 RLS policies
-- (INSERT / UPDATE / DELETE) for
-- authenticated users, scoped to
-- "member_id = auth.uid()" (the
-- calling user's member row). This
-- lets a user claim/cancel their
-- own seat without service-role
-- escalation.
--
-- SELECT for event_attendance is
-- already permissive (public read
-- for the Briefing tab's chair
-- visualization) — left unchanged.
--
-- Why auth.uid() works for the
-- member_id filter: the iOS code
-- populates member_id with the
-- CURRENT member's UUID, which
-- matches the auth session's user
-- ID (after the session-refresh
-- fix from commit 703f4f2). The
-- existing row-level policy is
-- the cross-check.
--
-- Wrap each policy in DO blocks
-- with pg_policies checks for
-- idempotency (CREATE POLICY
-- doesn't support IF NOT EXISTS
-- natively per prior migration
-- pattern).

-- =============================================================================
-- 1. INSERT policy: users can claim their own seat
-- =============================================================================
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Users can claim their own seat'
      AND tablename = 'event_attendance'
  ) THEN
    CREATE POLICY "Users can claim their own seat"
    ON public.event_attendance
    FOR INSERT
    TO authenticated
    WITH CHECK (member_id = auth.uid());
  END IF;
END
$$;

-- =============================================================================
-- 2. UPDATE policy: users can update their own RSVP
-- =============================================================================
-- (covers going from 'confirmed' to 'waitlist', or
-- changing status after claiming)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Users can update their own RSVP'
      AND tablename = 'event_attendance'
  ) THEN
    CREATE POLICY "Users can update their own RSVP"
    ON public.event_attendance
    FOR UPDATE
    TO authenticated
    USING (member_id = auth.uid())
    WITH CHECK (member_id = auth.uid());
  END IF;
END
$$;

-- =============================================================================
-- 3. DELETE policy: users can cancel their own RSVP
-- =============================================================================
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Users can cancel their own RSVP'
      AND tablename = 'event_attendance'
  ) THEN
    CREATE POLICY "Users can cancel their own RSVP"
    ON public.event_attendance
    FOR DELETE
    TO authenticated
    USING (member_id = auth.uid());
  END IF;
END
$$;

-- =============================================================================
-- 4. Verify the policies
-- =============================================================================
--
-- After applying, run:
--   SELECT policyname, cmd, qual
--   FROM pg_policies
--   WHERE tablename = 'event_attendance'
--   ORDER BY policyname;
--
-- Expected: at minimum, the 3 new
-- policies above + any existing
-- service-role / public-read
-- policies from the production
-- schema.
--
-- =============================================================================
-- End of 20260624_0005_event_attendance_rls.sql
-- =============================================================================