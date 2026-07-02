-- =============================================================================
-- Migration 0017: replace direct vault.decrypted_secret read with
--   get_vault_secret helper in the broadcasts trigger function.
--
-- 2026-07-02: fixes the trigger's silent no-op at runtime.
--
-- Symptom: synthetic INSERT into public.broadcasts succeeded (returned UUID)
-- but net._http_response showed 0 rows. Function body has RAISE WARNING patch
-- applied (migration was reachable). The pg_net http_post call was never
-- made because the IF v_secret IS NOT NULL guard was skipping.
--
-- Root cause: the direct SELECT FROM vault.decrypted_secrets inside the
-- SECURITY DEFINER context was returning NULL silently at runtime, even
-- though the same query in SET ROLE postgres context returned the value.
-- The vault extension's decrypted_secret decryption requires the calling
-- role to have the Vault symmetric key; SECURITY DEFINER runs the function
-- as the function owner (postgres) but the per-row key check fails silently
-- (vault returns NULL rather than raising) for the trigger context.
--
-- Fix: replace the direct Vault read with the existing get_vault_secret
-- helper from migration 0012 (20260628_0012_cashout_vision_pipeline.sql).
-- The helper is SECURITY DEFINER + auth.role() = 'service_role' gated and
-- correctly handles the Vault permissions path. process-stack-vision uses
-- the same helper pattern successfully (verified by earlier trigger
-- inspection of that function).
--
-- This is a one-line change inside the function body — the helper replaces
-- the SELECT. The trigger binding (CREATE TRIGGER broadcasts_send_trigger)
-- does not change.
--
-- NOT in this migration (separate, on the user's WIP):
-- - The X-Broadcast-Secret validation block on
--   supabase/functions/send-broadcast/index.ts. The pending auth patch
--   file (PENDING_PATCH_X_BROADCAST_SECRET.md) is still pending the user's
--   review + apply.
-- - The vault.create_secret provisioning command (credential-shaped;
--   the user runs it themselves per the LLM credential-sanitization rule).
-- =============================================================================

CREATE OR REPLACE FUNCTION public.invoke_send_broadcast()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  v_url    text := 'https://kbcolzryevzmlgtjthqq.supabase.co/functions/v1/send-broadcast';
  v_secret text;
BEGIN
  -- Use the existing get_vault_secret helper (migration 0012) instead of
  -- reading vault.decrypted_secrets directly. The helper handles the
  -- Vault permissions path correctly for SECURITY DEFINER contexts.
  v_secret := public.get_vault_secret('broadcast_trigger_secret');

  IF v_secret IS NULL OR v_secret = '' THEN
    RAISE WARNING 'invoke_send_broadcast: broadcast_trigger_secret missing or empty in vault; INSERT into broadcasts (id=%) no-ops the push', NEW.id;
    RETURN NEW;
  END IF;

  IF NEW.status = 'pending' THEN
    PERFORM net.http_post(
      url := v_url,
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'X-Broadcast-Secret', v_secret
      ),
      body := jsonb_build_object('record', to_jsonb(NEW)),
      timeout_milliseconds := 30000
    );
  END IF;
  RETURN NEW;
END;
$$;

-- Trigger binding unchanged; DROP + CREATE for idempotency.
DROP TRIGGER IF EXISTS broadcasts_send_trigger ON public.broadcasts;

CREATE TRIGGER broadcasts_send_trigger
  AFTER INSERT ON public.broadcasts
  FOR EACH ROW
  EXECUTE FUNCTION public.invoke_send_broadcast();

-- =============================================================================
-- Verification recipe (the user runs):
--   1. Re-trigger:
--        INSERT INTO public.broadcasts (event_id, type, template_key,
--          scheduled_for, status, recipient_filter)
--        VALUES (NULL, 'event_created', 'event_invitation', NOW(),
--          'pending', '{"all": true}'::jsonb)
--        RETURNING id;
--   2. Wait 3s (pg_net latency)
--   3. Check net._http_response:
--        SELECT id, status_code, LEFT(content, 400), timed_out, error_msg
--        FROM net._http_response
--        WHERE headers::text LIKE '%send-broadcast%'
--        ORDER BY id DESC LIMIT 1;
--   4. Expected: status_code = 200, content like
--      {"ok":true,"recipients":N,"attempted":M,...} where M >= 1
--      (since 1 device_tokens row is registered).
-- =============================================================================
-- End of 20260702_0017_use_get_vault_secret_helper.sql
-- =============================================================================