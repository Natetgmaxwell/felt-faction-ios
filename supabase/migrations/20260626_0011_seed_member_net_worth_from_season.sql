-- 2026-06-26: seed new members' net_worth from the active
-- season's starting_chip_allocation (the admin-set value)
--
-- User signal (2026-06-26):
--   "The amount each user starts with for the season is set in
--    the season settings. Let's make sure this is a dynamic
--    variable set in the settings by the admins and not
--    hardcoded."
--
-- **Root cause:** the admin-facing setting already exists —
-- `seasons.starting_chip_allocation`, editable in iOS Settings
-- (AppState.updateSeasonStart) and at season creation
-- (NewSeasonView / admin-create-season). But NO member-creation
-- path actually consumes it:
--   - AuthService.consumeInvitation()      (invite accept)
--   - AuthService.createMemberFromOAuth()   (sign-in, no invite)
-- both upsert the members row WITHOUT a net_worth field, so a
-- brand-new member falls back to the members.net_worth COLUMN
-- DEFAULT (a hardcoded value), NOT the season setting.
--
-- Verified 2026-06-26 via REST: the active season "2026" has
-- starting_chip_allocation = 340, yet new members were being
-- seeded with the static column default. The admin's setting
-- had no effect.
--
-- **The fix:** a BEFORE INSERT trigger on public.members that
-- sets net_worth from the active season's
-- starting_chip_allocation. This makes the season setting the
-- single source of truth, enforced at the data layer, so it
-- works identically for the iOS app AND the web admin surface
-- (both create members through the same Supabase — see
-- CLAUDE.md "do not break the web app"). It is also
-- tamper-resistant: a client cannot insert itself an arbitrary
-- starting balance.
--
-- Why BEFORE INSERT only (not UPDATE):
--   The member-join flow upserts with
--   onConflict: "oauth_provider,oauth_subject". On conflict
--   (a RETURNING user) PostgREST emits ON CONFLICT DO UPDATE
--   that touches only the payload columns — net_worth is NOT in
--   the payload, so an existing member's balance is preserved.
--   Only a genuine first-time INSERT is seeded. This matches the
--   existing UI copy: "Changes to the starting amount apply to
--   FUTURE member additions, not retroactively."
--
-- Why always override (vs only-when-null):
--   No current INSERT path provides net_worth, so there is
--   nothing legitimate to clobber, and always-overriding closes
--   the tamper vector. A future bulk data-import that needs to
--   set historical balances should temporarily DISABLE this
--   trigger (ALTER TABLE public.members DISABLE TRIGGER
--   trg_seed_member_net_worth) for the import, then re-enable.
--
-- Fallback: if there is no active season (v_allocation IS NULL),
-- net_worth is left untouched and the column default applies.
-- In normal operation there is always exactly one active season.

-- =============================================================================
-- 1. The trigger function
-- =============================================================================
-- SECURITY DEFINER so the SELECT on seasons bypasses RLS — the
-- joining user may not yet have read access to the seasons table.
CREATE OR REPLACE FUNCTION public.seed_member_net_worth()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_allocation integer;
BEGIN
  SELECT s.starting_chip_allocation
    INTO v_allocation
  FROM public.seasons s
  WHERE s.status = 'active'
  ORDER BY s.start_at DESC NULLS LAST
  LIMIT 1;

  IF v_allocation IS NOT NULL THEN
    NEW.net_worth := v_allocation;
  END IF;

  RETURN NEW;
END;
$$;

-- =============================================================================
-- 2. The trigger
-- =============================================================================
DROP TRIGGER IF EXISTS trg_seed_member_net_worth ON public.members;
CREATE TRIGGER trg_seed_member_net_worth
  BEFORE INSERT ON public.members
  FOR EACH ROW
  EXECUTE FUNCTION public.seed_member_net_worth();

-- =============================================================================
-- 3. Verify
-- =============================================================================
--
--   SELECT tgname, tgenabled
--   FROM pg_trigger
--   WHERE tgrelid = 'public.members'::regclass
--     AND tgname = 'trg_seed_member_net_worth';
--
-- Then create a test member (or have a new user accept an
-- invite) and confirm members.net_worth == the active season's
-- starting_chip_allocation (currently 340), not the old static
-- default.
--
-- =============================================================================
-- End of 20260626_0011_seed_member_net_worth_from_season.sql
-- =============================================================================
