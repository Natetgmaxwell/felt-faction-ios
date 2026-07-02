-- 2026-06-20: Veteran Award can only be awarded to non-admin members.
--
-- User decision (2026-06-20, "go with option 1"):
-- Option 1 of three enforcement layers I
-- surfaced. The canonical pattern for
-- Felt Faction (per the real-casino
-- framing): DB-level constraint, the
-- other two layers are defense-in-depth.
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
-- **Constraint design:**
--
-- Cross-table CHECK constraint that
-- fires on every INSERT and UPDATE to
-- season_awards:
--
--   IF award_type = 'veteran'
--   THEN the referenced member
--   (season_awards.member_id) must
--   have members.is_admin = false
--
-- PostgreSQL CHECK constraints can
-- reference other tables (they're
-- evaluated at INSERT/UPDATE time,
-- not when the referenced table
-- changes — see "edge case: member
-- becomes admin later" below).
--
-- The constraint is named
-- `veteran_award_non_admin_check` for
-- clear identification in pg_constraint.
--
-- **Edge case: member becomes admin later**
--
-- If a member is awarded Veteran while
-- non-admin, then later becomes admin
-- (e.g., promoted during the same
-- season), the historical award row
-- is NOT re-validated. PostgreSQL only
-- checks CHECK constraints on INSERT/
-- UPDATE to the constraint's table,
-- not when referenced tables change.
-- This is correct behavior: the
-- Veteran was valid at award time, the
-- historical record stays valid. If
-- the season_awards row is later
-- UPDATED (e.g., to fix a typo), the
-- CHECK re-runs and would fail — but
-- that's a separate scenario (and the
-- right behavior: don't allow updating
-- a valid Veteran to "still be valid
-- for an admin").
--
-- **Why not a CHECK on `value` or
-- `context`?**
--
-- The award_type is the signal; the
-- value/context are arbitrary payload.
-- The CHECK only needs to gate on
-- award_type. value/context stay
-- free-form JSONB for future awards
-- that don't have analogous
-- qualifications.
--
-- **Idempotent via DO block** —
-- PostgreSQL ALTER TABLE ADD CONSTRAINT
-- doesn't have IF NOT EXISTS natively.
-- The DO block + pg_constraint lookup
-- is the canonical pattern. Re-running
-- this migration is a no-op.

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'veteran_award_non_admin_check'
      AND conrelid = 'public.season_awards'::regclass
  ) THEN
    ALTER TABLE public.season_awards
    ADD CONSTRAINT veteran_award_non_admin_check
    CHECK (
      award_type <> 'veteran'
      OR NOT EXISTS (
        SELECT 1 FROM members
        WHERE members.id = season_awards.member_id
          AND members.is_admin = true
      )
    );
  END IF;
END
$$;

-- **Verification queries** (run after applying):
--
-- Confirm the constraint exists:
--   SELECT conname, pg_get_constraintdef(oid)
--   FROM pg_constraint
--   WHERE conname = 'veteran_award_non_admin_check';
--
-- Confirm the constraint fires (negative test):
--   INSERT INTO season_awards (season_id, member_id, award_type)
--   VALUES (
--     (SELECT id FROM seasons LIMIT 1),
--     (SELECT id FROM members WHERE is_admin = true LIMIT 1),
--     'veteran'
--   );
--   -- Expected: ERROR: new row for relation
--   -- "season_awards" violates check
--   -- constraint "veteran_award_non_admin_check"
--
-- Confirm the constraint allows (positive test):
--   INSERT INTO season_awards (season_id, member_id, award_type)
--   VALUES (
--     (SELECT id FROM seasons LIMIT 1),
--     (SELECT id FROM members WHERE is_admin = false LIMIT 1),
--     'veteran'
--   );
--   -- Expected: INSERT 0 1 (success)
--   -- Then DELETE the test row to clean up.
