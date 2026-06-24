-- 2026-06-24: clean up orphan members rows from
-- prior broken Apple sign-ins (where
-- oauth_subject was an empty string)
--
-- **Context:**
-- Prior commits (before 0f47d55) called
-- appState.completeSignInWithApple(...) WITHOUT
-- passing credential.user (the Apple subject
-- UUID). AppState constructed OAuthResult with
-- subject="", causing:
-- 1. Every sign-in wrote a NEW members row
-- 2. The row's oauth_subject was ""
-- 3. The new auth flow (OAuth-identity lookup)
--    can't find these rows because subject is
--    empty
-- 4. The lookup-by-id path DOES find them
--    because the row's id = session.user.id
--    (Apple subject) — but only because the
--    prior broken code used Apple subject as
--    the members.id
--
-- **The cleanup:**
-- 1. DELETE the orphan rows with oauth_subject
--    = '' AND no associated auth.users link
--    (i.e., these rows have no corresponding
--    Supabase auth.users entry — they're
--    standalone orphans from the broken flow)
-- 2. OR migrate them: UPDATE the row to set
--    oauth_subject = id (the row's id is the
--    Apple subject UUID, which we now know
--    because of the diagnostic prints in
--    commit e69cb1a)
--
-- **Why migration (option 2) is safer:**
-- The orphan rows have members.name = '' and
-- members.net_worth populated (the user has
-- historical data). Deleting would lose that.
-- Migrating preserves the data.
--
-- **The SQL:**
-- UPDATE public.members
-- SET oauth_subject = id::text,
--     updated_at = NOW()
-- WHERE oauth_provider = 'apple'
--   AND (oauth_subject IS NULL OR oauth_subject = '')
--   AND id::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
--
-- (the regex ensures id is a valid UUID format
-- before we copy it to oauth_subject)
--
-- **Idempotency:** the WHERE clause only
-- matches rows with empty oauth_subject, so
-- re-running is a no-op.
--
-- **Safety:** this only updates rows that
-- satisfy BOTH:
-- 1. oauth_provider = 'apple' (the broken flow
--    was Apple-specific)
-- 2. oauth_subject is empty
-- 3. id is a valid UUID format
--
-- Non-broken rows are untouched.

DO $$
DECLARE
  affected_count INT;
BEGIN
  -- 2026-06-24 (revised): the members table has
  -- no `updated_at` column. The original UPDATE
  -- included `updated_at = NOW()` which the DB
  -- correctly rejected (error 42703). The
  -- oauth_subject change is what matters; no
  -- timestamp column to update.
  UPDATE public.members
  SET oauth_subject = id::text
  WHERE oauth_provider = 'apple'
    AND (oauth_subject IS NULL OR oauth_subject = '')
    AND id::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';

  GET DIAGNOSTICS affected_count = ROW_COUNT;
  RAISE NOTICE 'migrated % orphan member rows from broken Apple sign-in flow', affected_count;
END $$;

-- =============================================================================
-- Verification after applying:
-- =============================================================================
--
--   SELECT id, name, oauth_provider, oauth_subject, net_worth
--   FROM public.members
--   WHERE oauth_provider = 'apple'
--   ORDER BY created_at DESC;
--
-- Expected: all rows have oauth_subject =
-- a valid UUID (not empty). The user's row
-- (Nate, id 7725fc1e-...) should now have
-- oauth_subject = '7725fc1e-df20-4cc8-9e61-45bb37ca36a9'.

-- =============================================================================
-- End of 20260624_0007_migrate_orphan_members.sql
-- =============================================================================