-- 2026-06-19: extend event_attendance_status_check
-- to include all statuses the iOS code writes.
--
-- BEFORE: only ['pending', 'confirmed', 'declined', 'no_show', 'attended']
--   - 'withdrawn' (admin "Just remove" via adminCancelRSVP) was REJECTED
--   - 'waitlist' (Join the Waitlist CTA in BriefingView) was REJECTED
--   - 'checked_in' / 'invited' would also be rejected if written
--
-- AFTER: full list matches the iOS EventAttendance.Status enum
--   + any future status the iOS code might add.
--
-- Bug history: the prior turn's "Just remove" button
-- (admin cancel-claim with isNoShowRemoval=false) wrote
-- status='withdrawn', which violated the prior CHECK
-- constraint. The PostgREST UPDATE silently failed
-- (caught by the dialog's `try?` block), the chair
-- stayed filled, and the user reported "Just remove
-- doesn't work." Same latent bug for "Join the Waitlist"
-- (writes status='waitlist') — would fail once the cap
-- is full enough to trigger it.
--
-- The migration drops the old constraint and adds a new
-- one with all 9 statuses the iOS code reads/writes.
ALTER TABLE public.event_attendance DROP CONSTRAINT event_attendance_status_check;
ALTER TABLE public.event_attendance ADD CONSTRAINT event_attendance_status_check
    CHECK ((status = ANY (ARRAY[
        'pending'::text,         -- invite sent, awaiting RSVP
        'confirmed'::text,       -- RSVP confirmed
        'checked_in'::text,     -- checked in at session
        'no_show'::text,          -- admin "Apply no-show tax" removal
        'withdrawn'::text,        -- admin "Just remove" (no tax)
        'declined'::text,        -- user declined the invite
        'attended'::text,         -- session completed, user was there
        'invited'::text,          -- reserved (iOS enum case, not currently written)
        'waitlist'::text           -- waitlist (cap full)
    ])));
