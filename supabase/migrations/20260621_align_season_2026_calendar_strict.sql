-- 2026-06-21: align the existing season to the calendar-strict convention.
--
-- User decision (2026-06-21, "A. Calendar-strict"):
-- Set the existing season's start_at, end_at, and name
-- to the calendar boundaries per the user's naming
-- convention:
--
--   Annual = "YYYY" (e.g., "2026") — Jan 1 to Dec 31
--   Biannual (half-year) = "YYYY-H1" (Jan-Jun)
--                           or "YYYY-H2" (Jul-Dec)
--   Quarterly = "YYYY-Q1" (Jan-Mar), Q2 (Apr-Jun),
--               Q3 (Jul-Sep), Q4 (Oct-Dec)
--
-- Existing season has total_days = 365 → annual.
-- Convention says annual = "YYYY" for the calendar year.
-- For the existing season (id b1adb86b-...), the year
-- is 2026 (the start_at is currently 2026-12-31, which
-- is a bug — should be 2026-01-01 to align with the year
-- the name represents).
--
-- **The fix:**
--
--   name     = '2026'           (annual, calendar year)
--   start_at = '2026-01-01'     (Jan 1, calendar start)
--   end_at   = '2027-01-01'     (Jan 1 of next year, half-open)
--
-- **Why end_at = 2027-01-01 (not 2026-12-31)?**
--
-- Half-open interval [start_at, end_at) is the canonical
-- DB convention for date ranges — easier to compute
-- "still in this season?" with `now() >= start_at AND
-- now() < end_at`. The iOS view's
-- `Calendar.current.dateComponents([.day], from: start,
-- to: end)` counts full days; 2026-01-01 to 2027-01-01
-- is 365 days (correct for non-leap 2026).
--
-- **Idempotent:**
--   WHERE name IS NULL OR name != '2026' OR start_at
--   != '2026-01-01' OR end_at != '2027-01-01'
-- — re-running is a no-op once applied.
--
-- **Apply via Supabase SQL Editor**
-- (the agent's supabase CLI is wedged on
-- IPv6 / file-deadlock, per the prior
-- build-is-wedged pivot).
--
-- **After applying:**
-- 1. Clean rebuild + force-close + reopen the iOS app
-- 2. Open the Standings tab
-- 3. The "Days remaining" should now show 365
--    (the actual season length), not 558
--    (end_at - now when start_at is in the future)

UPDATE public.seasons
SET 
    name = '2026',
    start_at = '2026-01-01 00:00:00+00'::timestamptz,
    end_at = '2027-01-01 00:00:00+00'::timestamptz,
    updated_at = now()
WHERE id = 'b1adb86b-a45c-45d6-a02c-1d3ad1deb523'
  AND (
    name IS NULL
    OR name != '2026'
    OR start_at != '2026-01-01 00:00:00+00'::timestamptz
    OR end_at != '2027-01-01 00:00:00+00'::timestamptz
  );

-- Verification (run after applying):
--   SELECT id, name, status, start_at, end_at,
--          end_at - start_at AS total_days,
--          end_at - now() AS days_until_end
--   FROM public.seasons;
--
-- Expected:
--   id                                    | name  | status | start_at             | end_at               | total_days | days_until_end
--   --------------------------------------+-------+--------+----------------------+----------------------+------------+----------------
--   b1adb86b-a45c-45d6-a02c-1d3ad1deb523  | 2026  | active | 2026-01-01 00:00:00+00 | 2027-01-01 00:00:00+00 | 365 days    | <varies, ~365 from "now" mid-2026>
