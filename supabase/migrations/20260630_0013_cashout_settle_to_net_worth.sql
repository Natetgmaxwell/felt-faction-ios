-- =============================================================================
-- Migration 0013: cashout physical → digital conversion (net_worth settle)
--
-- 2026-06-30 (per user framing): "the cashout action is turning value of
-- the physical chips into digital network so that members can use their
-- newly acquired capital at the next session."
--
-- Symptom that started this: iOS showed the vision-counted chip total in
-- the Cash Out modal, but members.net_worth never moved. The chip value
-- was counted correctly (via process-stack-vision) but never converted
-- into digital CC. The conversion step was missing from the codebase
-- entirely — see concepts/cashout-as-physical-to-digital-conversion.
--
-- This migration wires the conversion at the convergence point: a DB
-- trigger fires on stack_submissions UPDATE when status is terminal
-- (processed or overridden) and applies the net_worth delta. The trigger
-- is BOTH first-commit AND adjustment-aware — when an admin overrides
-- a vision-committed submission, the trigger writes a differential
-- transaction rather than a fresh full commit. This keeps the cashout
-- settlement contract in ONE place (the trigger) and prevents drift
-- between the two client code paths (vision's processed, admin's
-- overridden).
--
-- Why a trigger (not client-side or Edge Function):
--
--   1. **Convergence point**: BOTH the iOS member-accept path (vision
--      sets status='processed') AND the admin-override path
--      (admin-force-settle sets status='overridden' AND a new
--      calculated_value) end with a row UPDATE on stack_submissions.
--      A trigger captures both paths in one rule and handles the
--      differential between them.
--
--   2. **Idempotent by construction**: the trigger uses OLD.status
--      and OLD.net_worth_applied_at to decide what kind of work to
--      do. First commit → full credit. Admin override after commit →
--      reversal-and-recredit. Admin override before any commit (e.g.,
--      a disputed submission that never reached 'processed') →
--      first commit at the admin's value.
--
--   3. **No iOS code change**: the iOS poll → "settled" code path
--      already exists. The trigger does the writes behind the scenes.
--      admin-force-settle also doesn't need to change. This mirrors
--      the architectural choice in invoke_process_stack_vision
--      (migration 0012) — keep the iOS client thin; the convergence
--      point owns the rule.
--
--   4. **No RLS risk**: SECURITY DEFINER runs as the function owner,
--      bypassing RLS on members. (Same pattern as 0012.)
--
-- Trigger semantics — a small decision matrix:
--
--   OLD.status  NEW.status  OLD.calculated_value  OLD.nwa   NEW.calculated_value  Action
--   ──────────────────────────────────────────────────────────────────────────────────────
--   pending     processed   NULL                  NULL      V1                   First commit: members.net_worth += V1; transactions(+V1)
--   disputed    overridden  NULL                  NULL      V1                   First commit (admin's value)
--   processed   overridden  V_old                 set       V_new                Adjustment: transactions(-V_old), members.net_worth -= V_old; transactions(+V_new), members.net_worth += V_new
--   pending     pending     NULL                  NULL      NULL                  nothing
--   processed   processed   V_old                 set       V_old                nothing (idempotent re-update)
--
--   nwa = net_worth_applied_at
--
-- Why "before update" (not "after update"): so that the side-effect
-- rows in members + transactions commit in the SAME transaction as
-- the caller's update to stack_submissions. If anyone reads
-- stack_submissions inside the same transaction, they see the
-- post-trigger state. If anyone rollback'd the caller's update,
-- the side-effects rollback too. Atomicity is the entire point.
--
-- Idempotency: the trigger's action selection keys off OLD columns
-- (status, calculated_value, net_worth_applied_at), so re-running the
-- same UPDATE twice produces the same side-effects as running it
-- once. There's no "this row has been processed" double-count risk.

-- -----------------------------------------------------------------------------
-- 1. net_worth_applied_at column on stack_submissions (idempotency marker)
-- -----------------------------------------------------------------------------
ALTER TABLE public.stack_submissions
  ADD COLUMN IF NOT EXISTS net_worth_applied_at TIMESTAMPTZ;

-- -----------------------------------------------------------------------------
-- 2. Trigger function: convert counted chips into net_worth
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.apply_cashout_to_net_worth()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  -- Old-state flags (what was there before this UPDATE).
  v_old_terminal      boolean := OLD.status IN ('processed', 'overridden');
  v_old_already_applied boolean := OLD.net_worth_applied_at IS NOT NULL;

  -- New-state flags (what's there after this UPDATE).
  v_new_terminal      boolean := NEW.status IN ('processed', 'overridden');
  v_new_has_value     boolean := NEW.calculated_value IS NOT NULL;
  v_new_has_member    boolean := NEW.member_id IS NOT NULL;

  -- Value deltas (sign-aware, in CC).
  v_old_value         bigint := COALESCE(OLD.calculated_value, 0);
  v_new_value         bigint := COALESCE(NEW.calculated_value, 0);
  v_event_id          uuid   := NEW.event_id;

  -- Working flag.
  v_changed           boolean;
BEGIN
  -- CASE A: first commit. The OLD row wasn't terminal-yet-applied.
  -- This is the normal member-accept path (status: pending→processed)
  -- or the admin-overrides-disputed path (status: disputed→overridden
  -- where vision never wrote 'processed').
  IF v_new_terminal
     AND NOT v_old_terminal
     AND NOT v_old_already_applied
     AND v_new_has_value
     AND v_new_has_member
  THEN
    -- Apply the full value to members.net_worth.
    UPDATE public.members
       SET net_worth = COALESCE(net_worth, 0) + v_new_value
     WHERE id = NEW.member_id;

    -- Write the audit row in transactions (only when an event_id exists;
    -- the transactions table requires it as NOT NULL per the iOS payload).
    -- Solo cashouts commit the net_worth change but skip the audit row
    -- (event_id is NULL on solo stack_submissions).
    IF v_event_id IS NOT NULL THEN
      INSERT INTO public.transactions
        (member_id, amount, category, event_id, description)
      VALUES
        (NEW.member_id, v_new_value, 'cashout', v_event_id,
         'Cashout: ' || v_new_value || ' CC (stack ' || NEW.id || ')');
    END IF;

    NEW.net_worth_applied_at := now();
    RETURN NEW;
  END IF;

  -- CASE B: admin override on a previously-committed 'processed' row.
  -- We need to REVERSE the prior commit and apply the new value.
  -- This is the path: status was 'processed' (committed), admin
  -- force-settles, status moves to 'overridden' with a new value.
  IF v_new_terminal
     AND v_old_terminal
     AND v_old_already_applied
     AND v_new_has_value
     AND v_new_has_member
     AND (OLD.calculated_value IS DISTINCT FROM NEW.calculated_value
          OR OLD.status IS DISTINCT FROM NEW.status)
  THEN
    v_changed := (OLD.calculated_value IS DISTINCT FROM NEW.calculated_value);

    IF v_changed THEN
      -- Reverse the prior credit (the old audit row stays for history;
      -- we add a 'cashout_adjustment' reversal transaction so the
      -- ledger is auditable).
      UPDATE public.members
         SET net_worth = COALESCE(net_worth, 0) - v_old_value
       WHERE id = NEW.member_id;

      IF v_event_id IS NOT NULL THEN
        INSERT INTO public.transactions
          (member_id, amount, category, event_id, description)
        VALUES
          (NEW.member_id, -v_old_value, 'cashout_adjustment', v_event_id,
           'Cashout reversal: -' || v_old_value || ' CC (stack ' || NEW.id || ')');
      END IF;

      -- Apply the new credit.
      UPDATE public.members
         SET net_worth = COALESCE(net_worth, 0) + v_new_value
       WHERE id = NEW.member_id;

      IF v_event_id IS NOT NULL THEN
        INSERT INTO public.transactions
          (member_id, amount, category, event_id, description)
        VALUES
          (NEW.member_id, v_new_value, 'cashout', v_event_id,
           'Cashout adjusted: +' || v_new_value || ' CC (stack ' || NEW.id || ')');
      END IF;

      -- Bump the applied timestamp (the row re-applied at a different
      -- moment with a different value). This is informational.
      NEW.net_worth_applied_at := now();
      RETURN NEW;
    END IF;

    -- No value change, just a status flip. Do nothing net-worth-wise.
    -- The applied timestamp stays; the row is still considered "applied"
    -- at its original moment.
    RETURN NEW;
  END IF;

  -- CASE C: any other update (status reset, no-op write, etc).
  -- Pass through unchanged.
  RETURN NEW;
END;
$$;

-- -----------------------------------------------------------------------------
-- 3. Trigger binding: BEFORE UPDATE on stack_submissions
-- -----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS stack_submissions_settle_trigger ON public.stack_submissions;

CREATE TRIGGER stack_submissions_settle_trigger
  BEFORE UPDATE OF status, calculated_value ON public.stack_submissions
  FOR EACH ROW
  EXECUTE FUNCTION public.apply_cashout_to_net_worth();

-- -----------------------------------------------------------------------------
-- 4. Index for fast admin queries ("which rows haven't settled yet?")
-- -----------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS stack_submissions_net_worth_pending_idx
  ON public.stack_submissions (status, calculated_value)
  WHERE net_worth_applied_at IS NULL
    AND calculated_value IS NOT NULL;

-- =============================================================================
-- Smoke-test recipe (run AFTER applying, BEFORE deploying production
-- members through the cashout flow):
--
--   -- Setup: capture a member's starting net_worth.
--   SELECT id, net_worth FROM members WHERE id = '<test-member-uuid>';
--   -- Expect: e.g. net_worth = 200
--
--   -- Test 1: first-commit (vision path: pending → processed)
--   INSERT INTO stack_submissions (member_id, event_id, status)
--     VALUES ('<test-member-uuid>', '<test-event-uuid>', 'pending');
--   UPDATE stack_submissions SET status = 'processed', calculated_value = 350
--     WHERE member_id = '<test-member-uuid>'
--       AND status = 'pending'
--     RETURNING id, status, calculated_value, net_worth_applied_at;
--   -- Expect: net_worth_applied_at = now()
--   SELECT net_worth FROM members WHERE id = '<test-member-uuid>';
--   -- Expect: net_worth = 200 + 350 = 550
--   SELECT amount, category FROM transactions
--    WHERE member_id = '<test-member-uuid>'
--      AND category = 'cashout'
--    ORDER BY created_at DESC LIMIT 1;
--   -- Expect: amount = 350, category = 'cashout'
--
--   -- Test 2: admin override (status: processed → overridden, value: 350 → 200)
--   UPDATE stack_submissions SET status = 'overridden', calculated_value = 200
--     WHERE id = '<row-id-from-test-1>'
--     RETURNING net_worth_applied_at;
--   -- Expect: net_worth_applied_at bumped (the row's applied_at)
--   SELECT net_worth FROM members WHERE id = '<test-member-uuid>';
--   -- Expect: net_worth = 550 - 350 + 200 = 400
--   SELECT amount, category FROM transactions
--    WHERE member_id = '<test-member-uuid>'
--      AND category IN ('cashout', 'cashout_adjustment')
--    ORDER BY created_at DESC LIMIT 2;
--   -- Expect: most recent two rows: (-350, 'cashout_adjustment') and
--   -- (200, 'cashout')
--
--   -- Test 3: idempotency — re-running the same update does nothing.
--   UPDATE stack_submissions SET calculated_value = 200 WHERE id = '<row-id>';
--   -- No new transactions; net_worth unchanged.
--
--   -- Cleanup:
--   DELETE FROM stack_submissions WHERE id = '<row-id>';
--   UPDATE members SET net_worth = 200 WHERE id = '<test-member-uuid>';
--   DELETE FROM transactions WHERE member_id = '<test-member-uuid>'
--     AND category IN ('cashout', 'cashout_adjustment');
--
-- The first run commits 350 CC; the second run (admin lowering to 200)
-- adds a -350 reversal + 200 new credit; net_worth ends at 400.
-- Idempotency holds because CASE B requires the value OR status to
-- actually change (the second pass is a no-op because both match old).
-- =============================================================================
-- End of 20260630_0013_cashout_settle_to_net_worth.sql
-- =============================================================================
