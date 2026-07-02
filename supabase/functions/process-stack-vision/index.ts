import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

// =============================================================================
// Supabase Edge Function: process-stack-vision
// =============================================================================
//
// 2026-06-28: The cashout vision engine. Counts the poker chips in a
// member's end-of-night stack photo and writes the P&L inputs back to
// the stack_submissions row.
//
// Trigger: invoked by the `stack_submissions_vision_trigger` (pg_net
// AFTER INSERT) — see migration 20260628_0012. The trigger posts
// { record: <the new row> } with an X-Vision-Secret header. This
// function is deployed --no-verify-jwt and authorizes the call by
// comparing that header against the VISION_TRIGGER_SECRET secret.
//
// Flow:
//   1. Receive { record: { id, member_id, event_id, image_url, ... } }.
//   2. Load the active chip set (public.chip_denominations, is_active).
//   3. Download the photo from the (private) cashouts bucket via the
//      service role — RLS is bypassed for service_role.
//   4. Ask MiniMax-VL (vision) to count the chips per denomination.
//   5. Parse the JSON, build detected_chips as {colorName: count}
//      (the shape the iOS StackSubmission decoder expects: [String:Int]).
//   6. UPDATE the row: detected_chips, calculated_value, confidence_score,
//      status='processed', processed_at=now().
//
// On failure: status is set to 'disputed' with admin_notes describing
// the error. This (a) unblocks the iOS poller (which waits for
// status != 'pending') and (b) surfaces the row for admin review /
// admin-force-settle — consistent with the "admins have final say"
// design decision (originals/felt-faction-ios-app-v3).
//
// Photos auto-delete after the session (brain-locked decision); this
// function only reads the photo transiently and never persists it.
//
// Required Supabase secrets (set via `supabase secrets set`):
//   MINIMAX_API_KEY            (required) — the MiniMax API key
//   VISION_TRIGGER_SECRET      (required) — shared secret; must match the
//                              app.vision_trigger_secret DB GUC the trigger sends
//   MINIMAX_GROUP_ID           (optional) — MiniMax group id, if the account needs it
//   MINIMAX_BASE_URL           (optional) — default https://api.minimax.io/v1
//   MINIMAX_VISION_MODEL       (optional) — default MiniMax-M3 (multimodal)
// Auto-provided by the platform: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY
//
// Deploy:  supabase functions deploy process-stack-vision
// Test:    supabase functions invoke process-stack-vision \
//            --data '{"record":{"id":"<uuid>","member_id":"<uuid>","image_url":"<url>"}}'
// =============================================================================

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const MINIMAX_API_KEY = Deno.env.get("MINIMAX_API_KEY") ?? "";
const MINIMAX_GROUP_ID = Deno.env.get("MINIMAX_GROUP_ID") ?? "";
// MiniMax-M3 is multimodal and is served on the .io host via the
// OpenAI-compatible /chat/completions path. It reads images from a real
// URL but mishandles base64 data URIs, so we pass a short-lived signed
// URL to the (private) object rather than inlining the bytes.
const MINIMAX_BASE_URL =
  Deno.env.get("MINIMAX_BASE_URL") ?? "https://api.minimax.io/v1";
const MINIMAX_VISION_MODEL =
  Deno.env.get("MINIMAX_VISION_MODEL") ?? "MiniMax-M3";
const VISION_TRIGGER_SECRET = Deno.env.get("VISION_TRIGGER_SECRET") ?? "";

const BUCKET = "cashouts";

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

// Resolve a secret from the edge environment first, then fall back to
// Supabase Vault via the service-role-only get_vault_secret RPC. The
// Vault fallback exists because this project's API token cannot write
// edge secrets; secrets are stored in Vault (writable via SQL) instead.
async function resolveSecret(envVal: string, vaultName: string): Promise<string> {
  if (envVal) return envVal;
  const { data, error } = await supabase.rpc("get_vault_secret", {
    p_name: vaultName,
  });
  if (error || !data) return "";
  return String(data);
}

interface ChipDenom {
  color_name: string;
  cc_value: number;
  hex_color: string;
  sort_order: number;
}

