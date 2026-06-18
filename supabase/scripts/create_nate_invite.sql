-- create_nate_invite.sql
-- One-time operation: create a felty_invite_codes row that
-- Nate (the user) can enter in the InvitationGateView vault
-- after signing in with Apple. This unlocks the .vaultLocked
-- state and transitions the auth state to .signedIn.
--
-- **Why this file exists:** the curl POST to
-- /auth/v1/admin/users returned email_exists — the
-- auth.users row for natetgmaxwell@icloud.com already
-- exists (was created by a prior Apple sign-in). The
-- iOS app's currentMember() query (members WHERE id =
-- auth.users.id) will return nil because the existing
-- members row's id (7725fc1e-...) doesn't match the
-- auth.users id. The vault is the post-sign-in gate, and
-- this code is the unlock primitive.
--
-- **Generated code format:** `felt_nate_<8-hex>` — the
-- `felt_` prefix matches the validateInvitation query's
-- expectations (the query is a substring-free match, so
-- any unique code works; the prefix is just for human
-- readability). The 8 random hex chars are 32 bits of
-- entropy — enough to avoid collisions at the scale of
-- Felt Faction's 12-person cap.
--
-- **Idempotent:** if you re-run this, the `code` will
-- differ (random) but the rows are independent. The old
-- row stays unused (used_at = null) — re-running just
-- creates a new code.
--
-- **To run via Supabase dashboard SQL editor:**
--   1. https://supabase.com/dashboard/project/kbcolzryevzmlgtjthqq/sql
--   2. New query → paste this file's contents → Run
--   3. The final SELECT returns the new code + expires_at —
--      copy the code for use in the iOS app's vault

INSERT INTO public.felty_invite_codes (
  id,
  code,
  member_id,             -- null until claimed
  created_at,
  created_by,            -- the admin who created the invite
  expires_at,
  used_at,               -- null until consumed
  used_by_telegram_id,
  used_by_member_id
)
VALUES (
  gen_random_uuid(),
  'felt_nate_' || lower(encode(gen_random_bytes(4), 'hex')),
  NULL,
  NOW(),
  '7725fc1e-df20-4cc8-9e61-45bb37ca36a9'::uuid,
  NOW() + INTERVAL '7 days',
  NULL,
  NULL,
  NULL
)
RETURNING
  code            AS invite_code,
  created_at,
  expires_at,
  created_by;

-- Verification: confirm the row landed
SELECT
  code,
  created_at,
  expires_at,
  used_at IS NULL        AS unused,
  expires_at > NOW()    AS not_expired
FROM public.felty_invite_codes
WHERE created_by = '7725fc1e-df20-4cc8-9e61-45bb37ca36a9'::uuid
  AND used_at IS NULL
  AND expires_at > NOW()
ORDER BY created_at DESC
LIMIT 1;
