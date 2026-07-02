-- 2026-06-20: create public.current_awards table (option C architecture).
--
-- User decision (2026-06-20, "go with option C"):
-- Keep `season_awards` as the historical log
-- with `UNIQUE (season_id, award_type)`
-- (one row per season per type — the
-- season-final award). Add a separate
-- `current_awards` table for the LIVE
-- current holder, UPSERTed at every
-- event close.
--
-- User's exact phrasing (assumption 1):
-- "I'd lean yes as well" — Phoenix stays
-- earned across a fresh loan. The badge
-- is a historical fact about a prior
-- redemption; a new loan starts a fresh
-- arc but doesn't un-earn the old badge.
--
-- User's exact phrasing (assumption 2):
-- "Let's do the migration now; there's no
-- point holding off" — apply this
-- migration immediately, don't wait.
--
-- **Architecture (option C):**
--
-- Two tables, different write semantics:
--
--   season_awards (existing) — historical
--   log. UNIQUE on (season_id, award_type)
--   — one row per season per type, the
--   season-final award. Written ONCE at
--   season end with the final winners.
--   The Veteran trigger (commit fe724f2)
--   protects this table against Veteran
--   to admin.
--
--   current_awards (NEW) — live view.
--   UPSERTed at every event close. The
--   Standings tab reads from here. UNIQUE
--   on (season_id, award_type) — one row
--   per season per type, but the row's
--   member_id changes as the badge
--   changes hands. The Veteran trigger
--   (parallel to fe724f2) protects this
--   table against Veteran to admin.
--
-- **Write patterns:**
--
-- At every event close (auto-assignment):
--   UPSERT current_awards (event_id, etc.)
--   — current holder changes
--
-- At season end (auto-assignment, final):
--   UPSERT season_awards (event_id, etc.)
--   — final winner locked in
--
-- The two tables are kept in sync by the
-- auto-assignment logic. If a row is in
-- current_awards but not yet in
-- season_awards, the season is still in
-- progress (the award might change hands
-- again before the season closes).
--
-- **Schema:**
--
-- current_awards mirrors season_awards
-- but adds event_id (the event that
-- triggered the most recent assignment)
-- and updates the UNIQUE shape:
--
--   id           UUID PK
--   season_id    UUID FK → seasons
--   award_type   TEXT (phoenix|veteran|whale|drowning)
--   member_id    UUID FK → members
--   event_id     UUID FK → events (nullable: NULL on initial
--               season-creation row, set when an event triggers
--               the most recent assignment)
--   value        NUMERIC (nullable, optional magnitude)
--   context      JSONB (nullable, optional metadata)
--   awarded_at   TIMESTAMPTZ (when the current holder took the
--               award — i.e., the most recent event close that
--               assigned it; updates on each UPSERT)
--
-- **RLS:**
--
-- Public can SELECT (anyone can see the
-- current holders — same as season_awards).
--
-- Admins (or service role) can INSERT and
-- UPDATE. The auto-assignment runs as the
-- admin's session (per the v5 design) OR
-- as service role (if Felty's cron takes
-- over later); both paths are protected
-- by the Veteran trigger.
--
-- **Veteran trigger (parallel to fe724f2):**
--
-- Same logic as the season_awards trigger,
-- just on current_awards. Validates the
-- rule on every INSERT and UPDATE:
-- `award_type <> 'veteran' OR recipient
-- is_admin = false`.
--
-- **Phoenix "stays earned" semantics:**
--
-- Per the user's confirmation (assumption 1
-- yes), the Phoenix badge is a historical
-- fact. Once earned, it stays on the
-- member's row in current_awards even if
-- the member takes a fresh loan. The new
-- loan starts a new redemption arc but
-- doesn't un-earn the prior Phoenix.
--
-- The trigger does NOT block re-earning
-- Phoenix on a fresh loan — it just
-- blocks Veteran to admins. The auto-
-- assignment logic decides whether a
-- fresh loan should reset Phoenix; this
-- migration just establishes the schema.
-- The auto-assignment logic (separate
-- work item) handles the "Phoenix stays"
-- rule.
--
-- **Idempotent:** all CREATE statements
-- use IF NOT EXISTS; CREATE TRIGGER uses
-- DROP TRIGGER IF EXISTS + DROP FUNCTION
-- IF EXISTS + CREATE OR REPLACE pattern.
-- Re-running this migration is a no-op.

