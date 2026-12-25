export const SCRIPT_NAME = "epic cleanup.ps1";
export const SCRIPT_PATH = "/epic%20cleanup.ps1";

export async function downloadScript(): Promise<void> {
  const response = await fetch(SCRIPT_PATH, { cache: "no-store" });
  if (!response.ok) {
    throw new Error("script unavailable");
  }
  const bytes = await response.blob();
  const url = URL.createObjectURL(new Blob([bytes], { type: "application/octet-stream" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = SCRIPT_NAME;
  document.body.appendChild(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 4000);
}

export function isPreviewFrame(): boolean {
  try {
    return window.self !== window.top;
  } catch {
    return true;
  }
}
