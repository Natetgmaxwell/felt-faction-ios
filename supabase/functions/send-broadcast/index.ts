import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { encode as encodeBase64 } from "https://deno.land/std@0.224.0/encoding/base64.ts";

// =============================================================================
// Supabase Edge Function: send-broadcast
// =============================================================================
//
// Triggered when a new row is inserted into the `broadcasts` table.
// Looks up all device_tokens for the recipients, then sends an APNs
// push notification for each one with the broadcast body.
//
// 2026-06-22 (Slice 2 — Notification system):
// Wired the real APNs HTTP/2 call. The function:
//   1. Fetches the broadcast row
//   2. Resolves recipients via the JSONB recipient_filter
//   3. Looks up active iOS device_tokens for the recipients
//   4. For each device_token, opens an HTTP/2 connection to
//      api.push.apple.com and POSTs the APNs payload
//   5. Updates the broadcast's `sent_at` + `status` based on the
//      aggregate result
//   6. Marks BadDeviceToken responses as `is_active = false`
//      (uninstall feedback)
//
// Required Supabase secrets (set via Settings → Edge Functions → Secrets):
//   APNS_KEY_ID      — the 10-char key ID from the Apple Developer
//                       portal (Certificates, Identifiers & Profiles → Keys)
//   APNS_TEAM_ID     — the 10-char team ID from the Apple Developer
//                       account page
//   APNS_BUNDLE_ID   — the iOS app's bundle ID (e.g. "com.feltfaction.app")
//   APNS_KEY_P8      — the contents of the .p8 auth key file
//                       (PEM-style text, multiple lines)
//
// Optional:
//   APNS_ENVIRONMENT — "production" (default) or "sandbox"
//                       (sandbox = the Debug build's push)
//
// Deploy: supabase functions deploy send-broadcast
// Test:
//   supabase functions invoke send-broadcast \
//     --data '{"broadcast_id":"<uuid>"}'
//
// =============================================================================

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const APNS_KEY_ID = Deno.env.get("APNS_KEY_ID")!;
const APNS_TEAM_ID = Deno.env.get("APNS_TEAM_ID")!;
const APNS_BUNDLE_ID = Deno.env.get("APNS_BUNDLE_ID")!;
const APNS_KEY_P8 = Deno.env.get("APNS_KEY_P8")!;
const APNS_ENVIRONMENT = Deno.env.get("APNS_ENVIRONMENT") ?? "production";

const APNS_HOST = APNS_ENVIRONMENT === "sandbox"
  ? "api.sandbox.push.apple.com"
  : "api.push.apple.com";

const APNS_PORT = 443;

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

interface PushResult {
  device_token: string;
  user_id: string;
  status: "sent" | "bad_token" | "error";
  apns_id?: string;
  reason?: string;
}

/**
 * Look up the recipients for a broadcast. The recipient_filter
 * JSONB can express:
 *   { "all": true }                       — every active member
 *   { "tier": "vip" }                    — only VIPs
 *   { "attending_event": "<event_id>" }   — only confirmed attendees
 *   { "user_ids": ["<id>", "<id>"] }      — explicit list
 *   { "is_admin": false }                 — non-admins only (the
 *                                            v1 default; admins are
 *                                            running the table, not
 *                                            claiming seats)
 *
 * 2026-06-22: added `is_admin` filter (the v1 default case
 * from create_event RPC).
 */
async function resolveRecipients(
  filter: Record<string, any> | null
): Promise<string[]> {
  if (!filter || filter.all === true) {
    // No filter or `all: true` — send to every active member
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
    return (data || []).map(
      (r: { member_id: string }) => r.member_id
    );
  }

  if (Array.isArray(filter.user_ids)) {
    return filter.user_ids as string[];
  }

  // 2026-06-22 (Slice 2): new shape from create_event RPC
  if (filter.kind === "active_members" && filter.is_admin === false) {
    // Every active non-admin member (the v1 default)
    const { data, error } = await supabase
      .from("members")
      .select("id")
      .eq("membership_status", "active")
      .neq("is_admin", true);
    if (error) throw error;
    return (data || []).map((m: { id: string }) => m.id);
  }

  return [];
}

// =============================================================================
// APNs JWT signing
// =============================================================================
//
// APNs requires a per-request JWT signed with the .p8 key (ES256).
// The JWT is cached for ~50 minutes (APNs tokens are valid for
// 60min, refresh at 50min to avoid race).
//
// We sign with the Deno Web Crypto API. The .p8 key is the
// contents of the APNs auth key file (PEM-formatted EC private
// key). We import it as a CryptoKey for signing.

