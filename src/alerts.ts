import { cachePath, readJson, writeJson } from "./cache.ts";
import { exec } from "./exec.ts";
import { formatDuration, formatPct, GLYPHS, stateForPct, THRESHOLDS } from "./state.ts";
import type { HarnessReport } from "./types.ts";

export { THRESHOLDS };

/** Highest threshold already notified, per harness window and reset cycle. */
export type AlertState = Record<string, number>;

export interface Alert {
  title: string;
  body: string;
}

function cycleKey(harness: string, windowId: string, resetsAt?: Date): string {
  // Some APIs jitter the reset timestamp by milliseconds between calls.
  const bucket = resetsAt ? Math.round(resetsAt.getTime() / 600_000) : "none";
  return `${harness}:${windowId}:${bucket}`;
}

export function evaluateAlerts(reports: HarnessReport[], previous: AlertState, now = new Date()) {
  const next: AlertState = {};
  const alerts: Alert[] = [];
  // A partial refresh must not forget what was notified for the other sources.
  const present = new Set(reports.map((r) => `${r.harness}:`));
  for (const [key, value] of Object.entries(previous)) {
    if (![...present].some((prefix) => key.startsWith(prefix))) next[key] = value;
  }
  for (const report of reports) {
    if (report.status !== "ok" && report.status !== "stale") {
      // Keep state for sources that are temporarily unreachable.
      for (const [key, value] of Object.entries(previous)) {
        if (key.startsWith(`${report.harness}:`)) next[key] = value;
      }
      continue;
    }
    // A stale reading is still a lower bound on usage within an unreset window.
    for (const window of report.windows) {
      if (window.creditBalance || window.usedPct === null) continue;
      const usedPct = window.usedPct;
      const key = cycleKey(report.harness, window.id, window.resetsAt);
      const notified = previous[key] ?? 0;
      const crossed = THRESHOLDS.filter((t) => usedPct >= t).at(-1) ?? 0;
      next[key] = Math.max(notified, crossed);
      if (crossed > notified) {
        alerts.push(formatAlert(report.name, usedPct, window.resetsAt, now));
      }
    }
  }
  return { alerts, next };
}

/**
 * Title "▲ Claude Code", body "Claude Code at 82% · resets in 2h 10m". The
 * reset part appears only when the source reports a future reset.
 */
export function formatAlert(name: string, usedPct: number, resetsAt: Date | undefined, now: Date): Alert {
  const untilReset = resetsAt ? resetsAt.getTime() - now.getTime() : NaN;
  const reset = untilReset > 0 ? ` · resets in ${formatDuration(untilReset)}` : "";
  return {
    title: `${GLYPHS[stateForPct(usedPct)]} ${name}`,
    body: `${name} at ${formatPct(usedPct)}${reset}`,
  };
}

export function stateFile(): string {
  return cachePath("alerts.json");
}

export async function loadState(path = stateFile()): Promise<AlertState> {
  return (await readJson<AlertState>(path)) ?? {};
}

export async function saveState(state: AlertState, path = stateFile()): Promise<void> {
  await writeJson(path, state);
}

export async function notify(alert: Alert): Promise<void> {
  // Pass text as argv so quotes in messages never reach AppleScript source.
  await exec([
    "osascript",
    "-e", "on run argv",
    "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
    "-e", "end run",
    alert.title,
    alert.body,
  ]);
}
