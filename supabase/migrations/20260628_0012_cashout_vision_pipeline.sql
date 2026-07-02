-- =============================================================================
-- Migration 0012: cashout vision pipeline (bucket + storage RLS + trigger)
--
-- 2026-06-28: Wires the end-to-end cashout chip-counting pipeline.
-- Symptom that started this: the iOS cashout flow failed with
-- "Bucket not found" because the `cashouts` storage bucket never
-- existed on the project.
--
-- Scope of this migration:
--   1. Create the private `cashouts` storage bucket (idempotent).
--   2. Storage RLS on storage.objects:
--        - INSERT: authenticated members may upload ONLY into their
--          own namespace  cashouts/<event-or-solo>/<auth.uid()>/...
--        - SELECT: admins only (members never read each other's
--          photos; the edge function reads via the service role,
--          which bypasses RLS).
--   3. Drop the stray NOT NULL on stack_submissions.telegram_file_id.
--      The iOS uploader (StackSubmissionService.swift) inserts rows
--      WITHOUT a telegram_file_id (that column is legacy, for the old
--      Telegram intake). With the NOT NULL still in place, the very
--      next thing the iOS app hits after the bucket exists is a
--      NOT NULL violation on insert. iOS uploads use image_url.
--   4. pg_net AFTER INSERT trigger that invokes the
--      `process-stack-vision` edge function (approach (a)).
--
-- NOTE on RLS that is NOT in this migration:
--   public.stack_submissions ALREADY has correct, deliberate RLS on
--   the live project (verified 2026-06-28):
--     - INSERT  WITH CHECK (member_id = auth.uid())
--     - SELECT  self (member_id = auth.uid())
--     - SELECT  admins (members.is_admin)
--     - UPDATE  admins
--     - ALL     service_role
--   We intentionally do NOT recreate those here.
--
-- NOTE on secrets (see section 4 for the full rationale):
--   The trigger authenticates to the edge function with a shared secret
--   stored in Supabase Vault ('vision_trigger_secret'); the function
--   compares it to the X-Vision-Secret header and is deployed
--   --no-verify-jwt. The MiniMax API key lives in Vault too
--   ('minimax_api_key'). Both are created out-of-band (footer), never
--   committed. We use Vault (not GUCs, not edge secrets) because this
--   project's API token can write the DB but cannot ALTER DATABASE SET
--   or call the secrets API.
--   See the build journal: build-sessions/20260628-cashout-vision-pipeline.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Private cashouts bucket (idempotent; also created via API on 2026-06-28)
-- -----------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('cashouts', 'cashouts', false, 10485760, ARRAY['image/jpeg'])
ON CONFLICT (id) DO UPDATE
  SET public = EXCLUDED.public,
      file_size_limit = EXCLUDED.file_size_limit,
      allowed_mime_types = EXCLUDED.allowed_mime_types;

-- -----------------------------------------------------------------------------
-- 2. Storage RLS on storage.objects for the cashouts bucket
--    Object key shape (from StackSubmissionService.swift):
--      cashouts/<eventId-or-"solo">/<memberId>/<timestamp>.jpg
--    storage.foldername(name) -> {cashouts, <event-or-solo>, <memberId>}
--    (Postgres arrays are 1-indexed: [1]=cashouts, [3]=member uuid.)
-- -----------------------------------------------------------------------------

-- INSERT: members may upload only into their own namespace.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Members can upload own cashout photos'
      AND schemaname = 'storage' AND tablename = 'objects'
  ) THEN
    CREATE POLICY "Members can upload own cashout photos"
    ON storage.objects
    FOR INSERT
    TO authenticated
    WITH CHECK (
      bucket_id = 'cashouts'
      AND (storage.foldername(name))[1] = 'cashouts'
      AND (storage.foldername(name))[3] = auth.uid()::text
    );
  END IF;
END
$$;

-- SELECT: admins only. Members never read each other's photos; the
-- edge function downloads via the service role (RLS bypassed).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE policyname = 'Admins can read cashout photos'
      AND schemaname = 'storage' AND tablename = 'objects'
  ) THEN
    CREATE POLICY "Admins can read cashout photos"
    ON storage.objects
    FOR SELECT
    TO authenticated
    USING (
      bucket_id = 'cashouts'
      AND EXISTS (
        SELECT 1 FROM public.members m
        WHERE m.id = auth.uid() AND m.is_admin = true
      )
    );
  END IF;
END
$$;

-- -----------------------------------------------------------------------------
-- 3. Drop the stray NOT NULL on telegram_file_id (iOS uploads have none)
-- -----------------------------------------------------------------------------
ALTER TABLE public.stack_submissions
  ALTER COLUMN telegram_file_id DROP NOT NULL;

