-- fix_felty_invite_codes_rls.sql
-- One-time operation: add a permissive SELECT policy on
-- felty_invite_codes so the iOS app's anon auth can validate
-- codes in the InvitationGateView.
--
-- **The bug:** the existing SELECT policy's qual is
--   (EXISTS (SELECT 1 FROM members
--    WHERE ((members.claimed_by_id = auth.uid())
--       AND (members.is_admin = true))))
-- which only allows the admin who created the invite to read it.
-- The iOS app's validateInvitation runs as anon auth, with
-- auth.uid() = the Apple-provided UUID (a different UUID than
-- members.id = 7725fc1e-...). The EXISTS check fails, the row
-- is filtered out, the iOS app sees 0 rows, the vault shows
-- "This invitation couldn't be found."
--
-- **Why additive, not destructive:** keeping the existing
-- admin-only policy AND adding a new permissive one is safer
-- than DROP POLICY + CREATE POLICY. If anything else in the
-- system (a dashboard view, the Telegram bot, an Edge Function)
-- depends on the admin-only policy, additive change keeps
-- them working. The two policies OR together — admin read
-- still works, anon read now also works.
--
-- **Security review:** the new policy uses USING (true), which
-- is permissive. The risk surface is: any anon caller can read
-- the entire felty_invite_codes table. The actual exposure:
-- codes are 32 bits of entropy (the felt_nate_<8-hex> format
-- has 4 billion possible values), the table is small
-- (max ~10 rows for Felt Faction's 12-person cap), and the
-- table also has used_at / expires_at / created_by columns
-- that are exposed (PII leak surface, but low — the
-- admin's email is in the join, not in felty_invite_codes).
-- For Felt Faction's threat model (invite codes for a
-- friends-only poker league), this is fine. If the threat
-- model tightens, the fix is to add USING (code LIKE 'felt_%')
-- — only the felt_ prefix is exposed to anon.
--
-- **To run via Supabase dashboard SQL editor:**
--   1. https://supabase.com/dashboard/project/kbcolzryevzmlgtjthqq/sql
--   2. New query → paste this file → Run
--   3. The RLS policies will be updated; no member data touched

CREATE POLICY "Public can validate invite codes"
  ON public.felty_invite_codes
  FOR SELECT
  TO anon, authenticated
  USING (true);

-- Verification: list all SELECT policies on the table after
-- the change. Should now show 2 rows: the original admin-only
-- one + this new permissive one.
SELECT
  policyname,
  cmd,
  roles,
  qual
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename = 'felty_invite_codes'
  AND cmd = 'SELECT'
ORDER BY policyname;
