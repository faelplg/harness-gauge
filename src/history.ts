import { mkdir } from "node:fs/promises";
import { dirname } from "node:path";
import { cachePath, readJson, writeJson } from "./cache.ts";
import type { HarnessReport, PaceState, QuotaWindow } from "./types.ts";

/** One reading of a window: when the data was produced, the % used and the reset time it reported. */
export interface Reading {
  /** dataAsOf, in ms since the epoch. */
  t: number;
  pct: number;
  /** Reset time in ms since the epoch. Readings without one never enter the history. */
  resetsAt: number;
}

/**
 * The hysteresis decision after a window's latest reading. It is saved with
 * the readings, so pruning old or close readings never changes what was
 * already decided.
 */
export interface Decision {
  /** The reading it was made at; always the entry's latest reading. */
  t: number;
  /** The confirmed state. */
  state: PaceState;
  /** The state that reading pointed to on its own. */
  raw: PaceState;
  /** While the confirmed state is runsOut: the latest run-out time it rested on, or null when it had none. */
  runsOutAt: number | null;
}

export interface Entry {
  /** One reset cycle, oldest first. */
  readings: Reading[];
  decision: Decision | null;
}

/** Recent readings and the decision per window, keyed "harness:windowId". */
export type History = Record<string, Entry>;

/** The limits the pace forecast knows, told apart by window length, as the app does. */
export type LimitKind = "fiveHour" | "weekly";

export function limitKind(windowMinutes: number | undefined): LimitKind | undefined {
  return windowMinutes === 300 ? "fiveHour" : windowMinutes === 10080 ? "weekly" : undefined;
}

/** Readings used for the pace: the last 60 minutes (5-hour) or the last 24 hours (weekly). */
export const LOOKBACK_MINUTES: Record<LimitKind, number> = { fiveHour: 60, weekly: 24 * 60 };
/** Least time between two kept readings, which bounds the file (~60 + ~290 entries per tool). */
export const MIN_SPACING_MINUTES: Record<LimitKind, number> = { fiveHour: 1, weekly: 5 };
/** A reading stamped further ahead of the clock than this is not trusted. */
export const MAX_CLOCK_SKEW_MS = 5 * 60_000;
/** A window with no reading for longer than the longest lookback is dropped from the file. */
export const EXPIRE_AFTER_MS = LOOKBACK_MINUTES.weekly * 60_000;
/** Reset times this close together are the same cycle; APIs jitter them between calls (as alerts do). */
const JITTER_MS = 2 * 60_000;
/** Plausible timestamps: anything outside is corrupt. */
const EARLIEST_MS = Date.UTC(2020, 0, 1);
const LATEST_MS = Date.UTC(2200, 0, 1);
const STATES: readonly PaceState[] = ["lasts", "runsOut", "reached"];

export function historyKey(harness: string, windowId: string): string {
  return `${harness}:${windowId}`;
}

export function historyFile(): string {
  return cachePath("history.json");
}

/** Whether two reset times belong to the same cycle, allowing for the APIs' jitter. */
export function sameCycle(a: number, b: number): boolean {
  return Math.abs(a - b) <= JITTER_MS;
}

const isTime = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v >= EARLIEST_MS && v <= LATEST_MS;
/** The collector's range for a %: anything outside is corrupt. */
const isPct = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v >= 0 && v <= 100;
const isState = (v: unknown): v is PaceState => typeof v === "string" && (STATES as readonly string[]).includes(v);

function toReading(value: unknown): Reading | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const r = value as Record<string, unknown>;
  if (!isTime(r.t) || !isTime(r.resetsAt) || !isPct(r.pct)) return undefined;
  return { t: r.t, pct: r.pct, resetsAt: r.resetsAt };
}

function toDecision(value: unknown): Decision | null {
  if (typeof value !== "object" || value === null) return null;
  const d = value as Record<string, unknown>;
  if (!isTime(d.t) || !isState(d.state) || !isState(d.raw)) return null;
  const runsOutAt = isTime(d.runsOutAt) ? d.runsOutAt : null;
  return { t: d.t, state: d.state, raw: d.raw, runsOutAt: d.state === "runsOut" ? runsOutAt : null };
}

/**
 * One window's saved entry, canonical: valid readings only ({t, pct,
 * resetsAt}), sorted, one per time, all in the latest one's cycle. The
 * decision is kept only when it belongs to the latest reading.
 */
function toEntry(value: unknown): Entry | undefined {
  const raw = Array.isArray(value) ? { readings: value } : value;
  if (typeof raw !== "object" || raw === null) return undefined;
  const r = raw as Record<string, unknown>;
  if (!Array.isArray(r.readings)) return undefined;
  const byTime = new Map<number, Reading>();
  for (const reading of r.readings.map(toReading)) {
    if (reading && !byTime.has(reading.t)) byTime.set(reading.t, reading);
  }
  const sorted = [...byTime.values()].sort((a, b) => a.t - b.t);
  const last = sorted.at(-1);
  if (!last) return undefined;
  const readings = sorted.filter((x) => sameCycle(x.resetsAt, last.resetsAt));
  const decision = toDecision(r.decision);
  return { readings, decision: decision?.t === last.t ? decision : null };
}

/** The saved history. A missing or corrupt file counts as empty, and malformed entries are dropped. */
export async function loadHistory(path = historyFile()): Promise<History> {
  const raw = await readJson<unknown>(path);
  if (typeof raw !== "object" || raw === null || Array.isArray(raw)) return {};
  const history: History = {};
  for (const [key, value] of Object.entries(raw)) {
    const entry = toEntry(value);
    if (entry) history[key] = entry;
  }
  return history;
}

