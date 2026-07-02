-- =============================================================================
-- Migration 0014: broadcasts.status_check widen to the union of enums
--
-- 2026-06-30: User reported "new row for relation 'broadcasts' violates
-- check constraint 'broadcasts_status_check'" on the Archive page's New
-- Session modal. The iOS createEvent(...) calls the create_event RPC
-- (migration 20260622_0003) which INSERTs into broadcasts with
-- status='pending'. The LIVE constraint's allow-list was:
--
--   ('scheduled', 'sending', 'sent', 'failed', 'cancelled')
--
-- (queried via pg_get_constraintdef; user's paste 2026-06-30). 'pending'
-- is NOT in that allow-list. So the iOS-side status vocabulary
-- ('pending' | 'sent' | 'failed') and the live DB-side enum (the 5-value
-- lifecycle above) DIVERGED, likely because the broadcasts table was
-- created out-of-band (per references/migration-file-schema-drift-pattern)
-- with one enum, and migrations have been documenting a different one.
--
-- Pattern matches the 20260628_0012 stack_submissions_status_check widening:
-- DROP + ADD the constraint with the UNION of every status value every
-- surface might write. Both iOS + Edge Function code continue to work
-- untouched; the new send-broadcast Edge Function (already deployed) writes
-- 'sent' or 'failed' (both in the union). iOS Broadcast model comment
-- ('pending' | 'sent' | 'failed') is satisfied. A future send-broadcast
-- enhancement that transitions to 'sending' before 'sent'/'failed' is also
-- satisfied.
--
-- Why widen (not replace the iOS-side status with 'scheduled'):
--
--   The Live DB enum (scheduled, sending, sent, failed, cancelled) is a
--   fuller lifecycle than what iOS needs to express. Forcing iOS to
--   adopt the live enum would leak DB-state-machine vocabulary into the
--   UI ("Your invitation is scheduled" — fine; but iOS would now also
--   need to understand 'sending' vs 'sent' vs 'failed' just to surface
--   a broadcast row in the Briefing, which it doesn't need to). Widen
--   the union; let each surface pick its own granularity.
--
-- Anti-pattern: rewriting the RPC's INSERT to use 'scheduled' instead
-- of 'pending'. This would make iOS's Broadcast.status comment stale
-- (the iOS model says 'pending'), and the iOS-side SELECT on
-- broadcasts.status='pending' would silently return 0 rows. Same bug
-- class as the 2026-06-25 stack_submissions_status_check fix.
--
-- Verification AFTER applying:
--   SELECT pg_get_constraintdef(oid) FROM pg_constraint
--    WHERE conname = 'broadcasts_status_check';
--   -- Expected: CHECK with all 6 status values
--
--   -- Then re-test create_event:
--   SELECT public.create_event(
--     now() + interval '7 days', 'Test Location',
--     'Test Theme', 12, 'Test felty line',
--     '{"kind":"active_members","is_admin":false}'::JSONB
--   );
--   -- Expected: returns a UUID (no error this time)
-- =============================================================================

-- 1. Drop the existing narrow constraint.
ALTER TABLE public.broadcasts
  DROP CONSTRAINT IF EXISTS broadcasts_status_check;

-- 2. Replace with the union of every status surface's vocabulary.
--    Order doesn't matter for constraint semantically; grouped for
--    readability (iOS + send-broadcast + future).
ALTER TABLE public.broadcasts
  ADD CONSTRAINT broadcasts_status_check
  CHECK (status = ANY (ARRAY[
    -- iOS Broadcast model comment declares these three:
    'pending',
    'sent',
    'failed',
    -- Live DB enum that was on the table before this migration:
    'scheduled',
    'sending',
    'cancelled'
  ]::text[]));

-- =============================================================================
-- Idempotency: DROP + re-ADD works whether the constraint was there or not.
-- A second application of this migration will: DROP (no-op if already the
-- new version), ADD (matches the existing definition, no-op).
--
-- Rollback (manual, if ever needed):
--   ALTER TABLE public.broadcasts
--     DROP CONSTRAINT broadcasts_status_check;
--   -- Replace with the original narrow allow-list:
--   ALTER TABLE public.broadcasts
--     ADD CONSTRAINT broadcasts_status_check
--     CHECK (status = ANY (ARRAY[
--       'scheduled', 'sending', 'sent', 'failed', 'cancelled'
--     ]::text[]));
-- =============================================================================
-- End of 20260630_0014_broadcasts_status_check_widen.sql
-- =============================================================================
