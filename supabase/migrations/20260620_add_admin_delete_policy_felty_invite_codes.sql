-- 2026-06-20: admins can DELETE invite codes.
--
-- User bug report: "When you go in to
-- invite a member under the pending
-- invitation setting, there seems to be
-- some issues canceling pending
-- invitations. I just don't think it's
-- going through. The button is there and
-- it's clickable, but when I click
-- cancel, there's a brief loading symbol
-- and then nothing happens."
--
-- Root cause: the felty_invite_codes
-- table had policies for ALL, SELECT,
-- INSERT, UPDATE — but NO DELETE policy
-- for admins. The cancelInvite() Swift
-- method calls DELETE, which is rejected
-- silently by RLS (the catch block just
-- prints, the user sees the spinner
-- appear and disappear with no visible
-- effect). The invite row stays in the DB
-- and reappears on refreshPendingInvites().
--
-- Verified the existing policies on
-- felty_invite_codes:
--
--   Admins can select invite codes (SELECT)
--   Admins can insert invite codes (INSERT)
--   Admins can update invite codes (UPDATE)
--   <-- missing DELETE
--   Public can validate invite codes (SELECT)
--   Service role has full access (ALL)
--
-- The fix matches the existing admin
-- pattern (claimed_by_id = auth.uid()
-- AND is_admin = true).
--
-- 2026-06-20 (same day): made idempotent
-- with a DO block + IF NOT EXISTS check
-- against pg_policies. PostgreSQL's CREATE
-- POLICY doesn't support IF NOT EXISTS
-- natively, so the DO block is the canonical
-- idempotent pattern. Re-running this
-- migration after the policy already
-- exists is now a no-op (no 42710 error).

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Admins can delete invite codes'
      AND tablename = 'felty_invite_codes'
  ) THEN
    CREATE POLICY "Admins can delete invite codes"
    ON public.felty_invite_codes
    FOR DELETE
    TO authenticated
    USING (
      EXISTS (
        SELECT 1 FROM members
        WHERE members.claimed_by_id = auth.uid()
        AND members.is_admin = true
      )
    );
  END IF;
END
$$;

-- Also: the iOS code's cancelInvite()
-- method silently swallows the error
-- (the catch block just prints). Per
-- the v0 contract (errors are surfaced
-- to the user via appState.lastAuthError),
-- the iOS app should display the error
-- in the cancel row instead of showing
-- "nothing happens". A v0.1 follow-up:
-- surface the cancel error in the
-- pendingInviteRow's error label.
-- For now, the RLS fix unblocks the
-- happy path (admin taps cancel, row
-- deletes, list refreshes, row
-- disappears).