-- 1. The current_awards table

CREATE TABLE IF NOT EXISTS public.current_awards (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    season_id   UUID NOT NULL REFERENCES public.seasons(id) ON DELETE CASCADE,
    award_type  TEXT NOT NULL,
    member_id   UUID NOT NULL REFERENCES public.members(id) ON DELETE CASCADE,
    event_id    UUID REFERENCES public.events(id) ON DELETE SET NULL,
    value       NUMERIC,
    context     JSONB,
    awarded_at  TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(),
    UNIQUE (season_id, award_type)
);

-- 2. RLS: public read

CREATE POLICY "Public can read current_awards"
    ON public.current_awards
    FOR SELECT
    USING (true);

-- 3. RLS: admins can insert

CREATE POLICY "Admins can insert current_awards"
    ON public.current_awards
    FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.members
            WHERE members.id = auth.uid()
            AND members.is_admin = true
        )
    );

-- 4. RLS: admins can update

CREATE POLICY "Admins can update current_awards"
    ON public.current_awards
    FOR UPDATE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.members
            WHERE members.id = auth.uid()
            AND members.is_admin = true
        )
    );

-- 5. Veteran trigger (parallel to fe724f2)
--    Defense-in-depth: protects the live
--    current_awards table against Veteran
--    to admin, regardless of who/what
--    inserts (admin session, server-side
--    cron with service role, app's
--    scheduled job).

DROP TRIGGER IF EXISTS veteran_current_award_non_admin_trigger
    ON public.current_awards;
DROP FUNCTION IF EXISTS public.enforce_veteran_current_award_non_admin();

CREATE OR REPLACE FUNCTION public.enforce_veteran_current_award_non_admin()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.award_type = 'veteran' THEN
        IF EXISTS (
            SELECT 1 FROM public.members
            WHERE id = NEW.member_id
            AND is_admin = true
        ) THEN
            RAISE EXCEPTION
                'Veteran Award can only be awarded to a non-admin member (recipient % is admin)',
                NEW.member_id
                USING ERRCODE = 'check_violation';
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER veteran_current_award_non_admin_trigger
    BEFORE INSERT OR UPDATE ON public.current_awards
    FOR EACH ROW
    EXECUTE FUNCTION public.enforce_veteran_current_award_non_admin();

-- **Verification queries** (run after applying):

-- Confirm the table exists:
--   SELECT table_name FROM information_schema.tables
--   WHERE table_schema = 'public' AND table_name = 'current_awards';

-- Confirm the columns:
--   SELECT column_name, data_type FROM information_schema.columns
--   WHERE table_schema = 'public' AND table_name = 'current_awards'
--   ORDER BY ordinal_position;

-- Confirm the UNIQUE constraint:
--   SELECT conname FROM pg_constraint
--   WHERE conrelid = 'public.current_awards'::regclass
--   AND contype = 'u';

-- Confirm RLS policies:
--   SELECT policyname, cmd FROM pg_policies
--   WHERE tablename = 'current_awards'
--   ORDER BY cmd, policyname;

-- Confirm the Veteran trigger:
--   SELECT tgname, tgenabled FROM pg_trigger
--   WHERE tgname = 'veteran_current_award_non_admin_trigger';

-- Negative test (Veteran to admin → BLOCKED):
--   INSERT INTO public.current_awards
--     (season_id, award_type, member_id)
--   SELECT s.id, 'veteran', m.id
--   FROM public.seasons s, public.members m
--   WHERE s.id = (SELECT id FROM public.seasons LIMIT 1)
--   AND m.id = (SELECT id FROM public.members WHERE is_admin = true LIMIT 1);
--   -- Expected: ERROR 23514 (check_violation)

-- Positive test (Veteran to non-admin → SUCCEEDED, then cleanup):
--   INSERT INTO public.current_awards
--     (season_id, award_type, member_id)
--   SELECT s.id, 'veteran', m.id
--   FROM public.seasons s, public.members m
--   WHERE s.id = (SELECT id FROM public.seasons LIMIT 1)
--   AND m.id = (SELECT id FROM public.members WHERE is_admin = false LIMIT 1)
--   ON CONFLICT (season_id, award_type) DO UPDATE
--     SET member_id = EXCLUDED.member_id,
--         event_id = EXCLUDED.event_id,
--         awarded_at = now();
--   -- Expected: INSERT 0 1
--   -- Then DELETE the test row.
