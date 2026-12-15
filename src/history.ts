import { cachePath, readJson, writeJson } from "./cache.ts";
import type { HarnessReport, QuotaWindow } from "./types.ts";

/** One reading of a window: when the data was produced, the % used and the reset time it reported. */
export interface Reading {
  /** dataAsOf, in ms since the epoch. */
  t: number;
  pct: number;
  /** Reset time in ms since the epoch, or null when the source reported none. */
  resetsAt: number | null;
}

/** Recent readings per window, oldest first, keyed "harness:windowId". */
export type History = Record<string, Reading[]>;

/** The limits the pace forecast knows, told apart by window length, as the app does. */
export type LimitKind = "fiveHour" | "weekly";

export function limitKind(windowMinutes: number | undefined): LimitKind | undefined {
  return windowMinutes === 300 ? "fiveHour" : windowMinutes === 10080 ? "weekly" : undefined;
}

/** Readings used for the pace: the last 60 minutes (5-hour) or the last 24 hours (weekly). */
export const LOOKBACK_MINUTES: Record<LimitKind, number> = { fiveHour: 60, weekly: 24 * 60 };
/** Least time between two kept readings, which bounds the file (~60 + ~290 entries per tool). */
export const MIN_SPACING_MINUTES: Record<LimitKind, number> = { fiveHour: 1, weekly: 5 };
/** Reset times this close together are the same cycle; APIs jitter them between calls (as alerts do). */
const JITTER_MS = 2 * 60_000;

export function historyKey(harness: string, windowId: string): string {
  return `${harness}:${windowId}`;
}

export function historyFile(): string {
  return cachePath("history.json");
}

/** Whether two reset times belong to the same cycle (both unknown, or within the jitter). */
export function sameCycle(a: number | null, b: number | null): boolean {
  return a === null || b === null ? a === b : Math.abs(a - b) <= JITTER_MS;
}

function isReading(value: unknown): value is Reading {
  if (typeof value !== "object" || value === null) return false;
  const r = value as Record<string, unknown>;
  return Number.isFinite(r.t) && Number.isFinite(r.pct)
    && (r.resetsAt === null || Number.isFinite(r.resetsAt));
}

/** The saved history. A missing or corrupt file, or a malformed entry, counts as empty. */
export async function loadHistory(path = historyFile()): Promise<History> {
  const raw = await readJson<unknown>(path);
  if (typeof raw !== "object" || raw === null || Array.isArray(raw)) return {};
  const history: History = {};
  for (const [key, entries] of Object.entries(raw)) {
    if (!Array.isArray(entries)) continue;
    const readings = entries.filter(isReading).sort((a, b) => a.t - b.t);
    if (readings.length) history[key] = readings;
  }
  return history;
}

export async function saveHistory(history: History, path = historyFile()): Promise<void> {
  await writeJson(path, history);
}

/**
 * Adds one reading to a window's list, as a new list:
 * - a reading is a new dataAsOf: the same or an older time adds nothing;
 * - readings from another reset cycle are dropped;
 * - only the lookback before the newest reading is kept;
 * - kept readings are at least the minimum spacing apart, except the newest,
 *   which replaces the previous one while that one is still too close to its
 *   own predecessor. The newest reading is therefore always kept, and polling
 *   faster than the spacing cannot push older readings out.
 */
export function addReading(readings: Reading[], reading: Reading, kind: LimitKind): Reading[] {
  const last = readings.at(-1);
  if (last && reading.t <= last.t && sameCycle(last.resetsAt, reading.resetsAt)) return readings;
  const from = reading.t - LOOKBACK_MINUTES[kind] * 60_000;
  const kept = readings.filter((r) => sameCycle(r.resetsAt, reading.resetsAt) && r.t >= from && r.t < reading.t);
  const spacing = MIN_SPACING_MINUTES[kind] * 60_000;
  const tail = kept.at(-1);
  const beforeTail = kept.at(-2);
  if (tail && beforeTail && tail.t - beforeTail.t < spacing) kept.pop();
  kept.push(reading);
  return kept;
}

/** The window's reading, when it can feed a pace: a known limit with a %. */
export function readingOf(report: HarnessReport, window: QuotaWindow, now: Date): Reading | undefined {
  if (window.creditBalance || window.usedPct === null || !limitKind(window.windowMinutes)) return undefined;
  const t = (report.dataAsOf ?? now).getTime();
  if (!Number.isFinite(t) || !Number.isFinite(window.usedPct)) return undefined;
  return { t, pct: window.usedPct, resetsAt: window.resetsAt?.getTime() ?? null };
}

/** The history with every current or old reading of these reports added. Other windows are kept as they are. */
export function recordReadings(history: History, reports: HarnessReport[], now: Date): History {
  const next: History = { ...history };
  for (const report of reports) {
    if (report.status !== "ok" && report.status !== "stale") continue;
    for (const window of report.windows) {
      const reading = readingOf(report, window, now);
      const kind = limitKind(window.windowMinutes);
      if (!reading || !kind) continue;
      const key = historyKey(report.harness, window.id);
      next[key] = addReading(next[key] ?? [], reading, kind);
    }
  }
  return next;
}

/**
 * Loads the history and adds these reports' readings. Only a full run saves
 * it, as with alerts: a partial (--only) run adds its reading in memory, so it
 * never races a full run over the file.
 */
export async function updateHistory(
  reports: HarnessReport[], now: Date, { partial = false, path = historyFile() }: { partial?: boolean; path?: string } = {},
): Promise<History> {
  const before = await loadHistory(path);
  const history = recordReadings(before, reports, now);
  // A run with no new reading leaves the file (or its absence) as it was.
  if (!partial && JSON.stringify(history) !== JSON.stringify(before)) await saveHistory(history, path);
  return history;
}
