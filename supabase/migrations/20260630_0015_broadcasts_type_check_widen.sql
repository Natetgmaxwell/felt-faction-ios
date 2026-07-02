-- =============================================================================
-- Migration 0015: broadcasts.type_check widen to the union of enums
--
-- 2026-06-30 (third iteration of the broadcasts constraint-drift class):
-- After migration 0014 widened `broadcasts.status_check`, the user
-- re-attempted Create on iPad and got a NEW error:
--   "new row for relation 'broadcasts' violates check constraint
--    'broadcasts_type_check'"
--
-- The user's diagnostic paste (2026-06-30):
--   CHECK ((type = ANY (ARRAY['briefing'::text, 'reminder'::text,
--                              'recap'::text, 'custom'::text])))
--
-- The migration `20260622_0003_create_event_rpc.sql` writes
-- `type = 'event_created'` inside the create_event RPC body. Live
-- constraint rejects it because 'event_created' is NOT in the
-- live allow-list — the same schema-drift root cause as 0014.
--
-- Same shape as 0012 (stack_submissions_status_check) and 0014
-- (broadcasts_status_check): the broadcasts table was created
-- out-of-band, so its constraints document one enum and the
-- migrations document another. The fix is the same: DROP + ADD
-- with the UNION of every type value every surface might write.
--
-- Vocabulary sources for the union:
--   Live DB constraint (from user's pg_get_constraintdef paste):
--     'briefing', 'reminder', 'recap', 'custom'
--   create_event RPC body (from migration 20260622_0003):
--     'event_created'
--   iOS Broadcast.swift model comment:
--     'briefing' | 'reminder' | 'recap'  (read-only side; iOS never
--     writes `type`, only decodes it from RPC/server-created rows)
--
-- Union = 'briefing' + 'reminder' + 'recap' + 'custom' + 'event_created'
--
-- Why widen to include 'event_created' (rather than rewrite the RPC
-- to use a different value):
--
--   The RPC's contract is documented to write 'event_created'.
--   Changing it to 'event_created_reminder' or 'briefing' would
--   silently break any future iOS-side filter that says
--   `WHERE type = 'event_created'` to find broadcasts that
--   triggered an event-creation push (for cleanup, recap, or
--   analytics purposes). Same anti-pattern as the 0014 widening:
--   never narrow by changing one side; widen by accepting
--   every documented value.
--
--   Future writes from any source can extend the union via the
--   same DROP + ADD pattern; the migration history is the
--   canonical log of which enum values were valid when.
--
-- Anti-pattern (avoided):
--   - Substituting 'event_created' for 'briefing' in the RPC.
--     The RPC's contract is documented as 'event_created'. The
--     semantic distinction between an event-creation broadcast
--     (pushed to members at event creation) and a pre-session
--     briefing (pushed 48h before) matters — same column, two
--     different broadcast events. Forcing a single value loses
--     the distinction.
--
-- Verification AFTER applying:
--   SELECT pg_get_constraintdef(oid) FROM pg_constraint
--    WHERE conname = 'broadcasts_type_check';
--   -- Expected: CHECK with all 5 type values
--
--   -- Then re-attempt Create on iPad's New Session modal:
--   -- Should succeed this time. The create_event RPC's
--   -- `INSERT INTO broadcasts (..., type, ...) VALUES (..., 'event_created', ...)`
--   -- is now accepted.
--
-- Operational note: this is the THIRD constraint widened on the
-- `broadcasts` table in this turn. If / when a fourth drifts
-- (likely candidates: anything CHECK on `recipient_filter` JSONB
-- shape, `scheduled_for` ranges, etc.), consider sweeping all
-- CHECK constraints on the table in one migration rather than
-- playing whack-a-mole one at a time:
--
--   SELECT conname, pg_get_constraintdef(oid)
--     FROM pg_constraint
--    WHERE conrelid = 'public.broadcasts'::regclass
--      AND contype = 'c';
--
-- Each constraint's allow-list can be widened in the same DROP + ADD
-- pattern as 0014 / 0015.
-- =============================================================================

-- 1. Drop the existing narrow type constraint.
ALTER TABLE public.broadcasts
  DROP CONSTRAINT IF EXISTS broadcasts_type_check;

-- 2. Replace with the union of every type value every surface
--    might write. Grouped by surface for readability.
ALTER TABLE public.broadcasts
  ADD CONSTRAINT broadcasts_type_check
  CHECK (type = ANY (ARRAY[
    -- iOS Broadcast model comment declares these three (read-only side):
    'briefing',
    'reminder',
    'recap',
    -- Live DB enum that was on the table before this migration:
    'custom',
    -- create_event RPC (migration 20260622_0003) writes this on
    -- event creation; the live DB didn't accept it until this
    -- widening:
    'event_created'
  ]::text[]));

-- =============================================================================
-- Idempotency: DROP + re-ADD works whether the constraint was there
-- or not. A second application: DROP (matches existing new version,
-- no-op), ADD (matches existing definition, no-op).
--
-- Rollback (manual, if ever needed):
--   ALTER TABLE public.broadcasts
--     DROP CONSTRAINT broadcasts_type_check;
--   ALTER TABLE public.broadcasts
--     ADD CONSTRAINT broadcasts_type_check
--     CHECK (type = ANY (ARRAY[
--       'briefing', 'reminder', 'recap', 'custom'
--     ]::text[]));
-- =============================================================================
-- End of 20260630_0015_broadcasts_type_check_widen.sql
-- =============================================================================