let apnsJwtCache: { token: string; expiresAt: number } | null = null;

async function getApnsJwt(): Promise<string> {
  // Reuse the cached token if it's still fresh
  if (apnsJwtCache && apnsJwtCache.expiresAt > Date.now()) {
    return apnsJwtCache.token;
  }

  // Strip PEM headers/footers + newlines to get the base64 body
  const pemBody = APNS_KEY_P8
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s+/g, "");

  // Decode the base64 body to a DER buffer, then import as PKCS8
  const derBytes = Uint8Array.from(
    atob(pemBody),
    (c) => c.charCodeAt(0)
  );

  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    derBytes,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"]
  );

  // APNs JWT header
  const header = { alg: "ES256", kid: APNS_KEY_ID };
  // APNs JWT payload (iss = team ID, iat = now)
  const payload = { iss: APNS_TEAM_ID, iat: Math.floor(Date.now() / 1000) };

  const encodeJwtPart = (obj: object) =>
    encodeBase64(
      new TextEncoder().encode(JSON.stringify(obj))
    )
      .replace(/=+$/, "")
      .replace(/\+/g, "-")
      .replace(/\//g, "_");

  const signingInput =
    `${encodeJwtPart(header)}.${encodeJwtPart(payload)}`;

  // Sign with ECDSA-SHA256 (ES256)
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    cryptoKey,
    new TextEncoder().encode(signingInput)
  );

  // The signature from subtle.sign() is IEEE P1363 format
  // (r || s, 64 bytes for P-256). APNs requires DER (ASN.1)
  // — convert.
  const signatureBase64Url = encodeBase64(
    p1363ToDer(new Uint8Array(signature))
  )
    .replace(/=+$/, "")
    .replace(/\+/g, "-")
    .replace(/\//g, "_");

  const token = `${signingInput}.${signatureBase64Url}`;

  // Cache for 50 minutes (APNs tokens expire at 60min)
  apnsJwtCache = {
    token,
    expiresAt: Date.now() + 50 * 60 * 1000,
  };

  return token;
}

/**
 * Convert an ECDSA signature from IEEE P1363 format (r || s, 64 bytes
 * for P-256) to DER format (ASN.1 SEQUENCE of two INTEGERs). APNs
 * requires DER; Web Crypto's subtle.sign() returns P1363.
 */
function p1363ToDer(p1363: Uint8Array): Uint8Array {
  // p1363 is exactly 64 bytes for P-256: first 32 are r, last 32 are s
  if (p1363.length !== 64) {
    throw new Error(
      `p1363ToDer: expected 64 bytes, got ${p1363.length}`
    );
  }

  const r = p1363.slice(0, 32);
  const s = p1363.slice(32, 64);

  // Encode r and s as ASN.1 INTEGERs (with leading 0x00 if high bit
  // is set, to indicate positive number)
  const encodeInt = (n: Uint8Array): Uint8Array => {
    // Strip leading zeros
    let i = 0;
    while (i < n.length - 1 && n[i] === 0) i++;
    let trimmed = n.slice(i);
    if (trimmed[0] & 0x80) {
      const padded = new Uint8Array(trimmed.length + 1);
      padded[0] = 0;
      padded.set(trimmed, 1);
      trimmed = padded;
    }
    return new Uint8Array([0x02, trimmed.length, ...trimmed]);
  };

  const rDer = encodeInt(r);
  const sDer = encodeInt(s);

  // SEQUENCE { rDer, sDer }
  const seqBody = new Uint8Array(rDer.length + sDer.length);
  seqBody.set(rDer, 0);
  seqBody.set(sDer, rDer.length);

  const seq = new Uint8Array(2 + seqBody.length);
  seq[0] = 0x30;
  seq[1] = seqBody.length;
  seq.set(seqBody, 2);

  return seq;
}

// =============================================================================
// APNs HTTP/2 push
// =============================================================================
//
// Native Deno has HTTP/2 support. We open a connection per batch
// (reuse is left for v2 — most broadcasts hit a small set of
// devices and a single connection is fast enough for v1).
//
// Apple's APNs HTTP/2 spec:
//   POST https://api.push.apple.com/3/device/{device-token}
//   Headers:
//     :method = POST
//     :path = /3/device/{device-token}
//     authorization = bearer {jwt}
//     apns-topic = {bundle-id}
//     apns-push-type = alert | background | voip | etc.
//     apns-priority = 10 (immediate) | 5 (power-considerate)
//     apns-expiration = unix-seconds (when to give up)
//   Body: JSON payload { aps: {...}, ... }
//
// Response:
//   200: success
//   400: bad request (payload malformed)
//   403: invalid auth (JWT/key wrong)
//   410: BadDeviceToken (uninstalled app) — mark is_active = false
//   429: too many requests — back off
//   5xx: server error — retry

