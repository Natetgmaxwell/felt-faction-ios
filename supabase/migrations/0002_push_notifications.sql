// =============================================================================
// Migration 0002 — Phase 1.6 push notification support
// =============================================================================
//
// Adds the device_tokens table for APNs registration storage.
// One row per (user_id, device_token) — supports multi-device
// (phone + watch + future companion apps). Used by the
// send-broadcast Edge Function to look up recipients.

CREATE TABLE IF NOT EXISTS public.device_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.members(id) ON DELETE CASCADE,
  device_token TEXT NOT NULL,
  platform TEXT NOT NULL DEFAULT 'ios',                   -- 'ios' | 'watchos' | 'macos' (future)
  app_version TEXT,                                       -- e.g., '1.0.0' for diagnostics
  is_active BOOLEAN NOT NULL DEFAULT TRUE,                -- set false on uninstall feedback
  last_seen_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),    -- updated on every push ack
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  UNIQUE(user_id, device_token)
);

CREATE INDEX IF NOT EXISTS idx_device_tokens_user
  ON public.device_tokens (user_id);

CREATE INDEX IF NOT EXISTS idx_device_tokens_active
  ON public.device_tokens (user_id) WHERE is_active = TRUE;

ALTER TABLE public.device_tokens ENABLE ROW LEVEL SECURITY;

-- Each user can manage their own device tokens.
DROP POLICY IF EXISTS "Users manage own device tokens" ON public.device_tokens;
CREATE POLICY "Users manage own device tokens" ON public.device_tokens
  FOR ALL USING (user_id = auth.uid());

-- =============================================================================
// End of 0002_push_notifications.sql
// =============================================================================
