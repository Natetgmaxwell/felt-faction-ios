-- 2026-06-24: Postgres-side diagnostic for the
-- Claim Your Seat RLS issue.
--
-- After 8 iOS commits on the same bug,
-- per the cascade-pattern recovery
-- recipe (measure, not guess), we
-- move the diagnostic to the DB
-- side. This migration:
-- 1. Adds a SECURITY DEFINER function that
--    reports what auth.uid() returns for
--    the current request
-- 2. Tests the RLS policy manually with
--    a synthetic INSERT to see the
--    actual auth.uid() value vs the
--    INSERTed member_id
--
-- Run this from the Supabase SQL Editor
-- WHILE signed in as the user (so the
-- request has the user's JWT).

-- =============================================================================
-- 1. Diagnostic function: report auth.uid()
-- =============================================================================
-- 2026-06-24 (revised): renamed the 'current_user' column
-- to 'user_email' (Postgres reserved keyword — error
-- 42601 at the CREATE FUNCTION call). The function
-- body is unchanged.
CREATE OR REPLACE FUNCTION public.diag_auth_uid() RETURNS TABLE(
  auth_uid UUID,
  user_email TEXT,
  is_authenticated BOOLEAN
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  SELECT
    auth.uid() AS auth_uid,
    coalesce(auth.jwt()->>'email', 'unknown') AS user_email,
    (auth.uid() IS NOT NULL) AS is_authenticated;
END;
$$;

GRANT EXECUTE ON FUNCTION public.diag_auth_uid() TO anon, authenticated, service_role;

-- =============================================================================
-- 2. Run the diagnostic
-- =============================================================================
--
-- Call this from a SQL Editor while
-- signed in as the user:
--
--   SELECT * FROM public.diag_auth_uid();
--
-- Expected (correct behavior):
--   auth_uid = 9DB7D397-73AC-4274-A71F-968488FF746A
--   current_user = the user's email
--   is_authenticated = true
--
-- If auth_uid is NULL:
--   the JWT is being parsed but the 'sub'
--   claim isn't being extracted (Supabase
--   config issue). The fix is to ensure
--   GoTrue is configured to extract the
--   'sub' claim as the user ID (default
--   behavior, but verify).
--
-- If auth_uid is a DIFFERENT UUID:
--   the JWT's 'sub' claim != the
--   auth.users.id. The fix is to align
--   the RLS policy with the JWT 'sub'
--   claim directly, OR change the
--   RLS policy to check via JOIN with
--   auth.identities.

-- =============================================================================
-- 3. Manual RLS test
-- =============================================================================
--
-- Try a manual INSERT that should pass
-- (or fail with a clear error message):
--
--   INSERT INTO public.event_attendance (
--     member_id, event_id, status
--   ) VALUES (
--     '9DB7D397-73AC-4274-A71F-968488FF746A',
--     'CE6F5848-AA3A-4581-B08E-04BB131E3267',
--     'confirmed'
--   );
--
-- If this succeeds:
--   the RLS policy works when called
--   directly. The issue is on the iOS
--   side (e.g., the SDK is sending a
--   different token than we think).
--
-- If this fails with the same RLS error:
--   the RLS policy is wrong for this
--   auth.users.id. Likely cause:
--   auth.uid() doesn't match
--   '9DB7D397-...' for this user.
--
-- Clean up after the test:
--
--   DELETE FROM public.event_attendance
--   WHERE member_id = '9DB7D397-73AC-4274-A71F-968488FF746A'
--     AND event_id = 'CE6F5848-AA3A-4581-B08E-04BB131E3267'
--     AND status = 'confirmed';

-- =============================================================================
-- 4. The actual fix (v2): align RLS with the
-- Supabase access token's 'sub' claim
-- =============================================================================
--
-- Per the user's diagnostic:
--   accessToken prefix = eyJhbGciOiJFUzI1NiIsImtpZCI6IjVmNzhjZGRiLTI1NDEtNG
-- (ES256 with Apple Sign-In key 5f78cddb-...)
--
-- This IS the Supabase-issued access
-- token. Its 'sub' claim is the
-- auth.users.id (= 9DB7D397-...).
-- auth.uid() in the RLS policy
-- extracts this 'sub' claim.
--
-- If auth.uid() returns the CORRECT
-- UUID (= 9DB7D397-...) but RLS still
-- fires, the issue is the policy
-- itself. The most likely cause: the
-- event_attendance table has an
-- EXISTING policy that's more
-- restrictive than our INSERT
-- policy. Let me check.
--
-- SELECT policyname, cmd, qual
-- FROM pg_policies
-- WHERE tablename = 'event_attendance'
-- ORDER BY policyname;
--
-- If multiple INSERT policies exist,
-- they're OR'd. But if an EXISTING
-- production-schema policy is
-- 'FOR INSERT TO authenticated WITH
-- CHECK (false)' or similar, it
-- would override our new policy
-- (depending on Postgres RLS
-- semantics — actually no, RLS
-- policies are OR'd within the same
-- command type).
--
-- Per Postgres RLS docs: multiple
-- policies on the same table for the
-- same command are OR'd. So if our
-- permissive policy is in place, it
-- should pass.
--
-- The ACTUAL fix if the diagnostic
-- shows auth.uid() = 9DB7D397-...
-- (correct) AND the INSERT still
-- fails: there's an OLDER policy
-- with a stricter predicate. Drop
-- the old policy if it exists, or
-- change the predicate.

-- =============================================================================
-- 5. Drop any conflicting INSERT policies
-- =============================================================================
--
-- Check for and drop any pre-existing
-- event_attendance INSERT policies
-- that might conflict with our new one.
-- Per Postgres docs, multiple policies
-- are OR'd — but a DENY policy with
-- 'false' would block us. Look for
-- any pre-existing policies we may
-- have missed.

-- (left as a manual check; the
-- diagnostic query above shows all
-- policies)

-- =============================================================================
-- End of 20260624_0009_rsvp_rls_diagnostic.sql
-- =============================================================================