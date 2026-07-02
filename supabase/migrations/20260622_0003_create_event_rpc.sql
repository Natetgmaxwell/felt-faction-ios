-- 2026-06-22: Notification system — Slice 1 (DB schema)
--
-- User signal (2026-06-22):
-- "lets work on the notification
-- system, so when an admin create
-- a new event, the members get
-- notified and prompted to claim
-- there seat."
-- (per plans/felt-faction-notification-system)
--
-- User correction (2026-06-22):
-- "there is already a new session
-- modal to create a new event/
-- session. it lives on the
-- archieve page." — the existing
-- Archive-page modal is the
-- trigger surface; this slice
-- provides the DB primitives the
-- modal will call.
--
-- This migration is **Slice 1 of 5**
-- (foundation). Subsequent slices
-- wire the APNs call, device-token
-- registration, the modal → RPC
-- wiring, and push-receipt deep
-- links.
--
-- =============================================================================
-- Schema confirmed (2026-06-22, user ran the diagnostic)
-- =============================================================================
--
-- broadcasts columns:
--   id              uuid         NOT NULL  PK (gen_random_uuid)
--   event_id        uuid         YES      FK -> events.id (nullable)
--   type            text         NOT NULL ('event_created' | 'event_reminder' | ...)
--   template_key    text         YES      ('event_invitation' | ...)
--   scheduled_for   timestamptz  NOT NULL
--   sent_at         timestamptz  YES
--   status          text         NOT NULL ('pending' | 'sent' | 'failed')
--   recipient_filter jsonb       YES      -- already exists ✓
--   created_at      timestamptz  YES      DEFAULT NOW()
--   updated_at      timestamptz  YES      DEFAULT NOW()
--
-- events columns:
--   id               uuid         NOT NULL PK
--   date             timestamptz   NOT NULL
--   theme            text         YES
--   location         text         YES
--   status           text         YES
--   created_at       timestamptz  YES      DEFAULT NOW()
--   broadcast_status text         YES
--   last_broadcast_at timestamptz YES
--   current_phase    text         YES
--   phase_started_at timestamptz  YES
--   updated_at       timestamptz  YES
--
-- NOTABLE: broadcasts has **no created_by / member_id column**.
-- The recipient_filter JSONB is the recipient resolver. The
-- "who created the broadcast" attribution lives on the
-- event row (events has no created_by either — would need
-- an audit trail for v2).
--
-- =============================================================================
-- 1. create_event(...) RPC
-- =============================================================================
--
-- Atomic insert of `events` +
-- `broadcasts` so the
-- send-broadcast Edge Function
-- fires from the INSERT trigger
-- (per the existing
-- supabase/functions/send-broadcast
-- stub, which listens on the
-- broadcasts INSERT).
--
-- The RPC is callable from the
-- iOS admin Archive-page modal
-- (Slice 4). The modal currently
-- probably writes via two
-- separate INSERTs; this RPC
-- collapses them to one atomic
-- call.
--
-- Admin gating: the iOS app's
-- admin modal is UI-gated; this
-- is defense-in-depth at the DB.
-- `auth.uid()` is the JWT's
-- subject (the Apple ID subject
-- in members.oauth_subject).
-- We check that the caller is in
-- `members` and `is_admin = true`.

