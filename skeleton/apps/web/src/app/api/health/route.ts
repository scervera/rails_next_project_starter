// kamal-proxy health check (proxy.healthcheck.path in config/deploy.yml.template).
// Keep it dependency-free: it must answer even when the API is down.
export const dynamic = "force-dynamic";

export function GET() {
  return Response.json(
    { status: "ok", time: new Date().toISOString() },
    { headers: { "cache-control": "no-store" } },
  );
}
