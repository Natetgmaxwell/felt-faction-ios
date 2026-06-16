-- 0001_init.sql
-- Phase 0 migration for the Felt Faction iOS v1 app.
--
-- **Critical context:** the existing Felt Faction database
-- (`kbcolzryevzmlgtjthqq`) is production-quality with 27 tables
-- implementing the Telegram-based Felty system, vision-based chip
-- counting via `stack_submissions`, broadcasts, recaps, the
-- directive/feedback floor, pvp_matches, and more. This migration
-- does NOT touch any of that.
--
-- This migration ONLY fills the actual gaps from the v1 plan:
--   1. `seasons` table — season-level tracking (3-month configurable)
--   2. `loans` table — the Bank's credit system (loans at zero with
--      interest; the Phoenix redemption arc)
--   3. `season_awards` table — Phoenix, Veteran, Whale, Drowning
--   4. `members.oauth_provider`, `members.oauth_subject` — OAuth
--      identity for the iOS app (Sign in with Apple / Google)
--   5. `members.current_working_hand` — the per-session working
--      hand (separate from the persistent `net_worth`)
--
-- Idempotent — safe to re-run.
--
-- Apply via the linked Supabase CLI:
--   supabase db query --linked -f supabase/migrations/0001_init.sql

-- =============================================================================
-- 1. Seasons
-- =============================================================================
--
-- The 3-month (configurable) unit of accountability. The existing
-- schema doesn't track seasons explicitly — every row in `events` and
-- `transactions` is timestamped but not bucketed by season. This
-- table provides the season structure the v1 plan requires for
-- net_worth / awards / bank parameters.

CREATE TABLE IF NOT EXISTS public.seasons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  number INT NOT NULL UNIQUE,                              -- 1, 2, 3, ...
  name TEXT,                                                -- "Season 1: The Inaugural"
  start_at TIMESTAMP WITH TIME ZONE NOT NULL,
  end_at TIMESTAMP WITH TIME ZONE NOT NULL,
  length_days INT NOT NULL,                                 -- configurable via admin settings
  starting_chip_allocation INT NOT NULL,                    -- X chips per member at season start
  status TEXT NOT NULL DEFAULT 'active',                   -- 'pending' | 'active' | 'closed'
  bank_interest_rate NUMERIC NOT NULL DEFAULT 0.15,         -- 15% default (steep, "real casino")
  no_show_tax INT NOT NULL DEFAULT 200,                     -- 200 CC default (per existing House Rule #3)
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_seasons_status_start
  ON public.seasons (status, start_at DESC);

-- =============================================================================
-- 2. Loans (the Bank)
-- =============================================================================
--
-- The Bank extends credit to members whose working hand hits zero.
-- The loan has a principal, an interest rate, and is repaid from
-- future winnings. Full repayment with interest = Phoenix badge.

CREATE TABLE IF NOT EXISTS public.loans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id UUID NOT NULL REFERENCES public.members(id) ON DELETE CASCADE,
  event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
  season_id UUID NOT NULL REFERENCES public.seasons(id) ON DELETE CASCADE,
  principal INT NOT NULL,                                   -- the amount loaned at zero
  interest_rate NUMERIC NOT NULL,                           -- the rate (e.g., 0.15)
  accrued_interest INT NOT NULL DEFAULT 0,                  -- running interest tally
  amount_repaid INT NOT NULL DEFAULT 0,                     -- amount paid back so far
  outstanding_balance INT GENERATED ALWAYS AS               -- principal + interest - repaid
    (principal + accrued_interest - amount_repaid) STORED,
  is_paid_off BOOLEAN NOT NULL DEFAULT FALSE,                -- true when outstanding_balance = 0
  taken_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),  -- when the loan was issued
  paid_off_at TIMESTAMP WITH TIME ZONE,                     -- when fully repaid (nullable)
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_loans_member_season
  ON public.loans (member_id, season_id);

CREATE INDEX IF NOT EXISTS idx_loans_event
  ON public.loans (event_id);

-- A member can have at most one open loan per event (prevents
-- marker-style marker stacking at zero). v1: hard constraint.
CREATE UNIQUE INDEX IF NOT EXISTS idx_loans_one_open_per_event
  ON public.loans (member_id, event_id)
  WHERE is_paid_off = FALSE;

-- =============================================================================
-- 3. Season Awards
-- =============================================================================
--
-- Phoenix, Veteran, Whale, Drowning — the four season-end awards
-- (per the v5 brainstorm). One row per (season, award_type).

CREATE TABLE IF NOT EXISTS public.season_awards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  season_id UUID NOT NULL REFERENCES public.seasons(id) ON DELETE CASCADE,
  member_id UUID NOT NULL REFERENCES public.members(id) ON DELETE CASCADE,
  award_type TEXT NOT NULL,                                 -- 'phoenix' | 'veteran' | 'whale' | 'drowning'
  value NUMERIC,                                            -- the metric (paid-back amount, attendance %)
  context JSONB,                                            -- additional award context (e.g., loan details for Phoenix)
  awarded_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  UNIQUE(season_id, award_type)                             -- one of each per season
);

CREATE INDEX IF NOT EXISTS idx_season_awards_season
  ON public.season_awards (season_id);

CREATE INDEX IF NOT EXISTS idx_season_awards_member
  ON public.season_awards (member_id);

-- =============================================================================
-- 4. OAuth identity on members
-- =============================================================================
--
-- The iOS app authenticates via Sign in with Apple / Google. The
-- existing `members.telegram_id` covers the Telegram-based Felty
-- auth (still useful — Felty continues to speak via Telegram for
-- members who haven't migrated to iOS). The new columns let the
-- same row be linked to an OAuth identity.

ALTER TABLE public.members
  ADD COLUMN IF NOT EXISTS oauth_provider TEXT,              -- 'apple' | 'google' | NULL
  ADD COLUMN IF NOT EXISTS oauth_subject TEXT,               -- stable OAuth subject ID
  ADD COLUMN IF NOT EXISTS current_working_hand INT NOT NULL DEFAULT 0;

-- A member can have at most one OAuth identity per provider.
-- v1: enforce at the iOS layer; add the DB constraint in v2.
CREATE UNIQUE INDEX IF NOT EXISTS idx_members_oauth_provider_subject
  ON public.members (oauth_provider, oauth_subject)
  WHERE oauth_provider IS NOT NULL;

-- =============================================================================
-- 5. RLS for the new tables
-- =============================================================================
--
-- v1 RLS is intentionally permissive — read for everyone, write
-- via service role (Edge Functions, admin scripts). Tighten in v2
-- as the iOS app's access patterns become clear.

ALTER TABLE public.seasons ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.season_awards ENABLE ROW LEVEL SECURITY;

-- Public read for all three (members can see seasons, their own
-- loans, the season-end awards).
DROP POLICY IF EXISTS "Public can read seasons" ON public.seasons;
CREATE POLICY "Public can read seasons" ON public.seasons
  FOR SELECT USING (true);

DROP POLICY IF EXISTS "Public can read loans" ON public.loans;
CREATE POLICY "Public can read loans" ON public.loans
  FOR SELECT USING (true);

DROP POLICY IF EXISTS "Public can read season_awards" ON public.season_awards;
CREATE POLICY "Public can read season_awards" ON public.season_awards
  FOR SELECT USING (true);

-- Writes: only the service role bypasses RLS. The iOS app's anon
-- key cannot insert/update these. Admin actions go through Edge
-- Functions or the admin iOS surface (which uses the service role
-- server-side, not from the device).

-- =============================================================================
-- End of 0001_init.sql
-- =============================================================================
