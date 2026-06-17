-- insert_nate_member.sql
-- One-time operation: insert the user "Nate" into the Felt Faction
-- `members` table so the iOS app's `currentMember()` lookup can find
-- them after they sign in with Apple.
--
-- **Why this file exists:** the user's local Supabase credentials
-- (at `~/.supabase/`) are authorized for the Hydrolyze project
-- (`flidjtldfvrrntzwtnsq`), not Felt Faction (`kbcolzryevzmlgtjthqq`).
-- The iOS xcconfig has the Felt Faction Supabase URL but a
-- truncated anon key. So neither `supabase db query --linked` nor
-- direct psql with local creds can reach Felt Faction. The user
-- needs to run this in the Felt Faction Supabase dashboard's
-- SQL editor, OR paste the service role key + DB password so the
-- LLM can run it via psql.
--
-- **Idempotent:** the ON CONFLICT clause makes this safe to re-run
-- without errors.
--
-- **To run via Supabase dashboard:**
--   1. Go to https://supabase.com/dashboard/project/kbcolzryevzmlgtjthqq
--   2. SQL Editor → New query
--   3. Paste this file's contents
--   4. Run
--
-- **To run via psql** (after the user pastes the service role key
-- + DB password):
--   PGPASSWORD='<db-password>' psql \
--     -h <pooler-host> -p 6543 \
--     -U postgres.kbcolzryevzmlgtjthqq \
--     -d postgres \
--     -f supabase/scripts/insert_nate_member.sql

INSERT INTO public.members (
  id,
  name,
  is_admin,
  broadcast_briefing,
  broadcast_reminder,
  broadcast_recap,
  onboarding_complete
)
VALUES (
  '7725fc1e-df20-4cc8-9e61-45bb37ca36a9',
  'Nate',
  true,
  true,
  true,
  true,
  false
)
ON CONFLICT (id) DO UPDATE SET
  name = EXCLUDED.name,
  is_admin = EXCLUDED.is_admin,
  broadcast_briefing = EXCLUDED.broadcast_briefing,
  broadcast_reminder = EXCLUDED.broadcast_reminder,
  broadcast_recap = EXCLUDED.broadcast_recap;

-- Verify
SELECT id, name, is_admin, oauth_provider, oauth_subject, current_working_hand
FROM public.members
WHERE id = '7725fc1e-df20-4cc8-9e61-45bb37ca36a9';
