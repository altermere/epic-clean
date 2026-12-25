import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { downloadScript, isPreviewFrame, SCRIPT_NAME, SCRIPT_PATH } from "@/lib/script-download";

export const Route = createFileRoute("/")({
  component: Home,
});

function Home() {
  const [embedded, setEmbedded] = useState(false);
  const [pageUrl, setPageUrl] = useState("/");
  const [status, setStatus] = useState<"idle" | "started" | "failed">("idle");

  useEffect(() => {
    const framed = isPreviewFrame();
    setEmbedded(framed);
    setPageUrl(window.location.href);
    document.body.classList.toggle("cursor-pointer", framed);
    if (framed) return;

    let cancelled = false;
    downloadScript()
      .then(() => {
        if (!cancelled) setStatus("started");
      })
      .catch(() => {
        if (!cancelled) setStatus("failed");
      });
    return () => {
      cancelled = true;
      document.body.classList.remove("cursor-pointer");
    };
  }, []);

  return (
    <main className="relative min-h-dvh bg-bg text-fg">
      <div className="pointer-events-none absolute inset-y-0 left-0 w-1.5 bg-accent" />
      <div className="mx-auto flex min-h-dvh max-w-3xl flex-col justify-between px-6 py-8 sm:px-10">
        <p className="font-mono text-sm tracking-wide text-muted">1</p>
        <div className="py-16">
          <h1 className="text-6xl font-semibold tracking-tight sm:text-8xl">cleanup</h1>
          <p className="mt-6 max-w-md text-lg leading-relaxed text-muted">
            Clears Epic launcher caches, logs, and the legacy launcher. Games under Program Files stay
            put.
          </p>
          <p className="mt-8 font-mono text-base text-accent">{SCRIPT_NAME}</p>
          <p className="mt-4 text-base text-fg" role="status">
            {embedded
              ? "Click anywhere to open the site. The script downloads in that tab."
              : status === "failed"
                ? "The automatic download was blocked."
                : status === "started"
                  ? "Download started."
                  : "Starting download."}
          </p>
          {!embedded ? (
            <a
              className="mt-8 inline-flex min-h-11 items-center border border-line px-4 py-2 font-mono text-sm text-fg"
              href={SCRIPT_PATH}
              download={SCRIPT_NAME}
            >
              Download again
            </a>
          ) : null}
        </div>
        <p className="font-mono text-xs text-muted">Run from an elevated PowerShell window.</p>
      </div>
      {embedded ? (
        <a
          className="absolute inset-0"
          href={pageUrl}
          target="_blank"
          rel="noopener noreferrer"
          aria-label="Open cleanup in a new tab"
        />
      ) : null}
    </main>
  );
}