-- 3b. Reconcile the status check constraint with the iOS Status enum.
--     Verified 2026-06-29: the live constraint allowed only
--       ('pending','processing','confirmed','flagged','rejected')
--     but the iOS StackSubmission.Status enum is
--       ('pending','processed','disputed','overridden').
--     Their only overlap was 'pending', so the vision function could not
--     write ANY non-pending status the iOS decoder also understands. We
--     widen the constraint to the UNION so both surfaces are satisfied;
--     the edge function writes 'processed' (success) / 'disputed' (error),
--     both of which the iOS enum decodes.
ALTER TABLE public.stack_submissions
  DROP CONSTRAINT IF EXISTS stack_submissions_status_check;
ALTER TABLE public.stack_submissions
  ADD CONSTRAINT stack_submissions_status_check
  CHECK (status = ANY (ARRAY[
    'pending','processing','confirmed','flagged','rejected',  -- legacy/admin
    'processed','disputed','overridden'                       -- iOS enum
  ]::text[]));

-- -----------------------------------------------------------------------------
-- 4. Config plumbing: secrets live in Supabase Vault (NOT in GUCs and NOT in
--    edge secrets). Rationale (verified 2026-06-28): the project's API token
--    can do DB writes but (a) ALTER DATABASE SET is permission-denied
--    ("42501: permission denied to set parameter") and (b) the Supabase
--    secrets API returns 403 for this token. Vault, however, is writable via
--    the SQL endpoint and decryptable only by privileged roles. So:
--      - vault secret 'vision_trigger_secret' : shared secret for the trigger
--      - vault secret 'minimax_api_key'       : the MiniMax API key
--    The values are created out-of-band (see footer) — never committed.
-- -----------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS pg_net;

-- Service-role-only reader for a Vault secret. The edge function calls this
-- (via supabase.rpc) to fetch MINIMAX_API_KEY / VISION_TRIGGER_SECRET when
-- they are not present as edge env vars. Locked to service_role so members
-- can never read secrets.
CREATE OR REPLACE FUNCTION public.get_vault_secret(p_name text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE v text;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  SELECT decrypted_secret INTO v FROM vault.decrypted_secrets WHERE name = p_name LIMIT 1;
  RETURN v;
END
$$;
REVOKE ALL ON FUNCTION public.get_vault_secret(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_vault_secret(text) TO service_role;

-- pg_net AFTER INSERT trigger -> process-stack-vision edge function.
-- Reads the shared secret from Vault (SECURITY DEFINER runs as the owner,
-- which can read vault.decrypted_secrets). Edge function URL is hardcoded
-- (it's just the project URL, not a secret). Degrades gracefully: if the
-- vault secret is missing, the trigger no-ops (insert still succeeds).
CREATE OR REPLACE FUNCTION public.invoke_process_stack_vision()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, vault
AS $$
DECLARE
  v_url    text := 'https://kbcolzryevzmlgtjthqq.supabase.co/functions/v1/process-stack-vision';
  v_secret text;
BEGIN
  SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'vision_trigger_secret' LIMIT 1;
  IF NEW.status = 'pending'
     AND NEW.image_url IS NOT NULL
     AND v_secret IS NOT NULL THEN
    -- 30s timeout: an M3 vision call runs ~6-10s, longer than pg_net's
    -- 5s default. The edge function completes and updates the row
    -- regardless of whether pg_net keeps waiting, but a generous timeout
    -- lets pg_net capture the response (net._http_response) for debugging.
    PERFORM net.http_post(
      url := v_url,
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'X-Vision-Secret', v_secret
      ),
      body := jsonb_build_object('record', to_jsonb(NEW)),
      timeout_milliseconds := 30000
    );
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS stack_submissions_vision_trigger ON public.stack_submissions;

CREATE TRIGGER stack_submissions_vision_trigger
  AFTER INSERT ON public.stack_submissions
  FOR EACH ROW
  EXECUTE FUNCTION public.invoke_process_stack_vision();

-- =============================================================================
-- Out-of-band config (run once via the SQL endpoint, NEVER committed):
--   SELECT vault.create_secret('<random-hex>', 'vision_trigger_secret', 'cashout vision trigger shared secret');
--   SELECT vault.create_secret('<minimax-api-key>', 'minimax_api_key', 'MiniMax vision API key');
-- (If an edge env var of the same name is set, it takes precedence over Vault.)
-- =============================================================================
-- End of 20260628_0012_cashout_vision_pipeline.sql
-- =============================================================================