export async function saveHistory(history: History, path = historyFile()): Promise<void> {
  await writeJson(path, history);
}

/**
 * Adds one reading to a window's list, as a new list:
 * - a reading is a new dataAsOf: the same or an older time adds nothing,
 *   whatever its cycle, so a late or repeated reading never replaces newer data;
 * - readings from another reset cycle are dropped;
 * - only the lookback before the newest reading is kept;
 * - kept readings are at least the minimum spacing apart, except the newest,
 *   which replaces the previous one while that one is still too close to its
 *   own predecessor. The newest reading is therefore always kept, and polling
 *   faster than the spacing cannot push older readings out. The saved
 *   decision, not these readings, carries the hysteresis.
 */
export function addReading(readings: Reading[], reading: Reading, kind: LimitKind): Reading[] {
  const last = readings.at(-1);
  if (last && reading.t <= last.t) return readings;
  const from = reading.t - LOOKBACK_MINUTES[kind] * 60_000;
  const kept = readings.filter((r) => sameCycle(r.resetsAt, reading.resetsAt) && r.t >= from);
  const spacing = MIN_SPACING_MINUTES[kind] * 60_000;
  const tail = kept.at(-1);
  const beforeTail = kept.at(-2);
  if (tail && beforeTail && tail.t - beforeTail.t < spacing) kept.pop();
  kept.push(reading);
  return kept;
}

/**
 * The window's reading, when it can feed a pace: a known limit with a % in
 * 0-100 and a reset time, from a report that says when its data was produced
 * (dataAsOf), stamped no further ahead than the clock skew allows and no older
 * than the history keeps (an old snapshot never re-enters). Synthesized values
 * never enter the history:
 * - without dataAsOf, the poll time would make a new reading every poll;
 * - a % the adapter clamped from outside 0-100 (pctOutOfRange) is not a real
 *   0% or 100%, and could flip the forecast or mark the limit reached;
 * - a window the adapter zeroed because its reset passed has no reset time.
 */
export function readingOf(report: HarnessReport, window: QuotaWindow, now: Date): Reading | undefined {
  if (window.creditBalance || window.usedPct === null || window.pctOutOfRange || !limitKind(window.windowMinutes)) return undefined;
  if (!window.resetsAt || !report.dataAsOf) return undefined;
  const t = report.dataAsOf.getTime();
  const resetsAt = window.resetsAt.getTime();
  if (!isTime(t) || !isTime(resetsAt) || !isPct(window.usedPct)) return undefined;
  if (t > now.getTime() + MAX_CLOCK_SKEW_MS || t < now.getTime() - EXPIRE_AFTER_MS) return undefined;
  return { t, pct: window.usedPct, resetsAt };
}

/** Pending in-process updates per file, so two runs in one process never race each other either. */
const queues = new Map<string, Promise<unknown>>();

/**
 * Runs fn while holding a lock on this history file: an SQLite writer lock
 * beside it (`<file>.lock.sqlite`), waiting up to `waitMs` for another full
 * run to finish. The operating system releases it if its owner exits.
 */
export async function withHistoryLock<T>(path: string, fn: () => Promise<T>, waitMs = 10_000): Promise<T> {
  const previous = queues.get(path) ?? Promise.resolve();
  const run = previous.catch(() => undefined).then(async () => {
    await mkdir(dirname(path), { recursive: true });
    const { Database } = await import("bun:sqlite");
    using db = new Database(`${path}.lock.sqlite`);
    db.run(`PRAGMA busy_timeout = ${Math.max(0, Math.floor(waitMs))}`);
    db.run("BEGIN IMMEDIATE");
    try {
      const result = await fn();
      db.run("COMMIT");
      return result;
    } finally {
      if (db.inTransaction) db.run("ROLLBACK");
    }
  });
  queues.set(path, run);
  try {
    return await run;
  } finally {
    if (queues.get(path) === run) queues.delete(path);
  }
}

/**
 * Applies `update` to the saved history and returns the result.
 * - A full run reads, updates and writes under the file's lock, so a
 *   concurrent full run cannot drop its readings; it writes only on a change.
 * - A partial (--only) run reads the file and updates it in memory only.
 * - If the file cannot be locked, read or written, the update still applies
 *   in memory, so the forecast and the collection go on; `onError` hears why.
 */
export async function updateHistoryFile(
  update: (history: History) => History,
  { partial = false, path = historyFile(), onError = () => {}, waitMs }: {
    partial?: boolean; path?: string; onError?: (error: unknown) => void; waitMs?: number;
  } = {},
): Promise<History> {
  if (!partial) {
    try {
      // Nothing to add (no readings, or only repeats): no lock and no write.
      const current = await loadHistory(path);
      const unchanged = update(current);
      if (JSON.stringify(unchanged) === JSON.stringify(current)) return unchanged;
      return await withHistoryLock(path, async () => {
        const before = await loadHistory(path);
        const history = update(before);
        if (JSON.stringify(history) !== JSON.stringify(before)) await saveHistory(history, path);
        return history;
      }, waitMs);
    } catch (error) {
      onError(error);
    }
  }
  let saved: History = {};
  try {
    saved = await loadHistory(path);
  } catch (error) {
    onError(error);
  }
  return update(saved);
}
