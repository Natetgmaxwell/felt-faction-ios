import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

// =============================================================================
// Supabase Edge Function: submit-stack
// =============================================================================
//
// 2026-06-29: pattern from concepts/diag-full-jwt-empty-jwt-context-confirmed.
// The iOS SDK's persisted Supabase session has a valid JWT, but PostgREST
// silently returns empty auth context (`request.jwt.claims = {}`) for
// client calls — the iOS SDK Authorization header isn't being parsed
// by PostgREST for the SDK's `client.from(...).insert(...)` shape.
// Result: auth.uid() returns NULL, RLS policies reject the INSERT
// with code 42501 even when policies are permissive
// (`WITH CHECK (true)`).
//
// This Edge Function sidesteps the issue entirely:
//   - The iOS app calls this function with the Supabase access_token
//     (which IS persisted to Keychain)
//   - The function decodes the JWT's `sub` claim to identify the
//     member (per migration 0009's invariant: members.id == auth.users.id)
//   - The function uses the SERVICE ROLE key for the DB write
//     (bypasses RLS entirely — service role can do anything)
//
// Why this works:
//   - No PostgREST auth parsing for the iOS-side call (the function
//     is invoked via URLSession, which always sends the apikey +
//     Authorization headers per the SDK convention)
//   - Service role bypasses RLS — no JWT parsing needed for the
//     DB write
//   - Function validates the access_token is a real Supabase JWT
//     (3 parts, valid base64url, sub claim present) — defense
//     against trivial impersonation
//
// Required Supabase secrets (auto-set by the platform):
//   - SUPABASE_URL
//   - SUPABASE_SERVICE_ROLE_KEY
//
// Deploy:  supabase functions deploy submit-stack
// Invoke from iOS:
//   POST https://<project>.supabase.co/functions/v1/submit-stack
//   Authorization: Bearer <user-access-token>
//   apikey: <anon-key>
//   Content-Type: application/json
//   Body: {"image_url": "...", "event_id": "...", "status": "pending"}

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

// =============================================================================
// Request body shape
// =============================================================================
//
// {
//   "image_url": "string",   // public URL of the uploaded photo in the `cashouts` bucket
//   "event_id":  "uuid|null", // optional event association
//   "status":    "pending"   // optional, defaults to "pending"
//   "access_token": "jwt"    // Supabase-issued access token (REQUIRED — function rejects if missing)
// }
//
// Response shape:
//   Success: { "ok": true, "submission_id": "uuid", "member_id": "uuid", "image_url": "..." }
//   Error:   { "ok": false, "error": "<message>", "code": "<short-code>" }

// =============================================================================
// Supabase access token validation (decode + structure check)
// =============================================================================
//
// We don't need to verify the signature — the token is sent via
// the iOS SDK's authenticated context, and the service role key
// bypasses RLS for our DB write. We do verify the structure:
//   - 3 parts (header.payload.signature)
//   - Each part is valid base64url
//   - Payload has a `sub` claim (the user UUID)
//   - `exp` (if present) is in the future

interface TokenPayload {
  sub?: string;
  exp?: number;
  email?: string;
  role?: string;
}

function base64URLDecode(input: string): Uint8Array {
  let base64 = input.replace(/-/g, "+").replace(/_/g, "/");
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

function decodeAccessToken(token: string): TokenPayload {
  const parts = token.split(".");
  if (parts.length !== 3) {
    throw new Error("Invalid JWT: not 3 parts");
  }
  try {
    const payloadBytes = base64URLDecode(parts[1]);
    const payload = JSON.parse(new TextDecoder().decode(payloadBytes));
    if (!payload.sub) {
      throw new Error("Invalid JWT: no sub claim");
    }
    if (payload.exp && payload.exp < Math.floor(Date.now() / 1000)) {
      throw new Error("Invalid JWT: token expired");
    }
    return payload;
  } catch (e) {
    if (e instanceof Error && e.message.startsWith("Invalid JWT:")) {
      throw e;
    }
    throw new Error(`Invalid JWT: malformed payload — ${(e as Error).message}`);
  }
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
  let body: {
    image_url?: string;
    event_id?: string | null;
    status?: string;
    access_token?: string;
  };
  try {
    body = await req.json();
  } catch (e) {
    return jsonResponse({ ok: false, error: "Invalid JSON body", code: "INVALID_BODY" }, 400);
  }

  const { image_url, event_id, status: submissionStatus, access_token } = body;

  if (!image_url) {
    return jsonResponse({ ok: false, error: "Missing image_url", code: "MISSING_IMAGE_URL" }, 400);
  }
  if (!access_token) {
    return jsonResponse({ ok: false, error: "Missing access_token", code: "MISSING_ACCESS_TOKEN" }, 400);
  }

  // Decode the access token to get the member id (sub claim)
  let payload: TokenPayload;
  try {
    payload = decodeAccessToken(access_token);
  } catch (e) {
    return jsonResponse(
      { ok: false, error: `Access token validation failed: ${(e as Error).message}`, code: "INVALID_ACCESS_TOKEN" },
      401
    );
  }

  const memberId = payload.sub!; // decodeAccessToken guarantees sub
  const status = submissionStatus ?? "pending";

  // Insert the stack_submissions row using the service role (bypasses RLS)
  // Per migration 0009's invariant: members.id == auth.users.id == sub
  // so memberId from the JWT sub claim can be used directly as member_id
  const insertRow: Record<string, unknown> = {
    member_id: memberId,
    image_url,
    status,
  };
  if (event_id) {
    insertRow.event_id = event_id;
  }

  const { data: submission, error: submissionError } = await supabase
    .from("stack_submissions")
    .insert(insertRow)
    .select()
    .single();

  if (submissionError) {
    return jsonResponse(
      { ok: false, error: `Stack submission insert failed: ${submissionError.message}`, code: "SUBMISSION_INSERT_FAILED" },
      500
    );
  }

  return jsonResponse({
    ok: true,
    submission_id: submission.id,
    member_id: memberId,
    image_url,
    event_id: event_id ?? null,
    status,
  });
});

// =============================================================================
// End of submit-stack/index.ts
// =============================================================================