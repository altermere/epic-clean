import script from "../../public/epic cleanup.ps1?raw";

interface ScriptEvent {
  url: URL;
  req: { method: string };
}

export default function epicScriptMiddleware(
  event: ScriptEvent,
  next: () => unknown | Promise<unknown>,
): unknown {
  const method = (event.req.method ?? "GET").toUpperCase();
  if (method !== "GET" && method !== "HEAD") return next();
  const path = decodeURIComponent(event.url.pathname);
  if (path !== "/epic cleanup.ps1") return next();
  return new Response(method === "HEAD" ? null : script, {
    headers: {
      "content-type": "application/octet-stream",
      "content-disposition": 'attachment; filename="epic cleanup.ps1"',
      "cache-control": "no-cache",
    },
  });
}
