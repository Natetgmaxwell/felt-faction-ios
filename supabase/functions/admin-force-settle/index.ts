// Supabase Edge Function: admin-force-settle
//
// Connor (admin) force-settles a stack_submission — overrides
// the vision's calculated value with a manual amount. Used
// when a member disputes and Connor resolves.
//
// Deploy: supabase functions deploy admin-force-settle
// Test:   supabase functions invoke admin-force-settle \
//          --data '{"submission_id":"...","calculated_value":1200,"admin_notes":"manual count"}'

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
);

interface ForceSettlePayload {
  submission_id: string;
  calculated_value: number;
  admin_notes?: string;
}

serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }

  const payload: ForceSettlePayload = await req.json().catch(() => ({}) as any);
  if (!payload.submission_id || payload.calculated_value === undefined) {
    return new Response(
      JSON.stringify({ error: "submission_id and calculated_value are required" }),
      { status: 400, headers: { "Content-Type": "application/json" } }
    );
  }

  const { data, error } = await supabase
    .from("stack_submissions")
    .update({
      calculated_value: payload.calculated_value,
      status: "overridden",
      admin_notes: payload.admin_notes ?? null,
      processed_at: new Date().toISOString(),
    })
    .eq("id", value: payload.submission_id)
    .select()
    .single();

  if (error) {
    return new Response(
      JSON.stringify({ error: "update failed", detail: error.message }),
      { status: 500, headers: { "Content-Type": "application/json" } }
    );
  }

  return new Response(
    JSON.stringify({ ok: true, submission: data }),
    { headers: { "Content-Type": "application/json" } }
  );
});