CREATE OR REPLACE FUNCTION public.create_event(
  -- Required: time + location
  p_starts_at       TIMESTAMP WITH TIME ZONE,
  p_location        TEXT,
  -- Optional: theme + cap + felty line
  p_theme           TEXT DEFAULT NULL,
  p_member_cap      INT DEFAULT 12,
  p_felty_line      TEXT DEFAULT
                      'Tonight at the House.',
  -- Recipients: which members
  -- get the push. Default =
  -- every active, non-admin
  -- member of the active season.
  p_recipient_filter JSONB DEFAULT
    '{"kind": "active_members", "is_admin": false}'::JSONB
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_event_id      UUID;
  v_broadcast_id  UUID;
  v_creator_id    UUID;
  v_is_admin      BOOLEAN;
BEGIN
  -- Resolve the calling member
  -- (the admin who tapped the
  -- modal CTA). SECURITY DEFINER
  -- runs as the function owner,
  -- but auth.uid() returns the
  -- JWT's subject.
  v_creator_id := auth.uid();

  IF v_creator_id IS NULL THEN
    RAISE EXCEPTION 'create_event: no authenticated user'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Verify the caller is an
  -- admin. Defense-in-depth at
  -- the DB; the iOS app's modal
  -- is UI-gated.
  SELECT is_admin
    INTO v_is_admin
    FROM public.members
   WHERE id = v_creator_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'create_event: caller % not found in members',
      v_creator_id
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_is_admin IS NOT TRUE THEN
    RAISE EXCEPTION 'create_event: caller % is not admin',
      v_creator_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- INSERT into events.
  -- Use the actual columns from
  -- the diagnostic:
  --   id (DEFAULT), date, theme,
  --   location, status, created_at,
  --   updated_at
  -- `member_cap` is NOT in the
  -- events table (per diagnostic).
  -- If the modal collects a cap,
  -- it's stored on the broadcast
  -- (the broadcast has a
  -- `template_key` for 'event_invitation'
  -- which can carry a cap in the
  -- body, or we add a cap column
  -- in a follow-up migration).
  INSERT INTO public.events (
    date,
    theme,
    location,
    status,
    broadcast_status
  ) VALUES (
    p_starts_at,
    p_theme,
    p_location,
    'planned',
    'pending'
  )
  RETURNING id INTO v_event_id;

  -- INSERT into broadcasts.
  -- The existing send-broadcast
  -- Edge Function (201 lines,
  -- stubbed APNs call) listens
  -- on this table's INSERT.
  INSERT INTO public.broadcasts (
    event_id,
    type,
    template_key,
    scheduled_for,
    status,
    recipient_filter
  ) VALUES (
    v_event_id,
    'event_created',
    'event_invitation',
    p_starts_at,
    'pending',
    p_recipient_filter
  )
  RETURNING id INTO v_broadcast_id;

  -- Bump events.last_broadcast_at
  -- so the existing "show latest
  -- broadcast time" UI works.
  UPDATE public.events
     SET last_broadcast_at = NOW(),
         updated_at = NOW()
   WHERE id = v_event_id;

  RETURN v_event_id;
END;
$$;

-- Service role + anon can call
-- (the iOS app uses the anon
-- key with the admin's JWT;
-- service role for server-side
-- Edge Functions).
GRANT EXECUTE ON FUNCTION
  public.create_event(
    TIMESTAMP WITH TIME ZONE,
    TEXT,
    TEXT,
    INT,
    TEXT,
    JSONB
  ) TO anon, authenticated, service_role;

-- =============================================================================
-- 2. recipient_filter column on broadcasts
-- =============================================================================
--
-- The diagnostic confirms the
-- column already exists. This
-- ALTER is a no-op (the
-- IF NOT EXISTS guard makes it
-- safe to re-run). Kept for
-- defensive documentation — if
-- the prod table is ever reset
-- without the column, this
-- migration restores it.

ALTER TABLE public.broadcasts
  ADD COLUMN IF NOT EXISTS
    recipient_filter JSONB;

-- =============================================================================
-- 3. Idempotent re-run safety
-- =============================================================================
--
-- The RPC uses CREATE OR REPLACE,
-- the ALTER uses ADD COLUMN IF
-- NOT EXISTS, and the GRANT is
-- re-runnable. The whole file
-- can be applied twice without
-- breaking.

-- =============================================================================
-- 4. NEW open question raised by the schema
-- =============================================================================
--
-- **events has NO `created_by`
-- column.** Neither does
-- broadcasts. The DB doesn't
-- track who created an event.
-- For v1 (this plan), the RPC's
-- admin gate is sufficient —
-- the JWT subject IS the admin
-- at the time of creation, and
-- the Edge Function's audit log
-- captures the broadcast create
-- event.
--
-- For v2 (audit trail), add:
--   ALTER TABLE events
--     ADD COLUMN created_by UUID
--     REFERENCES members(id);
--   ALTER TABLE broadcasts
--     ADD COLUMN created_by UUID
--     REFERENCES members(id);
--
-- Flagged as v0.1 follow-up;
-- not in this slice.

-- =============================================================================
-- 5. Open items after applying
-- =============================================================================
--
-- (i) Verify the function exists:
--     \df public.create_event
--
-- (ii) Verify the recipient_filter
--      column is on broadcasts:
--     \d public.broadcasts
--
-- (iii) Smoke-test the RPC as
--       the admin (replace the
--       UUID with the actual
--       admin member id from the
--       dashboard):
--     SELECT public.create_event(
--       now() + interval '7 days',
--       'Test Location',
--       'Test Theme',
--       12,
--       'Tonight at the House.',
--       '{"kind":"active_members","is_admin":false}'::JSONB
--     );
--
-- (iv) Confirm a row landed in
--      BOTH events and broadcasts:
--     SELECT * FROM public.events
--      ORDER BY created_at DESC
--      LIMIT 1;
--     SELECT * FROM public.broadcasts
--      ORDER BY created_at DESC
--      LIMIT 1;
--
-- (v) Confirm the iOS app's
--     admin can call the RPC
--     (admin JWT). Non-admin
--     members should get the
--     "not admin" error:
--     -- log in as a non-admin
--     -- member in the iOS app
--     -- call the RPC from the
--     -- admin modal (which they
--     -- shouldn't be able to
--     -- see; the UI gate should
--     -- prevent this)
--     SELECT public.create_event(
--       now() + interval '7 days',
--       'Test',
--       'Test',
--       12,
--       'Test',
--       '{}'::JSONB
--     );
--     -- expected: ERROR
--     -- 'create_event: caller X
--     --  is not admin'
--
-- (vi) Slice 1 → Slice 2 unlock:
--      once the RPC smoke-tests
--      pass, the next slice
--      wires the existing
--      send-broadcast Edge
--      Function to actually
--      call APNs (replace the
--      stubbed console.log).

-- =============================================================================
-- End of 20260622_0003_create_event_rpc.sql
-- =============================================================================
