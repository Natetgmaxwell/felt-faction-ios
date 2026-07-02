-- =============================================================================
-- Migration 0009 pre-flight: discover FK references + current members state
-- =============================================================================
-- This is the diagnostic SQL the user runs BEFORE applying the migration,
-- per the migration-file-schema-drift pattern (the schema on disk is
-- not always the schema in the live DB).

-- 1. All FK constraints that reference public.members(id)
SELECT
  tc.table_schema,
  tc.table_name,
  tc.constraint_name,
  kcu.column_name,
  ccu.table_schema AS foreign_table_schema,
  ccu.table_name  AS foreign_table_name,
  ccu.column_name AS foreign_column_name,
  rc.update_rule,
  rc.delete_rule
FROM information_schema.table_constraints AS tc
JOIN information_schema.key_column_usage AS kcu
  ON tc.constraint_name = kcu.constraint_name
  AND tc.table_schema = kcu.table_schema
JOIN information_schema.constraint_column_usage AS ccu
  ON ccu.constraint_name = tc.constraint_name
  AND ccu.table_schema = tc.table_schema
JOIN information_schema.referential_constraints AS rc
  ON rc.constraint_name = tc.constraint_name
WHERE tc.constraint_type = 'FOREIGN KEY'
  AND ccu.table_name = 'members'
  AND ccu.table_schema = 'public'
ORDER BY tc.table_name;

-- 2. Current members table state — find the orphaned rows that need
-- to be migrated (the rsvp cascade was caused by these)
SELECT id, name, oauth_provider, oauth_subject, net_worth, is_admin,
       onboarding_complete, created_at
FROM public.members
WHERE oauth_provider = 'apple'
ORDER BY created_at DESC;

-- 3. The current members table columns (to verify which fields exist
-- before drafting the migration)
SELECT column_name, data_type, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'members'
ORDER BY ordinal_position;

-- 4. Auth.users rows (to confirm the auth.users.id we'll migrate to)
SELECT id, email, created_at
FROM auth.users
ORDER BY created_at DESC
LIMIT 10;