interface SubmissionRecord {
  id: string;
  member_id?: string;
  event_id?: string | null;
  image_url?: string | null;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

// Derive the storage object key from the stored public URL. The iOS
// uploader calls getPublicURL, which yields:
//   https://<ref>.supabase.co/storage/v1/object/public/cashouts/<key>
// where <key> itself is "cashouts/<event-or-solo>/<member>/<ts>.jpg".
function storageKeyFromUrl(imageUrl: string): string | null {
  const markers = [
    "/object/public/cashouts/",
    "/object/sign/cashouts/",
    "/object/cashouts/",
  ];
  for (const m of markers) {
    const i = imageUrl.indexOf(m);
    if (i !== -1) {
      // strip any query string (signed URLs)
      return imageUrl.substring(i + m.length).split("?")[0];
    }
  }
  return null;
}

// Pull the first balanced JSON object out of a model response. Handles
// MiniMax-M3's <think>...</think> reasoning prefix, ```json fences, and
// incidental prose.
function extractJson(text: string): any {
  // Drop any <think> reasoning block first — it can contain braces.
  const afterThink = text.replace(/<think>[\s\S]*?<\/think>/g, "");
  const fenced = afterThink.match(/```(?:json)?\s*([\s\S]*?)```/);
  const candidate = fenced ? fenced[1] : afterThink;
  const start = candidate.indexOf("{");
  const end = candidate.lastIndexOf("}");
  if (start === -1 || end === -1 || end < start) {
    throw new Error("no JSON object found in model response");
  }
  return JSON.parse(candidate.substring(start, end + 1));
}

async function markDisputed(id: string, note: string) {
  await supabase
    .from("stack_submissions")
    .update({
      status: "disputed",
      admin_notes: `vision: ${note}`.slice(0, 500),
      processed_at: new Date().toISOString(),
    })
    .eq("id", id);
}

serve(async (req) => {
  // Authorize: only the DB trigger (or an operator with the secret) may
  // invoke this. Deployed --no-verify-jwt, so this is the access gate.
  const triggerSecret = await resolveSecret(
    VISION_TRIGGER_SECRET,
    "vision_trigger_secret",
  );
  if (
    !triggerSecret ||
    req.headers.get("x-vision-secret") !== triggerSecret
  ) {
    return json({ ok: false, error: "unauthorized" }, 401);
  }

  let record: SubmissionRecord | undefined;
  try {
    const body = await req.json();
    record = body?.record ?? body;
    if (!record?.id) return json({ ok: false, error: "missing record.id" }, 400);
    if (!record.image_url) {
      await markDisputed(record.id, "no image_url on submission");
      return json({ ok: false, error: "no image_url" }, 400);
    }
    const minimaxKey = await resolveSecret(MINIMAX_API_KEY, "minimax_api_key");
    if (!minimaxKey) {
      await markDisputed(record.id, "MINIMAX_API_KEY not configured");
      return json({ ok: false, error: "MINIMAX_API_KEY not configured" }, 500);
    }

    // 1. Active chip set
    const { data: denoms, error: denomErr } = await supabase
      .from("chip_denominations")
      .select("color_name, cc_value, hex_color, sort_order")
      .eq("is_active", true)
      .order("sort_order", { ascending: true });
    if (denomErr) throw new Error(`chip_denominations: ${denomErr.message}`);
    const denominations = (denoms ?? []) as ChipDenom[];
    if (denominations.length === 0) {
      await markDisputed(record.id, "no active chip denominations");
      return json({ ok: false, error: "no active denominations" }, 500);
    }

    // 2. Sign a short-lived URL to the private photo so MiniMax can fetch
    //    it (the model reads images from a URL, not base64). 5-minute TTL.
    const key = storageKeyFromUrl(record.image_url);
    if (!key) {
      await markDisputed(record.id, `cannot derive storage key from url`);
      return json({ ok: false, error: "bad image_url" }, 400);
    }
    const { data: signed, error: signErr } = await supabase.storage
      .from(BUCKET)
      .createSignedUrl(key, 300);
    if (signErr || !signed?.signedUrl) {
      await markDisputed(record.id, `sign url failed: ${signErr?.message ?? "no url"}`);
      return json({ ok: false, error: "sign url failed" }, 502);
    }
    const imageForModel = signed.signedUrl;

    // 3. Vision call
    const denomJson = JSON.stringify(
      denominations.map((d) => ({
        label: d.color_name,
        value: d.cc_value,
        color: d.hex_color,
      })),
    );
    const prompt = [
      "You are counting poker chips in a photo. The chip set in use is:",
      "",
      denomJson,
      "",
      "For each denomination visible, count the chips. Estimate when chips",
      "overlap or are partially hidden — reflect that uncertainty in your",
      "confidence_score. calculated_value MUST equal the sum over",
      "denominations of (value * count).",
      "",
      'Respond ONLY with this JSON shape, no prose:',
      "{",
      '  "detected_chips": [{"label":"White","value":1,"count":N,"visible":true,"notes":"..."}],',
      '  "calculated_value": <integer>,',
      '  "confidence_score": <0.0-1.0>,',
      '  "notes": "<short string explaining any ambiguity>"',
      "}",
    ].join("\n");

    const headers: Record<string, string> = {
      Authorization: `Bearer ${minimaxKey}`,
      "Content-Type": "application/json",
    };
    if (MINIMAX_GROUP_ID) headers["X-Group-Id"] = MINIMAX_GROUP_ID;

    const visionResp = await fetch(`${MINIMAX_BASE_URL}/chat/completions`, {
      method: "POST",
      headers,
      body: JSON.stringify({
        model: MINIMAX_VISION_MODEL,
        messages: [
          {
            role: "user",
            content: [
              { type: "text", text: prompt },
              { type: "image_url", image_url: { url: imageForModel } },
            ],
          },
        ],
        temperature: 0.1,
      }),
    });

    if (!visionResp.ok) {
      const errText = await visionResp.text();
      await markDisputed(record.id, `minimax ${visionResp.status}: ${errText.slice(0, 200)}`);
      return json({ ok: false, error: "vision call failed", detail: errText }, 502);
    }

    const completion = await visionResp.json();
    const content: string =
      completion?.choices?.[0]?.message?.content ??
      completion?.reply ??
      "";
    if (!content) {
      await markDisputed(record.id, "empty vision response");
      return json({ ok: false, error: "empty vision response", raw: completion }, 502);
    }

    // 4. Parse + normalize into the iOS-expected shapes
    const parsed = extractJson(content);
    const chipsArray: any[] = Array.isArray(parsed.detected_chips)
      ? parsed.detected_chips
      : [];

    // iOS decodes detected_chips as [String:Int] (colorName -> count).
    const detectedMap: Record<string, number> = {};
    let computed = 0;
    for (const c of chipsArray) {
      const label = String(c.label ?? "").trim();
      const count = Math.max(0, Math.round(Number(c.count ?? 0)));
      if (!label) continue;
      detectedMap[label] = count;
      const denom = denominations.find(
        (d) => d.color_name.toLowerCase() === label.toLowerCase(),
      );
      const value = denom ? denom.cc_value : Number(c.value ?? 0);
      computed += value * count;
    }
    // Trust our own sum over the model's arithmetic; fall back to the
    // model's calculated_value only if we matched no known denominations.
    const calculatedValue =
      Object.keys(detectedMap).length > 0
        ? computed
        : Math.round(Number(parsed.calculated_value ?? 0));
    let confidence = Number(parsed.confidence_score ?? 0);
    if (!Number.isFinite(confidence)) confidence = 0;
    confidence = Math.min(1, Math.max(0, confidence));

    // 5. Write result
    const { data: updated, error: updErr } = await supabase
      .from("stack_submissions")
      .update({
        detected_chips: detectedMap,
        calculated_value: calculatedValue,
        confidence_score: confidence,
        status: "processed",
        processed_at: new Date().toISOString(),
        admin_notes: parsed.notes ? String(parsed.notes).slice(0, 500) : null,
      })
      .eq("id", record.id)
      .select()
      .single();
    if (updErr) throw new Error(`update failed: ${updErr.message}`);

    return json({ ok: true, submission: updated });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (record?.id) await markDisputed(record.id, msg);
    return json({ ok: false, error: msg }, 500);
  }
});
