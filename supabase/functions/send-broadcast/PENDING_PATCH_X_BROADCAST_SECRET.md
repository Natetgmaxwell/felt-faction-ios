// PENDING PATCH (not committed) — 2026-07-01
//
// Author: TARS
// For: Nathan (review + apply on top of your in-flight WIP)
//
// Context:
// The send-broadcast Edge Function currently has no auth — anyone
// with the function URL can POST and spam-push the entire member list.
// Migration 20260701_0016 creates a pg_net trigger on public.broadcasts
// that posts to this function with an X-Broadcast-Secret header read
// from vault.decrypted_secrets['broadcast_trigger_secret']. The
// matching server-side validation needs to land on this file too.
//
// Where to insert:
// In supabase/functions/send-broadcast/index.ts, the serve() handler
// starts at line 419. Insert this block AFTER the
//   if (req.method !== "POST") { ... }
// check and BEFORE the JSON body parse (so the auth gate doesn't run
// any DB work on unauthenticated requests).
//
// The block:
// ================================================================
// // Trigger-shared-secret check. Required when this function is invoked
// // from the public.broadcasts INSERT trigger (migration 20260701_0016).
// // The trigger reads vault.decrypted_secrets['broadcast_trigger_secret']
// // and sends it as X-Broadcast-Secret. Without this check, anyone with
// // the function URL can spam-push every member.
// //
// // Graceful degrade: if BROADCAST_TRIGGER_SECRET is not set as an edge
// // env var (e.g. local dev before the secret is provisioned), the
// // check is skipped. Once the secret IS set, all invocations must
// // match — including local dev invocations via `supabase functions
// // invoke`, which would need the header passed via --header.
// const broadcastTriggerSecret = Deno.env.get("BROADCAST_TRIGGER_SECRET");
// if (broadcastTriggerSecret) {
//   const provided = req.headers.get("X-Broadcast-Secret");
//   if (provided !== broadcastTriggerSecret) {
//     return new Response(
//       JSON.stringify({ error: "invalid X-Broadcast-Secret" }),
//       { status: 401, headers: { "Content-Type": "application/json" } }
//     );
//   }
// }
// ================================================================
//
// Matching client-side (the trigger migration already does this —
// included for reference, no action needed):
//   headers := jsonb_build_object(
//     'Content-Type', 'application/json',
//     'X-Broadcast-Secret', v_secret
//   ),
//
// Provisioning (one-time, you — credential-shaped, not mine):
//   1. Run in SQL editor or psql:
//        SELECT vault.create_secret(
//          encode(gen_random_bytes(32), 'hex'),
//          'broadcast_trigger_secret',
//          'shared secret between broadcasts_pg_net_trigger and send-broadcast Edge Function'
//        );
//   2. Run via supabase CLI:
//        supabase secrets set BROADCAST_TRIGGER_SECRET=<same-hex-value>
//      (the vault.create_secret path keeps it inside the DB; the env
//      var path makes it accessible to the Edge Function directly.
//      Both are fine — get_vault_secret will check vault first, then
//      fall through to the env var if the vault entry isn't found.)
//
// Why this is a separate patch instead of bundled with migration 0016:
// Your in-flight diff on send-broadcast/index.ts (+474 lines, the real
// APNs wiring) is mid-edit. Stomping on it with an unrequested auth
// patch would make your WIP unreviewable in isolation. Apply this
// small block on top of your diff when you're ready.
//
// Ponytail note: rung-1 (does this need to exist at all?) — yes, the
// migration creates an unauthenticated entry point into APNs. Rung-2
// (already in this codebase?) — process-stack-vision has the matching
// pattern (migration 20260628_0012 + X-Vision-Secret header check in
// the Edge Function). Same shape here. Rung-6 (can it be one line?) —
// the auth check itself is 7 lines; the rest is comments.