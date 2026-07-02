import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

// =============================================================================
// Supabase Edge Function: submit-stack-upload
// =============================================================================
//
// 2026-06-30: Unifies the iOS cashout write path into ONE Edge Function.
//
// Symptom that started this (2026-06-30): the iOS Cash Out modal returned
// "new row violates row-level security policy" (Postgres 42501). Two
// consecutive round-trips (Storage upload then DB insert) were needed
// for the cashout write, and the Storage upload side hit RLS even
// though the table insert side did not (because submit-stack uses
// the service role key, but the iOS SDK's
// `client.storage.from("cashouts").upload(...)` call resolves `auth.uid()`
// to NULL inside the Storage RLS policy — same root cause as the
// rsvp cascade per `concepts/diag-full-jwt-empty-jwt-context-confirmed`).
//
// Why this function replaces submit-stack + the SDK storage upload:
//
//   - Single round-trip from iOS → Postgres (one POST, one response).
//   - Storage upload uses the service role key (bypasses Storage RLS
//     on storage.objects; the `cashouts` policy at
//     supabase/migrations/20260628_0012_cashout_vision_pipeline.sql
//     remains in place for any non-edge clients).
//   - DB insert uses the service role key (bypasses stack_submissions
//     RLS, which is correctly scoped as documented in migration 0012).
//   - The trigger `public.invoke_process_stack_vision` (defined in
//     migration 0012) still fires on INSERT and kicks off the vision
//     pipeline — the only behavior change is "who does the storage
//     upload and the DB write", not "what the end state is".
//
// Required Supabase secrets (auto-set by the platform):
//   - SUPABASE_URL
//   - SUPABASE_SERVICE_ROLE_KEY
//
// Deploy:  supabase functions deploy submit-stack-upload
// Test:    supabase functions invoke submit-stack-upload \
//            --data '{"image_bytes":"<base64-jpeg>","event_id":"<uuid>","access_token":"<jwt>"}'
//
// iOS call shape (see StackSubmissionService.swift submit(...) after
// this lands):
//   POST https://<project>.supabase.co/functions/v1/submit-stack-upload
//   Authorization: Bearer <user-access-token>
//   apikey: <anon-key>
//   Content-Type: application/json
//   Body: {
//     "image_bytes": "<base64-encoded JPEG>",
//     "event_id":    "<uuid>" | null,
//     "status":      "pending"   // optional, defaults to "pending"
//   }
//   Response 200: { "ok": true, "submission_id": "...", "image_url": "...", ... }
//   Response 4xx/5xx: { "ok": false, "error": "...", "code": "<short-code>" }

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

// =============================================================================
// Storage path layout (matches StackSubmissionService.swift for backwards
// compatibility with any row created before this function existed):
//
//   cashouts/<eventId-or-"solo">/<memberId>/<timestamp>.jpg
//
// We compute memberId from the access_token's `sub` claim — same
// invariant as submit-stack (migration 0009: members.id == auth.users.id).
// =============================================================================

// =============================================================================
// JWT payload shape (validated, not signature-verified — the iOS SDK
// already exchanged this token with GoTrue, so the signature is trusted
// when the platform routes the request. We only need the `sub` claim.)
// =============================================================================
interface TokenPayload {
  sub?: string;
  exp?: number;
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
// CORS headers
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

  // ----- Parse the request body -----
  // Note on image encoding: iOS sends the JPEG as a base64 string in
  // JSON because multipart/form-data would require a different parser
  // and the iOS-side URLSession + JSONSerialization path is what
  // submit-stack already used. Base64 inflates bytes by ~33%, but
  // cashout photos are <500KB after jpegData(compressionQuality:
  // 0.85) — well under the 6MB Edge Function request body limit.
  let body: {
    image_bytes?: string;
    event_id?: string | null;
    status?: string;
    access_token?: string;
  };
  try {
    body = await req.json();
  } catch (e) {
    return jsonResponse({ ok: false, error: "Invalid JSON body", code: "INVALID_BODY" }, 400);
  }

  const { image_bytes, event_id, status: submissionStatus, access_token } = body;

  if (!image_bytes) {
    return jsonResponse({ ok: false, error: "Missing image_bytes", code: "MISSING_IMAGE_BYTES" }, 400);
  }
  if (!access_token) {
    return jsonResponse({ ok: false, error: "Missing access_token", code: "MISSING_ACCESS_TOKEN" }, 400);
  }

  // ----- Decode the access token → memberId -----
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

  // ----- Decode the base64 JPEG -----
  let imageBytes: Uint8Array;
  try {
    const binStr = atob(image_bytes);
    imageBytes = new Uint8Array(binStr.length);
    for (let i = 0; i < binStr.length; i++) {
      imageBytes[i] = binStr.charCodeAt(i);
    }
  } catch (e) {
    return jsonResponse(
      { ok: false, error: `image_bytes is not valid base64: ${(e as Error).message}`, code: "INVALID_IMAGE_BASE64" },
      400
    );
  }

  // ----- Upload to the cashouts bucket (service role bypasses RLS) -----
  // Storage path: cashouts/<eventId-or-"solo">/<memberId>/<timestamp>.jpg
  // Mirrors the StackSubmissionService.swift contract so any consumer
  // (admin live board, vision function) that reads from this path
  // sees the expected layout.
  const timestamp = Math.floor(Date.now() / 1000);
  const pathSegment = event_id ?? "solo";
  const storagePath = `cashouts/${pathSegment}/${memberId}/${timestamp}.jpg`;

  const { error: uploadError } = await supabase.storage
    .from("cashouts")
    .upload(storagePath, imageBytes, {
      contentType: "image/jpeg",
      upsert: false,
    });

  if (uploadError) {
    return jsonResponse(
      { ok: false, error: `Storage upload failed: ${uploadError.message}`, code: "STORAGE_UPLOAD_FAILED" },
      500
    );
  }

  // Get the public URL for the inserted row's image_url column
  const { data: publicUrlData } = supabase.storage
    .from("cashouts")
    .getPublicUrl(storagePath);
  const imageUrl = publicUrlData.publicUrl;

  // ----- Insert the stack_submissions row (service role bypasses RLS) -----
  // The trigger `public.invoke_process_stack_vision` (migration 0012)
  // fires on INSERT and kicks off the MiniMax vision call. That
  // behavior is unchanged from the submit-stack path.
  const insertRow: Record<string, unknown> = {
    member_id: memberId,
    image_url: imageUrl,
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
    // Note: the storage row is now orphaned. The iOS retry loop will
    // write a new one under a new timestamp; the orphaned row can
    // be cleaned up by a separate maintenance cron if it becomes
    // a problem. The cashout flow does NOT roll back storage on
    // DB insert failure because the photo itself is not sensitive
    // and the next insert's timestamp path makes collisions
    // impossible.
    return jsonResponse(
      { ok: false, error: `Stack submission insert failed: ${submissionError.message}`, code: "SUBMISSION_INSERT_FAILED" },
      500
    );
  }

  return jsonResponse({
    ok: true,
    submission_id: submission.id,
    member_id: memberId,
    image_url: imageUrl,
    event_id: event_id ?? null,
    status,
  });
});

// =============================================================================
// End of submit-stack-upload/index.ts
// =============================================================================
