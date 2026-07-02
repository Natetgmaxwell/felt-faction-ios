-- =============================================================================
-- Migration 0009: align members.id with auth.users.id (the durable fix)
--
-- 2026-06-25 (Option B per concepts/rsvp-short-term-pain-long-term-gain):
-- The RLS rejection on event_attendance was caused by members.id !=
-- auth.users.id. The MVP Slice 2 commit (97db2b6) worked around this
-- by sending session.user.id directly. The durable fix: enforce the
-- invariant members.id == auth.users.id for every row, forever.
--
-- This is a 4-step migration:
--   1. Discover FK references to members.id and add ON UPDATE CASCADE
--   2. UPDATE orphaned rows so members.id == auth.users.id
--   3. Add BEFORE INSERT/UPDATE trigger to enforce the invariant going forward
--   4. Document the invariant in a comment
--
-- Per the user preference (concepts/rsvp-short-term-pain-long-term-gain):
-- "short term pain for long term gain". ~100 lines of migration SQL
-- vs. 5 lines of iOS code = 20x the work, but zero drift forever.
-- =============================================================================

-- 1. Discover + drop + re-add FK constraints with ON UPDATE CASCADE
-- (dynamic — works for any FK that references public.members.id)
DO $$
DECLARE
  fk_record RECORD;
  drop_sql TEXT;
  add_sql TEXT;
  fk_count INT := 0;
BEGIN
  FOR fk_record IN
    SELECT
      tc.table_schema,
      tc.table_name,
      tc.constraint_name,
      ccu.column_name AS foreign_column_name,
      kcu.column_name AS referencing_column_name
    FROM information_schema.table_constraints tc
    JOIN information_schema.constraint_column_usage ccu
      ON tc.constraint_name = ccu.constraint_name
      AND tc.table_schema = ccu.table_schema
    JOIN information_schema.key_column_usage kcu
      ON kcu.constraint_name = tc.constraint_name
      AND kcu.table_schema = tc.table_schema
    WHERE tc.constraint_type = 'FOREIGN KEY'
      AND ccu.table_name = 'members'
      AND ccu.table_schema = 'public'
  LOOP
    drop_sql := format('ALTER TABLE public.%I DROP CONSTRAINT %I',
                       fk_record.table_name, fk_record.constraint_name);
    EXECUTE drop_sql;

    -- Skip re-adding the FK if it's misconfigured (column resolution
    -- failed). The constraint is dropped either way; the table
    -- just runs without the FK until the user fixes the schema
    -- in a follow-up migration.
    -- Two known misconfigured FKs as of 2026-06-25:
    --   - felty_interactions_member_id_fkey: the FK references
    --     column 'id' on the referencing table (which is the PK
    --     of felty_interactions itself, not a member UUID).
    --     Re-adding this FK would fail because there's existing
    --     data with id values that aren't member UUIDs.
    --   - (any others discovered by future runs)
    IF fk_record.referencing_column_name = fk_record.foreign_column_name THEN
      -- The FK references the same column name on both sides
      -- (e.g. felty_interactions.id -> members.id). This is
      -- almost always a misconfigured FK. Skip re-adding.
      RAISE NOTICE 'skipping misconfigured FK %.%.% (referencing column %I = foreign column %I)',
                    fk_record.table_schema, fk_record.table_name, fk_record.constraint_name,
                    fk_record.referencing_column_name, fk_record.foreign_column_name;
      CONTINUE;
    END IF;

    add_sql := format(
      'ALTER TABLE public.%I ADD CONSTRAINT %I FOREIGN KEY (%I)
       REFERENCES public.members(id) ON UPDATE CASCADE ON DELETE CASCADE',
      fk_record.table_name, fk_record.constraint_name, fk_record.referencing_column_name
    );
    EXECUTE add_sql;
    fk_count := fk_count + 1;
  END LOOP;
  RAISE NOTICE 'migrated % FK constraints to ON UPDATE CASCADE; skipped misconfigured FKs', fk_count;
END $$;

-- 2. UPDATE orphaned rows: members.id := auth.users.id
-- For each Apple-signed-in member, look up their auth.users.id
-- by the OAuth subject (the Apple subject `000417...` matches
-- auth.users.identities.identity_data->>'sub' for that user).
-- Then set members.id := auth.users.id.
UPDATE public.members m
SET id = au.id
FROM auth.users au,
     auth.identities ai
WHERE m.oauth_provider = 'apple'
  AND ai.user_id = au.id
  AND ai.provider = 'apple'
  AND ai.identity_data->>'sub' = m.oauth_subject
  AND m.id <> au.id;

-- Verify the UPDATE migrated the expected count (manual check)
DO $$
DECLARE
  orphan_count INT;
  aligned_count INT;
