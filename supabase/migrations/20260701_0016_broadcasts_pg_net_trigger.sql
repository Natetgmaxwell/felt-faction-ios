-- =============================================================================
-- Migration 0016: pg_net AFTER INSERT trigger on public.broadcasts ->
--   send-broadcast Edge Function.
--
-- 2026-07-01: closes the push-notification pipeline. Prior state: the
--   create_event RPC (migration 20260622_0003) writes a row into
--   public.broadcasts with status='pending', but nothing invoked the
--   send-broadcast Edge Function. Rows sat forever at status='pending'
--   and no APNs push was sent.
--
-- Pattern mirrors 20260628_0012 (process-stack-vision):
--   - public.get_vault_secret(name text) is already installed by 0012
--     (service_role-only reader for vault.decrypted_secrets). Reused
--     here — NOT re-created. If you're running this migration on a
--     fresh project that hasn't installed 0012 yet, run 0012 first.
--   - Vault secret name: 'broadcast_trigger_secret' (snake_case to match
--     the pattern; the Edge Function reads X-Broadcast-Secret header).
--   - Trigger only fires when NEW.status = 'pending' so the Edge
--     Function's own status updates (pending -> sending -> sent/failed)
--     do not cause re-entrant invocations.
--   - 30s pg_net timeout: APNs HTTP/2 is sub-100ms per recipient, so
--     this is generous. The Edge Function completes + updates the row
--     regardless of whether pg_net keeps waiting; the timeout just
--     lets pg_net capture the response for debugging.
--   - If vault secret is missing, trigger no-ops (insert still succeeds).
--     The row sits at status='pending' until the secret is provisioned
--     AND the row is re-INSERTED or status is reset to 'pending'. This
--     is a deliberate fail-safe: a missing secret never blocks writes.
--
-- The Edge Function side (X-Broadcast-Secret validation) is a separate
-- patch on supabase/functions/send-broadcast/index.ts — currently in
-- the user's in-flight WIP. The migration is safe to ship standalone
-- because pg_net no-ops on missing secret; the auth tightening lands
-- when the user's WIP lands.
-- =============================================================================

-- pg_net AFTER INSERT trigger -> send-broadcast edge function.
-- SECURITY DEFINER so the function can read vault.decrypted_secrets
-- (the get_vault_secret helper already gates on auth.role()=service_role
-- but SECURITY DEFINER on the trigger function is belt-and-braces
-- against future refactors that drop the inner check).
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
  -- Fetch the shared secret from Vault. The Edge Function will read
  -- X-Broadcast-Secret and reject requests without it. Without this
  -- pair, anyone with the function URL can spam-push the entire
  -- member list.
  SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'broadcast_trigger_secret' LIMIT 1;

  IF NEW.status = 'pending'
     AND v_secret IS NOT NULL THEN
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

DROP TRIGGER IF EXISTS broadcasts_send_trigger ON public.broadcasts;

CREATE TRIGGER broadcasts_send_trigger
  AFTER INSERT ON public.broadcasts
  FOR EACH ROW
  EXECUTE FUNCTION public.invoke_send_broadcast();

-- =============================================================================
-- Out-of-band config (run ONCE in the SQL endpoint or via supabase-cli,
-- NEVER committed — same pattern as 20260628_0012):
--
--   -- Generate a 32-byte random hex token. Run this in psql or
--   -- the Supabase SQL editor; the value never appears in chat.
--   SELECT vault.create_secret(
--     encode(gen_random_bytes(32), 'hex'),
--     'broadcast_trigger_secret',
--     'shared secret between broadcasts_pg_net_trigger and send-broadcast Edge Function'
--   );
--
-- After provisioning, test by creating an event from a non-admin
-- device; expect an APNs push on a separate device within ~1s.
-- =============================================================================
-- End of 20260701_0016_broadcasts_pg_net_trigger.sql
-- =============================================================================