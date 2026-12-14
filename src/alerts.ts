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

const BUCKET_MS = 600_000;

function cycleKey(harness: string, windowId: string, resetsAt?: Date): string {
  const bucket = resetsAt ? Math.round(resetsAt.getTime() / BUCKET_MS) : "none";
  return `${harness}:${windowId}:${bucket}`;
}

/** Splits "harness:window:bucket"; window ids may themselves contain colons. */
function parseKey(key: string) {
  const at = key.lastIndexOf(":");
  const raw = key.slice(at + 1);
  return { window: key.slice(0, at), bucket: raw === "none" ? null : Number(raw) };
}

/** A crossing waiting for its notification, so a failed send can be undone. */
interface Pending {
  key: string;
  notified: number;
}

function evaluate(reports: HarnessReport[], previous: AlertState, now: Date) {
  const next: AlertState = {};
  const alerts: Alert[] = [];
  const pending: Pending[] = [];
  // A partial refresh must not forget what was notified for the other sources.
  const present = new Set(reports.map((r) => `${r.harness}:`));
  for (const [key, value] of Object.entries(previous)) {
    if (![...present].some((prefix) => key.startsWith(prefix))) next[key] = value;
  }
  for (const report of reports) {
    const own = Object.entries(previous).filter(([key]) => key.startsWith(`${report.harness}:`));
    if (report.status !== "ok" && report.status !== "stale") {
      // Keep state for sources that are temporarily unreachable.
      for (const [key, value] of own) next[key] = value;
      continue;
    }
    const consumed = new Set<string>();
    const seen = new Set<string>();
    // A stale reading is still a lower bound on usage within an unreset window.
    for (const window of report.windows) {
      if (window.creditBalance || window.usedPct === null) continue;
      const usedPct = window.usedPct;
      const key = cycleKey(report.harness, window.id, window.resetsAt);
      const { window: id, bucket } = parseKey(key);
      seen.add(id);
      // Some APIs jitter the reset timestamp between calls, which can tip it
      // into the neighbouring bucket: treat adjacent buckets as the same window.
      let notified = 0;
      for (const [oldKey, value] of own) {
        const old = parseKey(oldKey);
        const same = old.window === id && (old.bucket === null || bucket === null
          ? old.bucket === bucket
          : Math.abs(old.bucket - bucket) <= 1);
        if (same) {
          notified = Math.max(notified, value);
          consumed.add(oldKey);
        }
      }
      const crossed = THRESHOLDS.filter((t) => usedPct >= t).at(-1) ?? 0;
      next[key] = Math.max(notified, crossed);
      if (crossed > notified) {
        alerts.push(formatAlert(report.name, usedPct, window.resetsAt, now));
        pending.push({ key, notified });
      }
    }
    // A window missing from an otherwise good report keeps its history until it resets.
    for (const [key, value] of own) {
      const old = parseKey(key);
      if (consumed.has(key) || seen.has(old.window)) continue;
      if (old.bucket === null || (old.bucket + 1) * BUCKET_MS > now.getTime()) next[key] = value;
    }
  }
  return { alerts, next, pending };
}

export function evaluateAlerts(reports: HarnessReport[], previous: AlertState, now = new Date()) {
  const { alerts, next } = evaluate(reports, previous, now);
  return { alerts, next };
}

/**
 * Sends the due notifications and returns the state to save. A threshold
 * counts as notified only when its notification was delivered, so a failed
 * send is retried on the next full refresh.
 */
export async function deliverAlerts(
  reports: HarnessReport[], previous: AlertState, now = new Date(),
  send: (alert: Alert) => Promise<boolean> = notify,
): Promise<AlertState> {
  const { alerts, next, pending } = evaluate(reports, previous, now);
  const sent = await Promise.all(alerts.map((alert) => send(alert).catch(() => false)));
  pending.forEach(({ key, notified }, i) => {
    if (sent[i]) return;
    if (notified > 0) next[key] = notified;
    else delete next[key];
  });
  return next;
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

/** Shows a macOS notification; resolves to whether osascript succeeded. */
export async function notify(alert: Alert): Promise<boolean> {
  // Pass text as argv so quotes in messages never reach AppleScript source.
  const { code } = await exec([
    "osascript",
    "-e", "on run argv",
    "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
    "-e", "end run",
    alert.title,
    alert.body,
  ]);
  return code === 0;
}
