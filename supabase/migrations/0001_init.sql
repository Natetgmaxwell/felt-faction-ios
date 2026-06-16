-- 0001_init.sql
-- Phase 0 migration for the Felt Faction iOS v1 app.
--
-- Creates the new tables, extends the existing tables, and sets
-- up RLS policies. Idempotent — safe to re-run.
--
-- Apply via the linked Supabase CLI:
--   supabase db query --linked -f supabase/migrations/0001_init.sql

-- =============================================================================
-- 1. New tables
-- =============================================================================

-- 1.1 invites — the personal access tokens that gate the iOS app
CREATE TABLE IF NOT EXISTS invites (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  key TEXT UNIQUE NOT NULL,
  member_name_placeholder TEXT,
  tier TEXT,                                   -- 'vip' | 'high_roller' | 'walk_in'
  is_used BOOLEAN DEFAULT FALSE,
  claimed_by_id UUID,
  expires_at TIMESTAMP,                        -- 7-day default at creation
  created_by_id UUID,                          -- the admin who generated it
  created_at TIMESTAMP DEFAULT NOW()
);

-- 1.2 seasons — the 3-month (configurable) unit of accountability
CREATE TABLE IF NOT EXISTS seasons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  number INT NOT NULL,
  start_at TIMESTAMP NOT NULL,
  end_at TIMESTAMP NOT NULL,
  length_days INT NOT NULL,                     -- customizable via admin settings
  starting_chip_allocation INT NOT NULL,        -- X chips per member at season start
  status TEXT DEFAULT 'active',                 -- 'pending' | 'active' | 'closed'
  bank_interest_rate DECIMAL DEFAULT 0.15,      -- 15% default (steep, "real casino")
  no_show_tax INT DEFAULT 200,                  -- 200 CC default (per existing House Rule #3)
  created_at TIMESTAMP DEFAULT NOW()
);

-- 1.3 loans — the bank's credit at zero with interest
CREATE TABLE IF NOT EXISTS loans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id UUID NOT NULL,
  session_id UUID NOT NULL,
  season_id UUID NOT NULL,
  principal INT NOT NULL,
  interest_rate DECIMAL NOT NULL,
  accrued_interest INT DEFAULT 0,
  amount_repaid INT DEFAULT 0,
  is_paid_off BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT NOW(),
  paid_off_at TIMESTAMP
);

-- 1.4 season_awards — Phoenix, Veteran, Whale, Drowning (per season)
CREATE TABLE IF NOT EXISTS season_awards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  season_id UUID NOT NULL,
  member_id UUID NOT NULL,
  award_type TEXT NOT NULL,                     -- 'phoenix' | 'veteran' | 'whale' | 'drowning'
  value NUMERIC,                                -- the metric (e.g., paid-back amount, attendance %)
  awarded_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(season_id, award_type)
);

-- 1.5 chip_sets — preset chip configs (denominations, colors, reference photos)
CREATE TABLE IF NOT EXISTS chip_sets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  denominations JSONB NOT NULL,                 -- [{"color": "white", "value": 1}, ...]
  reference_photos JSONB,                      -- {"white": "url", "red": "url", ...}
  created_by_id UUID,
  is_default BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT NOW()
);

-- =============================================================================
-- 2. Extend existing tables
-- =============================================================================

-- 2.1 members — add OAuth identity + working hand / net worth
ALTER TABLE members
  ADD COLUMN IF NOT EXISTS oauth_provider TEXT,                  -- 'apple' | 'google'
  ADD COLUMN IF NOT EXISTS oauth_subject TEXT,                   -- the OAuth subject (stable user ID)
  ADD COLUMN IF NOT EXISTS current_working_hand INT DEFAULT 0,   -- the active chip stack at the table
  ADD COLUMN IF NOT EXISTS current_net_worth INT DEFAULT 0,      -- the persistent season CC balance
  ADD COLUMN IF NOT EXISTS role TEXT DEFAULT 'member';           -- 'member' | 'admin'

-- 2.2 transactions — add category + game_type for unified chip economy
ALTER TABLE transactions
  ADD COLUMN IF NOT EXISTS category TEXT,        -- 'buy_in' | 'rebuy' | 'settlement' | 'loan_disbursement' | 'loan_repayment' | 'interest_debit' | 'no_show_tax'
  ADD COLUMN IF NOT EXISTS game_type TEXT;       -- 'poker' | 'blackjack' | 'roulette' | 'cah' | 'muffin_time' | etc.

