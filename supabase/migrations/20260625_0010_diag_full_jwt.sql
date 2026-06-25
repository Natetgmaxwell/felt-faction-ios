-- 2026-06-25: add diag_full_jwt() to surface the full JWT claims
-- from a PostgREST request.
--
-- Why: per concepts/diag-auth-uid-null-jwt-sub-not-matching-auth-users-id
-- (2026-06-25), the rsvp RLS rejection has 3 plausible root causes
-- that all manifest as auth.uid() = NULL. The disambiguator is the
-- full JWT — specifically the sub claim and the role claim.
--
-- The existing diag_auth_uid() returns:
--   auth_uid | user_email | is_authenticated
--   null     | unknown    | false
--
-- This function returns the FULL claims as JSON so we can see exactly
-- what PostgREST is parsing:
--   - sub: should be '9db7d397-73ac-4274-a71f-968488ff746a' (auth.users.id)
--     if NULL or '000417.a617028500354e038cda2d22d8a3dbad.0229', GoTrue
--     is misconfigured
--   - role: should be 'authenticated'
--     if 'anon', PostgREST isn't seeing the JWT
--   - email: should be the user's email
--     if NULL, the JWT is missing claims
--   - exp: should be in the future
--     if NULL or in the past, the JWT is expired

CREATE OR REPLACE FUNCTION public.diag_full_jwt() RETURNS jsonb
LANGUAGE sql STABLE
AS $$
  SELECT current_setting('request.jwt.claims', true)::jsonb
$$;

GRANT EXECUTE ON FUNCTION public.diag_full_jwt() TO authenticated, anon;
