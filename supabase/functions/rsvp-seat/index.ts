import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

// =============================================================================
// Supabase Edge Function: rsvp-seat
// =============================================================================
//
// 2026-06-24 (Slice 1 — Debug spec Q1 pivot):
// The iOS app's direct `.from("event_attendance").upsert()` call has been
// failing with RLS rejection (error 42501) for 17 commits. The root cause
// is that `auth.uid()` returns NULL when the iOS client uses Apple's
// identity token (not a Supabase-issued access token).
//
// This Edge Function sidesteps the RLS issue entirely by using the
// service role key. The iOS app calls this function via fetch() with
// the anon key; the function uses the service role to INSERT into
// event_attendance.
//
// The function:
//   1. Verifies the caller's Apple identity token (validates the JWT
//      signature against Apple's public keys)
//   2. Extracts the Apple subject (the stable user identity)
//   3. Looks up the members row by (oauth_provider, oauth_subject)
//   4. Inserts/updates the event_attendance row using the service role
//      (bypasses RLS — service role can do anything)
//   5. Returns the new/updated event_attendance row
//
// Why this works:
// - The iOS app sends the Apple identity token (which the iOS client
//   already has) — no need to exchange with GoTrue
// - The function uses the service role for the DB write (RLS is a
//   no-op for service role)
// - The function is the canonical Felt Faction pattern (same as
//   send-broadcast)
//
// Required Supabase secrets (set via Settings → Edge Functions → Secrets):
//   None (the function only needs SUPABASE_URL + SUPABASE_SERVICE_ROLE_KEY,
//   which are auto-set by the Supabase platform)
//
// Deploy:  supabase functions deploy rsvp-seat
// Test:    supabase functions invoke rsvp-seat \
//            --data '{"event_id":"<uuid>","apple_id_token":"<jwt>","status":"confirmed"}'

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

// =============================================================================
// Request body shape
// =============================================================================
//
// {
//   "event_id": "uuid",         // the event the user wants to claim a seat at
//   "apple_id_token": "jwt",   // the Apple identity token from ASAuthorizationAppleIDCredential.identityToken
//   "status": "confirmed"      // optional, defaults to "confirmed"; can also be "waitlist", "cancelled"
// }
//
// Response shape:
//   Success: { "ok": true, "attendance_id": "uuid", "member_id": "uuid" }
//   Error:   { "ok": false, "error": "<message>", "code": "<short-code>" }

// =============================================================================
// Apple JWT verification
// =============================================================================
//
// Apple's public keys are at https://appleid.apple.com/auth/keys
// (a JWKS endpoint). The keys rotate; we fetch + cache them.
//
// The token's payload contains:
//   - iss: https://appleid.apple.com
//   - aud: the iOS app's bundle ID (com.feltfaction.app)
//   - sub: the stable Apple subject (the "Apple ID" — per-user, per-app)
//   - exp: expiration timestamp
//   - iat: issued-at timestamp
//   - email: the user's email (only on first sign-in)

interface AppleJWTPayload {
  iss: string;
  aud: string;
  sub: string;
  exp: number;
  iat: number;
  email?: string;
}

// Fetch Apple's JWKS (cached for 1 hour)
let cachedJWKS: { keys: JsonWebKey[]; fetchedAt: number } | null = null;
const JWKS_CACHE_DURATION_MS = 60 * 60 * 1000; // 1 hour

async function getAppleJWKS(): Promise<JsonWebKey[]> {
  if (cachedJWKS && Date.now() - cachedJWKS.fetchedAt < JWKS_CACHE_DURATION_MS) {
    return cachedJWKS.keys;
  }
  const response = await fetch("https://appleid.apple.com/auth/keys");
  if (!response.ok) {
    throw new Error(`Apple JWKS fetch failed: ${response.status}`);
  }
  const data = await response.json();
  cachedJWKS = { keys: data.keys, fetchedAt: Date.now() };
  return data.keys;
}

async function verifyAppleJWT(token: string): Promise<AppleJWTPayload> {
  // Decode the JWT header to get the kid
  const parts = token.split(".");
  if (parts.length !== 3) {
    throw new Error("Invalid JWT: not 3 parts");
  }
  const headerBytes = base64URLDecode(parts[0]);
  const header = JSON.parse(new TextDecoder().decode(headerBytes));
  if (!header.kid) {
    throw new Error("Invalid JWT: no kid in header");
  }

  // Find the matching key in the JWKS
  const keys = await getAppleJWKS();
  // TypeScript lib.dom.d.ts doesn't include 'kid' on JsonWebKey
  // (the Web Crypto spec is silent on JWK metadata). The runtime
  // does have it. Cast to access.
  const key = keys.find((k: any) => k.kid === header.kid);
  if (!key) {
    throw new Error(`No matching JWKS key for kid: ${header.kid}`);
  }

  // Import the public key
  const cryptoKey = await crypto.subtle.importKey(
    "jwk",
    key,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["verify"]
  );

  // Verify the signature
  const signature = base64URLDecode(parts[2]);
  const data = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
  const valid = await crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    cryptoKey,
    signature,
    data
  );
  if (!valid) {
    throw new Error("Invalid JWT: signature verification failed");
  }

  // Decode the payload
  const payloadBytes = base64URLDecode(parts[1]);
  const payload: AppleJWTPayload = JSON.parse(new TextDecoder().decode(payloadBytes));

  // Validate standard claims
  if (payload.iss !== "https://appleid.apple.com") {
    throw new Error(`Invalid JWT: wrong issuer: ${payload.iss}`);
  }
  const now = Math.floor(Date.now() / 1000);
  if (payload.exp < now) {
    throw new Error("Invalid JWT: token expired");
  }

  return payload;
}

