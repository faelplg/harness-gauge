import { mkdir } from "node:fs/promises";
import { dirname } from "node:path";
import { cachePath, readJson, writeJson } from "./cache.ts";
import { exec } from "./exec.ts";
import { limitKind, type LimitKind } from "./history.ts";
import { formatDuration, formatPct, THRESHOLDS } from "./state.ts";
import type { HarnessReport, QuotaWindow } from "./types.ts";

export { THRESHOLDS };

/** Highest threshold already notified, per harness window and reset cycle. */
export type AlertState = Record<string, number>;

export interface Alert {
  title: string;
  body: string;
}

/** Reset times this close together are the same window; APIs jitter them between calls. */
const JITTER_MS = 2 * 60_000;
/** Keys written before reset times were stored held the time rounded to 10 minutes. */
const LEGACY_BUCKET_MS = 600_000;

/** "harness:slot:kind:t<reset ms>", or a "none" suffix if the reset is unknown. */
function cycleKey(harness: string, slotId: string, kind: LimitKind, resetsAt?: Date): string {
  return `${harness}:${slotId}:${kind}:${resetsAt ? `t${resetsAt.getTime()}` : "none"}`;
}

/**
 * Read the reset and optional kind from the right because slot IDs may
 * contain colons. Older keys omit kind and may end in a 10-minute reset
 * bucket, accurate to half a bucket.
 */
function parseKey(key: string) {
  const at = key.lastIndexOf(":");
  const raw = key.slice(at + 1);
  const window = key.slice(0, at);
  const boundary = window.lastIndexOf(":");
  const suffix = window.slice(boundary + 1);
  const hasKind = boundary > window.indexOf(":") && (suffix === "fiveHour" || suffix === "weekly");
  const kind = hasKind ? suffix : undefined;
  const identity = { window, slot: kind ? window.slice(0, boundary) : window, kind };
  if (raw === "none") return { ...identity, resetMs: null, tolerance: 0 };
  if (raw.startsWith("t")) return { ...identity, resetMs: Number(raw.slice(1)), tolerance: JITTER_MS };
  return { ...identity, resetMs: Number(raw) * LEGACY_BUCKET_MS, tolerance: LEGACY_BUCKET_MS / 2 + JITTER_MS };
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
    if (report.status !== "ok") {
      // Keep delivered thresholds without recording any new crossings.
      for (const [key, value] of own) next[key] = value;
      continue;
    }
    const consumed = new Set<string>();
    const seenWindows = new Set<string>();
    const seenSlots = new Set<string>();
    for (const window of report.windows) {
      const kind = limitKind(window.windowMinutes);
      if (!kind || window.creditBalance || window.usedPct === null || window.pctOutOfRange) continue;
      const usedPct = window.usedPct;
      const key = cycleKey(report.harness, window.id, kind, window.resetsAt);
      const { window: id, slot, resetMs } = parseKey(key);
      seenWindows.add(id);
      seenSlots.add(slot);
      // The same window, allowing for reset-time jitter; a window that resets
      // even ten minutes later is a new one and alerts again.
      let notified = 0;
      for (const [oldKey, value] of own) {
        const old = parseKey(oldKey);
        if (old.slot !== slot || (old.kind ? old.kind !== kind : consumed.has(oldKey))) continue;
        // A kind-less key can only identify a slot and reset. Carry it into
        // the first compatible kind so an upgrade does not repeat a delivery.
        const same = old.resetMs === null || resetMs === null
          ? old.resetMs === resetMs
          : Math.abs(old.resetMs - resetMs) <= old.tolerance;
        if (same) {
          notified = Math.max(notified, value);
          consumed.add(oldKey);
        }
      }
      const crossed = THRESHOLDS.filter((t) => usedPct >= t).at(-1) ?? 0;
      next[key] = Math.max(notified, crossed);
      if (crossed && crossed > notified) {
        alerts.push(formatAlert(report.name, kind, crossed, { ...window, usedPct }, now));
        pending.push({ key, notified });
      }
    }
    // A window missing from an otherwise good report keeps its history until it resets.
    for (const [key, value] of own) {
      const old = parseKey(key);
      const seen = old.kind ? seenWindows.has(old.window) : seenSlots.has(old.slot);
      if (consumed.has(key) || seen) continue;
      if (old.resetMs === null || old.resetMs + old.tolerance > now.getTime()) next[key] = value;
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

/** Design §4.7. Keep the reason sentences in sync with Forecast.reason in Swift. */
export function formatAlert(
  name: string, kind: LimitKind, threshold: typeof THRESHOLDS[number],
  { usedPct, resetsAt, pace }: Pick<QuotaWindow, "resetsAt" | "pace"> & { usedPct: number },
  now: Date,
): Alert {
  const limit = kind === "fiveHour" ? "5-hour limit" : "weekly limit";
  const untilReset = resetsAt ? resetsAt.getTime() - now.getTime() : 0;
  const reset = untilReset > 0 ? `Resets in ${formatDuration(untilReset)}.` : "";
  if (usedPct >= 100) return { title: `${name}: ${limit} reached`, body: reset };

  const pct = formatPct(usedPct);
  let reason: string;
  if (!pace) {
    reason = `Already at ${pct}`;
  } else if (pace.basis !== "pace") {
    reason = `Too early to project a pace. Already at ${pct}`;
  } else if (pace.runsOutAt) {
    reason = `At this pace it runs out in ~${formatDuration(pace.runsOutAt.getTime() - now.getTime())}`;
  } else if ((pace.projectedPct ?? 0) >= 100) {
    reason = "At this pace it runs out before reset";
  } else {
    const byReset = Math.min(99, Math.max(0, Math.round(pace.projectedPct ?? usedPct)));
    reason = `At this pace ~${byReset}% by reset`;
  }

  if (pace?.pending) {
    const lead = pace.pending === "runsOut" ? "Pace picked up" : "Pace slowed";
    reason = `${lead}: ${reason[0]!.toLowerCase()}${reason.slice(1)}`;
    if (pace.pending === "lasts" && pace.confirmedRunsOutAt) {
      const untilRunOut = pace.confirmedRunsOutAt.getTime() - now.getTime();
      reason += untilRunOut <= 0 ? " (earlier run-out estimate has passed)"
        : ` (was running out in ~${formatDuration(untilRunOut)})`;
    }
  }

  return { title: `${name}: ${threshold}% of ${limit} used`, body: reset ? `${reason}. ${reset}` : `${reason}.` };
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

/**
 * Holds SQLite's writer lock through the alert pass. Contenders skip without
 * waiting, and the operating system releases the lock if its owner exits.
 */
export async function withAlertLock<T>(
  fn: () => Promise<T>, path = cachePath("alerts.lock.sqlite"),
): Promise<T | undefined> {
  await mkdir(dirname(path), { recursive: true });
  const { Database, SQLiteError } = await import("bun:sqlite");
  using db = new Database(path);
  db.run("PRAGMA busy_timeout = 0");

  try {
    db.run("BEGIN IMMEDIATE");
  } catch (error) {
    if (error instanceof SQLiteError && error.code === "SQLITE_BUSY") return undefined;
    throw error;
  }

  try {
    const result = await fn();
    db.run("COMMIT");
    return result;
  } finally {
    if (db.inTransaction) db.run("ROLLBACK");
  }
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