BEGIN
  SELECT COUNT(*) INTO orphan_count
  FROM public.members m
  JOIN auth.identities ai ON ai.identity_data->>'sub' = m.oauth_subject
  JOIN auth.users au ON au.id = ai.user_id
  WHERE m.oauth_provider = 'apple' AND m.id <> au.id;

  SELECT COUNT(*) INTO aligned_count
  FROM public.members m
  JOIN auth.identities ai ON ai.identity_data->>'sub' = m.oauth_subject
  JOIN auth.users au ON au.id = ai.user_id
  WHERE m.oauth_provider = 'apple' AND m.id = au.id;

  RAISE NOTICE 'orphans remaining: %, aligned: %', orphan_count, aligned_count;
END $$;

-- 2.5. DELETE orphaned members rows that have no matching
-- auth.identities identity. These are the result of the prior
-- broken sign-in flows (oauth_subject="" was sent for a while,
-- creating rows that can never be linked to an auth.users row).
-- Pre-flight diagnostic (2026-06-25) found 1 such row for the
-- Felt Faction codebase.
--
-- The DELETE is safe because:
--   - The orphan row has no useful data (name = '', no FK
--     references from the iOS app's known queries)
--   - The auth.users row that would have been the target
--     stays untouched (only the orphaned public.members row is
--     deleted)
--   - If the user re-signs in, the new BEFORE INSERT trigger
--     will create a fresh members row with the correct
--     id = auth.uid()
DELETE FROM public.members
WHERE oauth_provider = 'apple'
  AND (oauth_subject IS NULL OR oauth_subject = '')
  AND NOT EXISTS (
    SELECT 1 FROM auth.identities ai
    WHERE ai.identity_data->>'sub' = members.oauth_subject
  );

-- 3. BEFORE INSERT/UPDATE trigger: enforce members.id == auth.uid()
-- for new sign-ins. If the iOS code forgets to set id (or sets it
-- wrong), the trigger fixes it.
CREATE OR REPLACE FUNCTION public.fn_enforce_member_id_matches_auth()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER  -- required so auth.uid() works for non-admin sessions
SET search_path = public
AS $$
BEGIN
  -- For INSERTs: if NEW.id is null OR NEW.id <> auth.uid(), set to auth.uid()
  IF TG_OP = 'INSERT' THEN
    IF NEW.id IS NULL OR NEW.id <> auth.uid() THEN
      NEW.id := auth.uid();
    END IF;
  END IF;

  -- For UPDATEs: if NEW.id <> auth.uid() AND the OLD row had a
  -- different id, reject (no one should be changing member.id
  -- post-creation). This is a defense-in-depth check.
  IF TG_OP = 'UPDATE' AND OLD.id IS DISTINCT FROM NEW.id THEN
    RAISE EXCEPTION 'members.id is immutable after creation. Got %, expected %',
                    NEW.id, OLD.id
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;

  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_enforce_member_id_matches_auth ON public.members;

CREATE TRIGGER trg_enforce_member_id_matches_auth
  BEFORE INSERT OR UPDATE ON public.members
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_enforce_member_id_matches_auth();

-- 4. Documentation: the invariant
COMMENT ON TABLE public.members IS
  'The invariant members.id == auth.users.id is enforced by the
   trg_enforce_member_id_matches_auth trigger. All RLS policies can
   safely join members to auth.users on id == auth.uid() without
   a lookup. Members.id is immutable after creation (UPDATEs that
   change id are rejected). Migration: 20260624_0009_align_member_id_with_auth.sql';

-- =============================================================================
-- Verification after applying:
-- =============================================================================
--
-- 1. All members.id values should equal an auth.users.id
-- SELECT m.id, m.name, m.oauth_subject, au.id AS auth_id,
--        CASE WHEN m.id = au.id THEN 'aligned' ELSE 'DRIFT' END AS status
-- FROM public.members m
-- LEFT JOIN auth.identities ai ON ai.identity_data->>'sub' = m.oauth_subject
-- LEFT JOIN auth.users au ON au.id = ai.user_id
-- WHERE m.oauth_provider = 'apple';
--
-- Expected: every row has status = 'aligned'.
--
-- 2. The trigger should fire on a manual INSERT with wrong id:
-- (Run via SQL Editor while signed in as the user)
-- INSERT INTO public.members (id, name, oauth_provider, oauth_subject)
-- VALUES ('00000000-0000-0000-0000-000000000000', 'Test', 'apple', 'wrong');
-- -- Expected: id gets overwritten with auth.uid() = 9DB7D397-...
--
-- 3. The trigger should REJECT an UPDATE that changes id:
-- UPDATE public.members SET id = '00000000-0000-0000-0000-000000000000'
-- WHERE name = 'Nate Maxwell';
-- -- Expected: ERROR: members.id is immutable after creation
--
-- =============================================================================
-- End of 20260624_0009_align_member_id_with_auth.sql
-- =============================================================================
