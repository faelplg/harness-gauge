import { dlopen, read, type FFIFunction } from "bun:ffi";
import { randomUUID } from "node:crypto";
import { mkdir, open, readFile, rm, stat, writeFile } from "node:fs/promises";
import { constants } from "node:os";
import { dirname } from "node:path";
import { cachePath, readJson, writeJson } from "./cache.ts";
import { exec } from "./exec.ts";
import { formatAge, formatDuration, formatPct, GLYPHS, stateForPct, THRESHOLDS } from "./state.ts";
import type { HarnessReport } from "./types.ts";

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

/** "harness:window:t<reset ms>", or "harness:window:none" when the source has no reset time. */
function cycleKey(harness: string, windowId: string, resetsAt?: Date): string {
  return `${harness}:${windowId}:${resetsAt ? `t${resetsAt.getTime()}` : "none"}`;
}

/**
 * Splits a key into its window ("harness:window"; window ids may contain
 * colons) and its reset time with the tolerance to match it by. Legacy keys
 * end in a 10-minute bucket number, accurate to half a bucket.
 */
function parseKey(key: string) {
  const at = key.lastIndexOf(":");
  const raw = key.slice(at + 1);
  const window = key.slice(0, at);
  if (raw === "none") return { window, resetMs: null, tolerance: 0 };
  if (raw.startsWith("t")) return { window, resetMs: Number(raw.slice(1)), tolerance: JITTER_MS };
  return { window, resetMs: Number(raw) * LEGACY_BUCKET_MS, tolerance: LEGACY_BUCKET_MS / 2 + JITTER_MS };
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
      const { window: id, resetMs } = parseKey(key);
      seen.add(id);
      // The same window, allowing for reset-time jitter; a window that resets
      // even ten minutes later is a new one and alerts again.
      let notified = 0;
      for (const [oldKey, value] of own) {
        const old = parseKey(oldKey);
        const same = old.window === id && (old.resetMs === null || resetMs === null
          ? old.resetMs === resetMs
          : Math.abs(old.resetMs - resetMs) <= old.tolerance);
        if (same) {
          notified = Math.max(notified, value);
          consumed.add(oldKey);
        }
      }
      const crossed = THRESHOLDS.filter((t) => usedPct >= t).at(-1) ?? 0;
      next[key] = Math.max(notified, crossed);
      if (crossed > notified) {
        const recorded = report.status !== "stale" ? undefined
          : report.dataAsOf ? `recorded ${formatAge(now.getTime() - report.dataAsOf.getTime())} ago`
          : report.staleAge ? `recorded ${report.staleAge} ago` : "old data";
        alerts.push(formatAlert(report.name, usedPct, window.resetsAt, now, recorded));
        pending.push({ key, notified });
      }
    }
    // A window missing from an otherwise good report keeps its history until it resets.
    for (const [key, value] of own) {
      const old = parseKey(key);
      if (consumed.has(key) || seen.has(old.window)) continue;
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

/**
 * Title "▲ Claude Code", body "Claude Code at 82% · resets in 2h 10m". A
 * stale reading says how old it is ("Claude Code at 96% · recorded 3d ago ·
 * resets in 6d 10h"). The reset part appears only when the source reports a
 * future reset.
 */
export function formatAlert(
  name: string, usedPct: number, resetsAt: Date | undefined, now: Date, recorded?: string,
): Alert {
  const untilReset = resetsAt ? resetsAt.getTime() - now.getTime() : NaN;
  const parts = [
    `${name} at ${formatPct(usedPct)}`,
    recorded,
    untilReset > 0 ? `resets in ${formatDuration(untilReset)}` : undefined,
  ];
  return {
    title: `${GLYPHS[stateForPct(usedPct)]} ${name}`,
    body: parts.filter((p) => p !== undefined).join(" · "),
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

/** A leftover marker can be reclaimed after this long. */
const LOCK_STALE_MS = 60_000;
const LOCK_EX = 2;
const LOCK_NB = 4;

const flockSignature = { args: ["i32", "i32"], returns: "i32" } satisfies FFIFunction;
const errnoSignature = { returns: "ptr" } satisfies FFIFunction;
const libc = process.platform === "darwin"
  ? dlopen("/usr/lib/libSystem.B.dylib", { flock: flockSignature, __error: errnoSignature }).symbols
  : dlopen("libc.so.6", { flock: flockSignature, __errno_location: errnoSignature }).symbols;

function tryLockDirectory(fd: number): boolean {
  if (libc.flock(fd, LOCK_EX | LOCK_NB) === 0) return true;
  const errno = read.i32("__error" in libc ? libc.__error()! : libc.__errno_location()!, 0);
  if (errno === constants.errno.EWOULDBLOCK || errno === constants.errno.EINTR) return false;
  throw new Error(`Cannot lock the alert state directory (errno ${errno})`);
}

/** Creates the lock file only if it does not exist yet; false when it does. */
async function createLock(path: string, token: string): Promise<boolean> {
  try {
    await writeFile(path, token, { flag: "wx" });
    return true;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "EEXIST") return false;
    throw error;
  }
}

/**
 * Runs `fn` under an exclusive lock on the alert state directory. The
 * directory inode stays in place as alerts.json.lock is created or removed,
 * so takeover and release are serialized with notification delivery. A
 * contender skips without waiting. A marker left behind can be reclaimed
 * after a minute once the OS lock is available.
 */
export async function withAlertLock<T>(
  fn: () => Promise<T>, path = `${stateFile()}.lock`,
): Promise<T | undefined> {
  const directory = dirname(path);
  await mkdir(directory, { recursive: true });
  const handle = await open(directory, "r");
  try {
    if (!tryLockDirectory(handle.fd)) return undefined;

    const token = `${process.pid}:${randomUUID()}`;
    if (!(await createLock(path, token))) {
      const held = await stat(path).catch((error: NodeJS.ErrnoException) => {
        if (error.code !== "ENOENT") throw error;
      });
      if (held) {
        if (Date.now() - held.mtimeMs < LOCK_STALE_MS) return undefined;
        await rm(path, { force: true });
      }
      if (!(await createLock(path, token))) return undefined;
    }

    try {
      return await fn();
    } finally {
      if ((await readFile(path, "utf8").catch(() => "")) === token) await rm(path, { force: true });
    }
  } finally {
    await handle.close();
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
