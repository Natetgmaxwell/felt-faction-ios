-- 2026-06-20: seed current_awards with test data (Path A — user picked).
--
-- User decision (2026-06-20, "A"):
-- Populate test data in current_awards
-- so the Standings tab has badges to
-- display NOW. The integration is
-- wired (per the grep showing
-- AwardFrontRunnerRow + HallOfFameRow
-- in StandingsView.swift). The data
-- layer is the gap. Path A fills the
-- data layer with test rows so the
-- user can SEE the integration work.
--
-- **What this seeds:**
--
-- The 3 admin-open season awards (Phoenix,
-- Whale, Drowning). Veteran is SKIPPED
-- — the DB has 0 non-admin members
-- (only the 3 admin accounts: Nate,
-- Nathan Maxwell, and the third admin).
-- The Veteran trigger (commit fe724f2 +
-- the parallel trigger on current_awards)
-- will block Veteran to admin with
-- `ERROR 23514: Veteran Award can only
-- be awarded to a non-admin member`.
-- Veteran will appear when the first
-- non-admin member joins via the invite
-- flow.
--
-- **Award assignments (visual variety,
-- demonstrate that admins can hold
-- Phoenix/Whale/Drowning):**
--
--   Phoenix   → Nate (Apple OAuth)
--              redemption arc, admin-OK
--   Whale     → Nathan Maxwell
--              (legacy admin) — highest CC
--   Drowning  → the third admin
--              (the unnamed Google-OAuth
--              account) — most debt
--   Veteran   → SKIPPED (no non-admin)
--
-- **Why direct subqueries instead of
-- CTEs (the prior version's mistake):**
--
-- The prior version of this file used
-- CTEs named `season`, `nate`,
-- `nathan_maxwell`, `third_admin`.
-- PostgreSQL was parsing `FROM season s`
-- as a table reference (not a CTE alias)
-- and reporting `relation "season" does
-- not exist`. Likely a name-resolution
-- quirk in the Supabase SQL editor's
-- parser when the CTE name shadows a
-- reserved-ish word.
--
-- The fix: drop CTEs entirely. Use
-- direct subqueries in the VALUES
-- clause. The SQL is shorter, has no
-- scoping concerns, and reads
-- top-to-bottom.
--
-- **Idempotent:** `ON CONFLICT
-- (season_id, award_type) DO UPDATE
-- SET ...`. Re-running this migration
-- updates the existing rows to the
-- new values (useful if the user
-- wants to change which member holds
-- which award for testing).

-- Phoenix → Nate (redemption arc, admin-OK)

INSERT INTO public.current_awards (season_id, award_type, member_id)
VALUES (
    (SELECT id FROM public.seasons LIMIT 1),
    'phoenix',
    (SELECT id FROM public.members WHERE name = 'Nate' LIMIT 1)
)
ON CONFLICT (season_id, award_type) DO UPDATE
    SET member_id = EXCLUDED.member_id,
        awarded_at = now();

-- Whale → Nathan Maxwell (highest CC, admin-OK)

INSERT INTO public.current_awards (season_id, award_type, member_id)
VALUES (
    (SELECT id FROM public.seasons LIMIT 1),
    'whale',
    (SELECT id FROM public.members WHERE name = 'Nathan Maxwell' LIMIT 1)
)
ON CONFLICT (season_id, award_type) DO UPDATE
    SET member_id = EXCLUDED.member_id,
        awarded_at = now();

-- Drowning → third admin (most debt, admin-OK)

INSERT INTO public.current_awards (season_id, award_type, member_id)
VALUES (
    (SELECT id FROM public.seasons LIMIT 1),
    'drowning',
    (SELECT id FROM public.members
     WHERE is_admin = true
       AND name IS DISTINCT FROM 'Nate'
       AND name IS DISTINCT FROM 'Nathan Maxwell'
     LIMIT 1)
)
ON CONFLICT (season_id, award_type) DO UPDATE
    SET member_id = EXCLUDED.member_id,
        awarded_at = now();

-- Verification (run after applying):
--   SELECT ca.award_type, m.name AS recipient,
--          m.is_admin, ca.awarded_at
--   FROM public.current_awards ca
--   JOIN public.members m ON m.id = ca.member_id
--   ORDER BY ca.award_type;
--
-- Expected output:
--   award_type | recipient       | is_admin | awarded_at
--   -----------+------------------+----------+------------
--   drowning   | <third admin>    | t        | <timestamp>
--   phoenix    | Nate             | t        | <timestamp>
--   whale      | Nathan Maxwell   | t        | <timestamp>
--
-- The Veteran Award is INTENTIONALLY skipped:
-- the DB only has admin members; the
-- Veteran trigger (commit fe724f2 +
-- the parallel on current_awards)
-- would block any INSERT with
-- recipient = admin. The Standings
-- tab will show an empty Veteran slot
-- until a non-admin member joins the
-- Felt Faction via the invite flow.