interface ApnsSendResult {
  status: "sent" | "bad_token" | "error";
  apns_id?: string;
  reason?: string;
  http_status?: number;
}

async function sendApnsPush(
  deviceToken: string,
  payload: Record<string, any>
): Promise<ApnsSendResult> {
  const jwt = await getApnsJwt();

  const url = `https://${APNS_HOST}:${APNS_PORT}/3/device/${deviceToken}`;

  // The HTTP/2 connection. Deno uses the standard fetch with
  // http2 only for known-compatible endpoints. APNs supports
  // HTTP/2 with TLS, which is the default for fetch() on
  // HTTPS endpoints.
  const apnsId = crypto.randomUUID();
  const expiration = Math.floor(Date.now() / 1000) + 24 * 60 * 60;
  // ^ 24h: APNs will give up after this if delivery is impossible

  const headers: Record<string, string> = {
    "authorization": `bearer ${jwt}`,
    "apns-topic": APNS_BUNDLE_ID,
    "apns-push-type": "alert",
    "apns-priority": "10",
    "apns-expiration": expiration.toString(),
    "apns-id": apnsId,
    "content-type": "application/json",
  };

  const response = await fetch(url, {
    method: "POST",
    headers,
    body: JSON.stringify(payload),
  });

  if (response.status === 200) {
    return {
      status: "sent",
      apns_id: response.headers.get("apns-id") ?? apnsId,
    };
  }

  if (response.status === 410) {
    // BadDeviceToken — the user uninstalled. Mark inactive.
    return {
      status: "bad_token",
      reason: "BadDeviceToken (app uninstalled)",
      http_status: 410,
    };
  }

  // Other errors: read the body for the reason
  const body = await response.text().catch(() => "");
  return {
    status: "error",
    reason: `APNs ${response.status}: ${body || response.statusText}`,
    http_status: response.status,
  };
}

// =============================================================================
// Recipient filter — Felty voice
// =============================================================================
//
// 2026-06-22 (Slice 2): the push body's "title" + "body" comes
// from the iOS app's FeltyTemplate (per the v5 spec). The
// server sends a generic Felty-voiced preview; the iOS app
// re-renders the template with full context. The server-side
// preview is what shows on the Lock Screen when the user has
// the app closed.

function composeApnsPayload(b: BroadcastRow): Record<string, any> {
  // Generic Felty-voiced title. The iOS app can override this
  // by looking up the template_key in its local FeltyTemplate
  // (Felt Faction's voice system per v5 spec).
  const title = "The House calls.";
  const body = b.event_id
    ? `New event — claim your seat.`
    : `${b.type} — ${new Date(b.scheduled_for).toLocaleString()}`;

  return {
    aps: {
      alert: { title, body },
      sound: "default",
      badge: 1,
      "mutable-content": 1,
    },
    // Custom keys for the iOS app to read on receipt
    type: b.type,
    broadcast_id: b.id,
    event_id: b.event_id,
    template_key: b.template_key,
  };
}

// =============================================================================
// Serve
// =============================================================================

serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }

  // ponytail: X-Broadcast-Secret auth gate (paired with migration
  // 20260701_0016 + 20260702_0017). The pg_net trigger on
  // public.broadcasts reads vault.decrypted_secrets['broadcast_trigger_secret']
  // and sends it as X-Broadcast-Secret. Without this check, anyone
  // with the function URL can spam-push the entire member list.
  // Graceful degrade: if BROADCAST_TRIGGER_SECRET is not set as an
  // edge env var, the check is skipped. Once set, all invocations
  // must match (including `supabase functions invoke` --header).
  const broadcastTriggerSecret = Deno.env.get("BROADCAST_TRIGGER_SECRET");
  if (broadcastTriggerSecret) {
    const provided = req.headers.get("X-Broadcast-Secret");
    if (provided !== broadcastTriggerSecret) {
      return new Response(
        JSON.stringify({ error: "invalid X-Broadcast-Secret" }),
        { status: 401, headers: { "Content-Type": "application/json" } }
      );
    }
  }

  const body = await req.json().catch(() => ({}));
  const broadcastId: string | undefined =
    body.record?.id ?? body.broadcast_id;

  if (!broadcastId) {
    return new Response(
      JSON.stringify({ error: "broadcast_id is required" }),
      {
        status: 400,
        headers: { "Content-Type": "application/json" },
      }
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
      JSON.stringify({
        error: "broadcast not found",
        detail: broadcastErr?.message,
      }),
      {
        status: 404,
        headers: { "Content-Type": "application/json" },
      }
    );
  }

  const b = broadcast as BroadcastRow;

  // 2. Resolve recipients
  let recipientIds: string[];
  try {
    recipientIds = await resolveRecipients(b.recipient_filter);
  } catch (err) {
    return new Response(
      JSON.stringify({
        error: "resolveRecipients failed",
        detail: (err as Error).message,
      }),
      {
        status: 500,
        headers: { "Content-Type": "application/json" },
      }
    );
  }

  if (recipientIds.length === 0) {
    // Update broadcast.status to "sent" with 0 sent — the
    // broadcast is complete (no recipients is a valid outcome,
    // e.g., no device_tokens registered yet)
    await supabase
      .from("broadcasts")
      .update({
        status: "sent",
        sent_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      })
      .eq("id", broadcastId);

    return new Response(
      JSON.stringify({
        ok: true,
        sent: 0,
        message: "no recipients",
      }),
      {
        headers: { "Content-Type": "application/json" },
      }
    );
  }

  // 3. Look up active iOS device tokens for the recipients
  const { data: tokens, error: tokensErr } = await supabase
    .from("device_tokens")
    .select("id, user_id, device_token, platform, is_active")
    .in("user_id", recipientIds)
    .eq("is_active", true)
    .eq("platform", "ios");

  if (tokensErr) {
    return new Response(
      JSON.stringify({
        error: "tokens query failed",
        detail: tokensErr.message,
      }),
      {
        status: 500,
        headers: { "Content-Type": "application/json" },
      }
    );
  }

  const deviceTokens = (tokens || []) as DeviceTokenRow[];

  // 4. Compose the APNs payload (Felty-voiced, generic preview)
  const payload = composeApnsPayload(b);

  // 5. Send the push to each device token. The real APNs call.
  const results: PushResult[] = [];
  const badTokenDeviceIds: string[] = [];
  const errorCount = 0;

  for (const device of deviceTokens) {
    try {
      const result = await sendApnsPush(device.device_token, payload);
      results.push({
        device_token: device.device_token,
        user_id: device.user_id,
        status: result.status,
        apns_id: result.apns_id,
        reason: result.reason,
      });

      // Mark BadDeviceToken for deactivation
      if (result.status === "bad_token") {
        badTokenDeviceIds.push(device.id);
      }
    } catch (err) {
      // Network error or unexpected — log and continue
      console.error(
        `[send-broadcast] push failed for device ${device.device_token}:`,
        (err as Error).message
      );
      results.push({
        device_token: device.device_token,
        user_id: device.user_id,
        status: "error",
        reason: (err as Error).message,
      });
    }
  }

  // 6. Deactivate BadDeviceToken rows (uninstall feedback)
  if (badTokenDeviceIds.length > 0) {
    await supabase
      .from("device_tokens")
      .update({ is_active: false, updated_at: new Date().toISOString() })
      .in("id", badTokenDeviceIds);
  }

  // 7. Update the broadcast row with the aggregate result
  const sentCount = results.filter((r) => r.status === "sent").length;
  const finalStatus =
    sentCount > 0 ? "sent" : errorCount > 0 ? "failed" : "sent";
  // ^ Note: if no devices were reachable but no errors either
  // (e.g., all recipients have no device_tokens), we mark "sent"
  // — the broadcast was processed; the lack of devices is a
  // separate concern (the user hasn't installed the iOS app yet).

  await supabase
    .from("broadcasts")
    .update({
      status: finalStatus,
      sent_at: new Date().toISOString(),
      updated_at: new Date().toISOString(),
    })
    .eq("id", broadcastId);

  // 8. Return the result
  return new Response(
    JSON.stringify({
      ok: true,
      recipients: recipientIds.length,
      attempted: results.length,
      sent: sentCount,
      bad_tokens: badTokenDeviceIds.length,
      results,
    }),
    {
      headers: { "Content-Type": "application/json" },
    }
  );
});
