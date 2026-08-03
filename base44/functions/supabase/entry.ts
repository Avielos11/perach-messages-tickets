// ============================================================================
// Supabase proxy — HARDENED.
//
// SECURITY FIX (critical): the previous version used the SUPABASE_SERVICE_ROLE_KEY
// for every request and accepted an arbitrary `table` + `action`, so any caller
// could read/modify/delete ANY table with RLS fully bypassed
// (OWASP A01:2021 / CWE-285).
//
// This version:
//   1. Requires an authenticated user and forwards THAT user's JWT to Supabase,
//      so Row-Level Security is enforced per user (the service role is never used
//      for data operations here).
//   2. Allow-lists the tables and actions the dashboard is permitted to touch —
//      defense in depth, so even a valid user can't reach system schemas
//      (auth.*, storage.*) or tables the app doesn't own.
//   3. Rejects everything else with 403.
//
// Deploy this as the Base44 backend function (replace the generated proxy).
// Signed-URL generation for attachments, if it needs the service role, belongs in
// a SEPARATE narrowly-scoped function — never in this generic table proxy.
// ============================================================================

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;

// Only these tables/views may be reached through this proxy.
const ALLOWED_TABLES = new Set<string>([
  "tickets", "messages", "attachments", "residents", "apartments",
  "families", "family_residents", "departments", "services", "profiles",
  "notifications", "settings", "ticket_statuses", "divisions", "perach_staff",
  // read-only report views
  "v_report_status_counts", "v_report_priority_distribution",
  "v_report_tickets_by_month", "v_report_by_department", "v_report_by_resident",
  "v_report_by_apartment", "v_report_resolution_time", "v_report_first_response",
  "v_report_workload", "v_report_sla_breach",
]);

const ACTION_METHOD: Record<string, string> = {
  select: "GET", insert: "POST", upsert: "POST", update: "PATCH", delete: "DELETE",
};

function deny(status: number, message: string): Response {
  return new Response(JSON.stringify({ error: message }), {
    status, headers: { "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  // 1) Require the caller's Supabase access token — RLS will be enforced with it.
  const authHeader = req.headers.get("Authorization") ?? "";
  const userToken = authHeader.startsWith("Bearer ") ? authHeader.slice(7) : "";
  if (!userToken) return deny(401, "Authentication required");

  let payload: { table?: string; action?: string; query?: string; body?: unknown };
  try { payload = await req.json(); } catch { return deny(400, "Invalid JSON body"); }

  const table = String(payload.table ?? "");
  const action = String(payload.action ?? "").toLowerCase();

  // 2) Allow-list table + action. Reject anything else (blocks arbitrary tables,
  //    system schemas, and unknown actions).
  if (!ALLOWED_TABLES.has(table)) return deny(403, "Table not allowed");
  const method = ACTION_METHOD[action];
  if (!method) return deny(403, "Action not allowed");

  // 3) Call PostgREST as the USER (anon apikey + their bearer token) so RLS
  //    applies. The service role key is intentionally NOT used here.
  const qs = typeof payload.query === "string" ? payload.query : "";
  const url = `${SUPABASE_URL}/rest/v1/${table}${qs ? `?${qs}` : ""}`;
  const headers: Record<string, string> = {
    apikey: SUPABASE_ANON_KEY,
    Authorization: `Bearer ${userToken}`,
    "Content-Type": "application/json",
  };
  if (action === "upsert") headers["Prefer"] = "resolution=merge-duplicates";

  const fetchBody = method === "GET" || method === "DELETE"
    ? undefined
    : JSON.stringify(payload.body ?? {});

  const response = await fetch(url, { method, headers, body: fetchBody });
  const text = await response.text();
  return new Response(text, {
    status: response.status,
    headers: { "Content-Type": "application/json" },
  });
});