-- 2.3 events — add season, chip set, lifecycle timestamps
ALTER TABLE events
  ADD COLUMN IF NOT EXISTS season_id UUID,
  ADD COLUMN IF NOT EXISTS chip_set_id UUID,
  ADD COLUMN IF NOT EXISTS started_at TIMESTAMP,
  ADD COLUMN IF NOT EXISTS ended_at TIMESTAMP,
  ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'planned';  -- 'planned' | 'active' | 'settling' | 'completed'

-- 2.4 event_attendance — add working hand, vision P&L, self-attest
ALTER TABLE event_attendance
  ADD COLUMN IF NOT EXISTS working_hand_start INT,
  ADD COLUMN IF NOT EXISTS working_hand_end INT,
  ADD COLUMN IF NOT EXISTS vision_pnl INT,
  ADD COLUMN IF NOT EXISTS self_attest_status TEXT DEFAULT 'pending',  -- 'pending' | 'confirmed' | 'disputed'
  ADD COLUMN IF NOT EXISTS admin_override_pnl INT,
  ADD COLUMN IF NOT EXISTS cashout_photo_url TEXT;          -- Supabase Storage URL of the chip photo (auto-deleted after session)

-- =============================================================================
-- 3. Row-Level Security
-- =============================================================================
--
-- v1 RLS is intentionally permissive — most things are publicly readable
-- for simplicity. We tighten in v2 as the iOS app's actual access patterns
-- become clear. The invites policy is the security-critical one.

-- 3.1 Enable RLS on the new tables
ALTER TABLE invites ENABLE ROW LEVEL SECURITY;
ALTER TABLE seasons ENABLE ROW LEVEL SECURITY;
ALTER TABLE loans ENABLE ROW LEVEL SECURITY;
ALTER TABLE season_awards ENABLE ROW LEVEL SECURITY;
ALTER TABLE chip_sets ENABLE ROW LEVEL SECURITY;

-- 3.2 invites — public can read unused + unexpired tokens (for the
-- "validate invitation" flow in the iOS app). Used or expired rows
-- are hidden. Writes only via the service role (iOS admin uses the
-- service role server-side, not from the device).
DROP POLICY IF EXISTS "Public can validate unused invites" ON invites;
CREATE POLICY "Public can validate unused invites" ON invites
  FOR SELECT USING (
    is_used = false
    AND (expires_at IS NULL OR expires_at > NOW())
  );

-- 3.3 seasons — public can read active + closed seasons
DROP POLICY IF EXISTS "Public can read seasons" ON seasons;
CREATE POLICY "Public can read seasons" ON seasons
  FOR SELECT USING (status IN ('active', 'closed'));

-- 3.4 loans — public read for v1 (will tighten in v2 to member-only)
DROP POLICY IF EXISTS "Public can read loans" ON loans;
CREATE POLICY "Public can read loans" ON loans
  FOR SELECT USING (true);

-- 3.5 season_awards — public read
DROP POLICY IF EXISTS "Public can read season_awards" ON season_awards;
CREATE POLICY "Public can read season_awards" ON season_awards
  FOR SELECT USING (true);

-- 3.6 chip_sets — public read
DROP POLICY IF EXISTS "Public can read chip_sets" ON chip_sets;
CREATE POLICY "Public can read chip_sets" ON chip_sets
  FOR SELECT USING (true);

-- =============================================================================
-- 4. Indexes for the v1 hot paths
-- =============================================================================

-- Hot read: validate invitation by key
CREATE INDEX IF NOT EXISTS idx_invites_key_active
  ON invites (key) WHERE is_used = false;

-- Hot read: list active seasons
CREATE INDEX IF NOT EXISTS idx_seasons_status_start
  ON seasons (status, start_at DESC);

-- Hot read: member's loans in the active season
CREATE INDEX IF NOT EXISTS idx_loans_member_season
  ON loans (member_id, season_id);

-- Hot read: event_attendance for the active session
CREATE INDEX IF NOT EXISTS idx_event_attendance_session
  ON event_attendance (session_id);

-- Hot read: season_awards by season
CREATE INDEX IF NOT EXISTS idx_season_awards_season
  ON season_awards (season_id);

-- =============================================================================
-- 5. Storage bucket for cashout photos (auto-deleted after session)
-- =============================================================================
--
-- Created via the SQL API. RLS on storage.objects is configured
-- alongside the table policies in v2. For v1, photos are uploaded
-- to the public 'cashouts' bucket and a Supabase Edge Function
-- deletes them after the session finalizes.
INSERT INTO storage.buckets (id, name, public)
  VALUES ('cashouts', 'cashouts', false)
  ON CONFLICT (id) DO NOTHING;

-- =============================================================================
-- End of 0001_init.sql
-- =============================================================================
