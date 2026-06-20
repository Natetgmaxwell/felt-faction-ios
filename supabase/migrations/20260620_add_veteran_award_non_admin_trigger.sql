-- 2026-06-20: Veteran Award can only be awarded to non-admin members.
--
-- User decision (2026-06-20, "go with option 1"):
-- DB-level enforcement, can't be bypassed.
--
-- **PostgreSQL technical reality:**
-- CHECK constraints cannot have subqueries
-- (`ERROR: 0A000: cannot use subquery in
-- check constraint`). The user's exact
-- constraint ("the Veteran Award can
-- only be awarded to a user that is
-- not an admin") requires a cross-table
-- lookup against `members.is_admin`,
-- which a CHECK constraint cannot do.
--
-- The closest DB-level enforcement that
-- PostgreSQL actually supports for
-- cross-table validation: a BEFORE
-- INSERT OR UPDATE trigger. Triggers
-- CAN query other tables, and they fire
-- regardless of the role (RLS WITH CHECK
-- only enforces for `TO authenticated`,
-- the service role bypasses RLS — for
-- Felt Faction's admin surface that
-- issues awards via service role, this
-- matters).
--
-- The trigger approach is functionally
-- identical to a CHECK constraint for
-- this use case: it fires on every
-- INSERT and UPDATE to season_awards,
-- raises an exception if the rule is
-- violated, can't be bypassed by client
-- code.
--
-- User's exact phrasing captured in
-- `originals/felt-faction-ios-app-v5-felty-as-the-bank`:
--   "the Veteran Award can only be
--    awarded to a user that is not an
--    admin"
--
-- Rationale (recorded in v5): Veteran's
-- meaning is "regular attendee
-- reliability," which doesn't apply to
-- admins (different obligations: host
-- duty, Felty's proxy role, etc.).
--
-- **Trigger design:**
--
-- BEFORE INSERT OR UPDATE on season_awards:
--   IF NEW.award_type = 'veteran' THEN
--     check if the referenced member
--     (NEW.member_id) has is_admin = true
--     IF yes, RAISE EXCEPTION
--       'Veteran Award can only be
--        awarded to a non-admin member'
--   END IF
--
-- The function is named
-- `enforce_veteran_award_non_admin()`
-- for clarity. The trigger is named
-- `veteran_award_non_admin_trigger`.
--
-- **Edge case: member becomes admin later**
--
-- The trigger fires on INSERT and UPDATE
-- to season_awards, not when members
-- changes. So if a member is awarded
-- Veteran while non-admin, then later
-- becomes admin, the historical award
-- row is NOT re-validated. The Veteran
-- was valid at award time, the
-- historical record stays valid. This
-- is correct behavior.
--
-- If the season_awards row is later
-- UPDATED (e.g., to fix a typo), the
-- trigger re-runs and would fail if
-- the member is now admin — but that's
-- the right behavior: don't allow
-- updating a valid Veteran to "still
-- be valid for an admin".
--
-- **Why not RLS WITH CHECK?**
--
-- RLS WITH CHECK clauses CAN use
-- subqueries. The pattern:
--
--   CREATE POLICY "Veteran requires
--   non-admin" ON season_awards FOR
--   INSERT WITH CHECK (
--     award_type <> 'veteran' OR NOT
--     EXISTS (SELECT 1 FROM members
--     WHERE members.id = season_awards
--     .member_id AND members.is_admin
--     = true)
--   );
--
-- But RLS is BYPASSED by the service
-- role. Felt Faction's admin surface
-- awards are issued via service role
-- (the admin iOS app uses an anon-key
-- JWT that doesn't get admin RLS
-- bypass, but server-side scheduled
-- jobs at season end DO use service
-- role). A trigger fires regardless
-- of role — the constraint holds even
-- for server-side code.
--
-- **Idempotent** via DROP TRIGGER IF
-- EXISTS + DROP FUNCTION IF EXISTS +
-- CREATE FUNCTION + CREATE TRIGGER.
-- Re-running this migration cleanly
-- drops and recreates the trigger.

DROP TRIGGER IF EXISTS veteran_award_non_admin_trigger ON public.season_awards;
DROP FUNCTION IF EXISTS public.enforce_veteran_award_non_admin();

CREATE OR REPLACE FUNCTION public.enforce_veteran_award_non_admin()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.award_type = 'veteran' THEN
    IF EXISTS (
      SELECT 1 FROM public.members
      WHERE id = NEW.member_id
        AND is_admin = true
    ) THEN
      RAISE EXCEPTION 'Veteran Award can only be awarded to a non-admin member (recipient % is admin)', NEW.member_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER veteran_award_non_admin_trigger
  BEFORE INSERT OR UPDATE ON public.season_awards
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_veteran_award_non_admin();

-- **Verification queries** (run after applying):

-- Confirm the trigger exists:
--   SELECT tgname, tgenabled
--   FROM pg_trigger
--   WHERE tgname = 'veteran_award_non_admin_trigger';

-- Confirm the function exists:
--   SELECT proname, pronargs
--   FROM pg_proc
--   WHERE proname = 'enforce_veteran_award_non_admin';

-- Negative test (should raise exception):
--   INSERT INTO public.season_awards (season_id, member_id, award_type)
--   VALUES (
--     (SELECT id FROM public.seasons LIMIT 1),
--     (SELECT id FROM public.members WHERE is_admin = true LIMIT 1),
--     'veteran'
--   );
--   -- Expected: ERROR: Veteran Award can only be
--   -- awarded to a non-admin member

-- Positive test (should succeed, then cleanup):
--   INSERT INTO public.season_awards (season_id, member_id, award_type)
--   VALUES (
--     (SELECT id FROM public.seasons LIMIT 1),
--     (SELECT id FROM public.members WHERE is_admin = false LIMIT 1),
--     'veteran'
--   );
--   -- Expected: INSERT 0 1
--   -- Then DELETE the test row.