function base64URLDecode(input: string): Uint8Array {
  // Convert base64URL to standard base64
  let base64 = input.replace(/-/g, "+").replace(/_/g, "/");
  // Pad to multiple of 4
  while (base64.length % 4 !== 0) {
    base64 += "=";
  }
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

// =============================================================================
// CORS headers (for the iOS app's direct fetch call)
// =============================================================================
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

// =============================================================================
// Main handler
// =============================================================================

serve(async (req: Request) => {
  // CORS preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  // Only POST allowed
  if (req.method !== "POST") {
    return jsonResponse({ ok: false, error: "Method not allowed", code: "METHOD_NOT_ALLOWED" }, 405);
  }

  // Parse the request body
  // 2026-06-25 (take 4): dual-mode validation.
  //   - If `apple_id_token` is provided, validate it server-side
  //     (this is the original path, used for fresh sign-ins
  //     where the iOS app has the Apple identity token in hand)
  //   - If `access_token` is provided (a Supabase-issued JWT),
  //     use it directly to identify the member via auth.uid()
  //     (this is the new path for cold-starts where the iOS
  //     app has a persisted Supabase session but no Apple
  //     token — per concepts/diag-full-jwt-empty-jwt-context-
  //     confirmed, the iOS SDK now produces a valid Supabase
  //     session after the Sign in with Apple capability fix)
  //   - One of the two is required
  let body: {
    event_id?: string;
    apple_id_token?: string;
    access_token?: string;
    status?: string;
  };
  try {
    body = await req.json();
  } catch (e) {
    return jsonResponse({ ok: false, error: "Invalid JSON body", code: "INVALID_BODY" }, 400);
  }

  const { event_id, apple_id_token, access_token, status: rsvpStatus } = body;

  if (!event_id) {
    return jsonResponse({ ok: false, error: "Missing event_id", code: "MISSING_EVENT_ID" }, 400);
  }
  if (!apple_id_token && !access_token) {
    return jsonResponse(
      { ok: false, error: "Missing apple_id_token OR access_token", code: "MISSING_AUTH" },
      400
    );
  }

  const status = rsvpStatus ?? "confirmed";

  // Resolve the member_id
  //   - If apple_id_token: validate the Apple JWT, look up
  //     members by oauth_subject = apple_subject
  //   - If access_token (Supabase JWT): use the JWT's auth.uid()
  //     sub claim to identify the member directly (after the
  //     durable-fix migration 0009, members.id == auth.users.id)
  let memberId: string;
  if (apple_id_token) {
    let applePayload: AppleJWTPayload;
    try {
      applePayload = await verifyAppleJWT(apple_id_token);
    } catch (e) {
      return jsonResponse(
        { ok: false, error: `Apple token verification failed: ${(e as Error).message}`, code: "INVALID_APPLE_TOKEN" },
        401
      );
    }
    const appleSubject = applePayload.sub;
    const { data: member, error: memberError } = await supabase
      .from("members")
      .select("id")
      .eq("oauth_provider", "apple")
      .eq("oauth_subject", appleSubject)
      .maybeSingle();
    if (memberError) {
      return jsonResponse(
        { ok: false, error: `Member lookup failed: ${memberError.message}`, code: "MEMBER_LOOKUP_FAILED" },
        500
      );
    }
    if (!member) {
      return jsonResponse(
        {
          ok: false,
          error: `No member row found for Apple subject: ${appleSubject}. The user needs to sign in with Apple at least once via the iOS app to create their member row.`,
          code: "MEMBER_NOT_FOUND",
        },
        404
      );
    }
    memberId = member.id;
  } else {
    // Supabase-issued access token. Decode the JWT to get the
    // auth.uid() (the auth.users.id). The migration 0009's
    // invariant ensures members.id == auth.users.id, so
    // memberId == sub claim.
    try {
      const parts = access_token!.split(".");
      if (parts.length !== 3) {
        throw new Error("Invalid JWT: not 3 parts");
      }
      const payloadBytes = base64URLDecode(parts[1]);
      const payload = JSON.parse(new TextDecoder().decode(payloadBytes));
      if (!payload.sub) {
        throw new Error("Invalid JWT: no sub claim");
      }
      memberId = payload.sub as string;
    } catch (e) {
      return jsonResponse(
        { ok: false, error: `Access token validation failed: ${(e as Error).message}`, code: "INVALID_ACCESS_TOKEN" },
        401
      );
    }
  }

  // Insert or update the event_attendance row (service role bypasses RLS)
  const { data: attendance, error: attendanceError } = await supabase
    .from("event_attendance")
    .upsert(
      {
        event_id,
        member_id: memberId,
        status,
      },
      { onConflict: "member_id,event_id" }
    )
    .select()
    .single();

  if (attendanceError) {
    return jsonResponse(
      { ok: false, error: `Event attendance upsert failed: ${attendanceError.message}`, code: "ATTENDANCE_UPSERT_FAILED" },
      500
    );
  }

  return jsonResponse({
    ok: true,
    attendance_id: attendance.id,
    member_id: memberId,
    event_id,
    status,
  });
});

// =============================================================================
// End of rsvp-seat/index.ts
// =============================================================================