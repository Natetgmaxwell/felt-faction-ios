// Supabase Edge Function: send-broadcast
//
// Triggered when a new row is inserted into the `broadcasts` table.
// Looks up all device_tokens for the recipients, then sends an APNs
// push notification for each one with the broadcast body.
//
// This function is the v1 stub — it logs the recipients and the
// payload. The actual APNs HTTP/2 push call is wired in Phase 1.6.1
// once the user configures APNs in the Supabase dashboard (Settings
// → API → Push Notifications).
//
// Deploy: supabase functions deploy send-broadcast
// Test:   supabase functions invoke send-broadcast --data '{"broadcast_id":"..."}'

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

interface BroadcastRow {
  id: string;
  event_id: string | null;
  type: string;
  template_key: string | null;
  scheduled_for: string;
  status: string;
  recipient_filter: Record<string, any> | null;
}

interface DeviceTokenRow {
  id: string;
  user_id: string;
  device_token: string;
  platform: string;
  is_active: boolean;
}

/**
 * Look up the recipients for a broadcast and send a push notification
 * to each. The recipient filter is a JSONB blob that can express:
 *   { "all": true }                       — every active member
 *   { "tier": "vip" }                    — only VIPs
 *   { "attending_event": "<event_id>" }   — only confirmed attendees
 *   { "user_ids": ["<id>", "<id>"] }      — explicit list
 */
async function resolveRecipients(filter: Record<string, any> | null): Promise<string[]> {
  if (!filter) {
    // No filter — send to every active member
    const { data, error } = await supabase
      .from("members")
      .select("id")
      .eq("membership_status", "active");
    if (error) throw error;
    return (data || []).map((m: { id: string }) => m.id);
  }

  if (filter.all === true) {
    const { data, error } = await supabase
      .from("members")
      .select("id")
      .eq("membership_status", "active");
    if (error) throw error;
    return (data || []).map((m: { id: string }) => m.id);
  }

  if (filter.tier) {
    const { data, error } = await supabase
      .from("members")
      .select("id")
      .eq("tier", filter.tier);
    if (error) throw error;
    return (data || []).map((m: { id: string }) => m.id);
  }

  if (filter.attending_event) {
    const { data, error } = await supabase
      .from("event_attendance")
      .select("member_id")
      .eq("event_id", filter.attending_event)
      .in("status", ["confirmed", "checked_in"]);
    if (error) throw error;
    return (data || []).map((r: { member_id: string }) => r.member_id);
  }

  if (Array.isArray(filter.user_ids)) {
    return filter.user_ids as string[];
  }

  return [];
}

serve(async (req: Request) => {
  // The function is invoked by a database trigger on the broadcasts
  // table. The trigger sends the broadcast's id in the request body.
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }

  const body = await req.json().catch(() => ({}));
  const broadcastId: string | undefined = body.record?.id ?? body.broadcast_id;

  if (!broadcastId) {
    return new Response(
      JSON.stringify({ error: "broadcast_id is required" }),
      { status: 400, headers: { "Content-Type": "application/json" } }
    );
  }

  // 1. Fetch the broadcast
  const { data: broadcast, error: broadcastErr } = await supabase
    .from("broadcasts")
    .select("*")
    .eq("id", broadcastId)
    .single();

  if (broadcastErr || !broadcast) {
    return new Response(
      JSON.stringify({ error: "broadcast not found", detail: broadcastErr?.message }),
      { status: 404, headers: { "Content-Type": "application/json" } }
    );
  }

  const b = broadcast as BroadcastRow;

  // 2. Resolve recipients
  const recipientIds = await resolveRecipients(b.recipient_filter);
  if (recipientIds.length === 0) {
    return new Response(
      JSON.stringify({ ok: true, sent: 0, message: "no recipients" }),
      { headers: { "Content-Type": "application/json" } }
    );
  }

  // 3. Look up active device tokens for the recipients
  const { data: tokens, error: tokensErr } = await supabase
    .from("device_tokens")
    .select("id, user_id, device_token, platform, is_active")
    .in("user_id", recipientIds)
    .eq("is_active", true)
    .eq("platform", "ios");

  if (tokensErr) {
    return new Response(
      JSON.stringify({ error: "tokens query failed", detail: tokensErr.message }),
      { status: 500, headers: { "Content-Type": "application/json" } }
    );
  }

  const deviceTokens = (tokens || []) as DeviceTokenRow[];

  // 4. Compose the push payload. The body uses Felty's voice;
  //    the actual template_key → message mapping is in the iOS
  //    app's FeltyTemplate. The server sends a generic Felty-voiced
  //    preview; the iOS app can re-render with full context.
  const payload = {
    aps: {
      alert: {
        title: b.type === "briefing" ? "The House calls." : "The House.",
        body: b.template_key
          ? `[${b.template_key}] ${b.type} for ${b.scheduled_for}`
          : `${b.type} — ${new Date(b.scheduled_for).toLocaleString()}`,
      },
      sound: "default",
      badge: 1,
    },
    type: b.type,
    broadcast_id: b.id,
    event_id: b.event_id,
  };

  // 5. Send the push to each device token. The v1 stub logs the
  //    payload; the full APNs HTTP/2 push call lands in 1.6.1
  //    once APNs is configured in the Supabase dashboard.
  const sent: Array<{ device_token: string; user_id: string; status: string }> = [];
  for (const device of deviceTokens) {
    // TODO (1.6.1): replace with real APNs push via the apn npm
    // package or a direct HTTP/2 call to api.push.apple.com
    console.log(
      `[send-broadcast] Would push to device ${device.device_token} (user ${device.user_id}):`,
      JSON.stringify(payload)
    );
    sent.push({
      device_token: device.device_token,
      user_id: device.user_id,
      status: "stubbed",
    });
  }

  return new Response(
    JSON.stringify({
      ok: true,
      recipients: recipientIds.length,
      sent: sent.length,
      stubbed: true,
      sent: sent,
    }),
    { headers: { "Content-Type": "application/json" } }
  );
});
