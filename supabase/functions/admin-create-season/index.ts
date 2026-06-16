// Supabase Edge Function: admin-create-season
//
// Creates a new season. Admin-only (service role bypasses RLS).
// The iOS app's AdminService.createSeason() calls this function.
//
// Deploy: supabase functions deploy admin-create-season
// Test:   supabase functions invoke admin-create-season \
//          --data '{"number":2,"name":"Season 2","length_days":90,"starting_chip_allocation":500}'

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
);

interface CreateSeasonPayload {
  number: number;
  name?: string;
  start_at: string;
  end_at: string;
  length_days: number;
  starting_chip_allocation: number;
  bank_interest_rate?: number;
  no_show_tax?: number;
}

serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }

  const payload: CreateSeasonPayload = await req.json().catch(() => ({}) as any);

  if (!payload.number || !payload.start_at || !payload.end_at || !payload.length_days) {
    return new Response(
      JSON.stringify({ error: "number, start_at, end_at, length_days are required" }),
      { status: 400, headers: { "Content-Type": "application/json" } }
    );
  }

  // Compute the status — pending if start_at is in the future, active if today, closed if past
  const now = new Date();
  const startAt = new Date(payload.start_at);
  const endAt = new Date(payload.end_at);
  let status = "active";
  if (startAt > now) status = "pending";
  if (endAt < now) status = "closed";

  const { data, error } = await supabase.from("seasons").insert({
    number: payload.number,
    name: payload.name ?? null,
    start_at: payload.start_at,
    end_at: payload.end_at,
    length_days: payload.length_days,
    starting_chip_allocation: payload.starting_chip_allocation,
    bank_interest_rate: payload.bank_interest_rate ?? 0.15,
    no_show_tax: payload.no_show_tax ?? 200,
    status,
  }).select().single();

  if (error) {
    return new Response(
      JSON.stringify({ error: "create failed", detail: error.message }),
      { status: 500, headers: { "Content-Type": "application/json" } }
    );
  }

  return new Response(
    JSON.stringify({ ok: true, season: data }),
    { headers: { "Content-Type": "application/json" } }
  );
});
