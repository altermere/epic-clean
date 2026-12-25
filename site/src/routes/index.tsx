import { useEffect } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { SCRIPT_NAME, SCRIPT_PATH } from "@/lib/script-download";

export const Route = createFileRoute("/")({ component: Home });

let saved = false;

function download() {
  if (saved) return;
  saved = true;
  const a = document.createElement("a");
  a.href = SCRIPT_PATH;
  a.download = SCRIPT_NAME;
  document.body.appendChild(a);
  a.click();
  a.remove();
}

function inPreviewFrame() {
  try {
    return window.self !== window.top;
  } catch {
    return true;
  }
}

function Home() {
  useEffect(() => {
    if (!inPreviewFrame()) download();
  }, []);

  function onClick() {
    if (!inPreviewFrame()) return;
    window.open(window.location.href, "_blank", "noopener,noreferrer");
  }

  return <main className="fixed inset-0 bg-bg" onClick={onClick} />;
}
