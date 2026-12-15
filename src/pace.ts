import {
  addReading, EXPIRE_AFTER_MS, historyKey, limitKind, LOOKBACK_MINUTES, MAX_CLOCK_SKEW_MS, readingOf, sameCycle,
  type Decision, type Entry, type History, type LimitKind, type Reading,
} from "./history.ts";
import type { HarnessReport, Pace, PaceState } from "./types.ts";

export type { Pace, PaceState };

/** Fewer readings than this, or less data than MIN_SPAN_MINUTES, falls back to the plain %. */
export const MIN_READINGS = 3;
export const MIN_SPAN_MINUTES = 15;
/** The plain-% rule of the early window: attention from 80%. */
export const FALLBACK_PCT = 80;
export const REACHED_PCT = 100;

const MINUTE = 60_000;

/** Least-squares slope of % over minutes; 0 when every reading has the same time or the math is not finite. */
export function slope(points: Array<[minutes: number, pct: number]>): number {
  const n = points.length;
  if (n === 0) return 0;
  const mx = points.reduce((a, [x]) => a + x, 0) / n;
  const my = points.reduce((a, [, y]) => a + y, 0) / n;
  let num = 0;
  let den = 0;
  for (const [x, y] of points) {
    num += (x - mx) * (y - my);
    den += (x - mx) ** 2;
  }
  const result = den ? num / den : 0;
  return Number.isFinite(result) ? result : 0;
}

/** What one reading says on its own. */
export interface Raw {
  state: PaceState;
  basis: Pace["basis"];
  projectedPct: number | null;
  runsOutAt: number | null;
}

/** The state the last of these readings (one cycle, oldest first) points to, from the readings within the lookback. */
export function rawOf(readings: Reading[], lookbackMinutes: number): Raw {
  const { t, pct, resetsAt } = readings.at(-1)!;
  if (pct >= REACHED_PCT) return { state: "reached", basis: "limit", projectedPct: null, runsOutAt: null };
  const early = (): Raw => ({ state: pct >= FALLBACK_PCT ? "runsOut" : "lasts", basis: "early", projectedPct: null, runsOutAt: null });
  const recent = readings.filter((r) => r.t <= t && r.t >= t - lookbackMinutes * MINUTE);
  const spanMinutes = (t - recent[0]!.t) / MINUTE;
  if (recent.length < MIN_READINGS || spanMinutes < MIN_SPAN_MINUTES) return early();
  const perMinute = slope(recent.map((r) => [(r.t - t) / MINUTE, r.pct]));
  if (perMinute <= 0) return { state: "lasts", basis: "pace", projectedPct: pct, runsOutAt: null };
  const projectedPct = pct + perMinute * ((resetsAt - t) / MINUTE);
  if (!Number.isFinite(projectedPct)) return early();
  if (projectedPct < REACHED_PCT) return { state: "lasts", basis: "pace", projectedPct, runsOutAt: null };
  const runsOutAt = t + ((REACHED_PCT - pct) / perMinute) * MINUTE;
  return { state: "runsOut", basis: "pace", projectedPct, runsOutAt: Number.isFinite(runsOutAt) ? runsOutAt : null };
}

/**
 * The decision after one more reading:
 * - the first reading sets the state;
 * - a reached limit applies at once, without hysteresis;
 * - a change between lasts and runsOut needs two consecutive readings that agree;
 * - while the state is runsOut, it keeps the latest run-out time it rested on,
 *   so a pending slowdown can still say when the limit runs out.
 */
export function decide(previous: Decision | null, raw: Raw, t: number): Decision {
  let state: PaceState;
  if (!previous) state = raw.state;
  else if (raw.state === "reached") state = "reached";
  else if (raw.state !== previous.state && previous.raw === raw.state) state = raw.state;
  else state = previous.state;
  const runsOutAt = state !== "runsOut" ? null
    : raw.state === "runsOut" ? raw.runsOutAt
    : previous?.state === "runsOut" ? previous.runsOutAt : null;
  return { t, state, raw: raw.state, runsOutAt };
}

/** The decision after each reading in turn, for readings saved without one. */
function replay(readings: Reading[], lookbackMinutes: number): Decision | null {
  let decision: Decision | null = null;
  for (let i = 0; i < readings.length; i++) {
    decision = decide(decision, rawOf(readings.slice(0, i + 1), lookbackMinutes), readings[i]!.t);
  }
  return decision;
}

function paceFrom(raw: Raw, decision: Decision): Pace {
  const pending = raw.state !== decision.state && raw.state !== "reached" ? raw.state : null;
  return {
    state: decision.state,
    basis: raw.basis,
    projectedPct: raw.projectedPct,
    runsOutAt: raw.runsOutAt === null ? null : new Date(raw.runsOutAt),
    confirmedRunsOutAt: pending === "lasts" && decision.runsOutAt !== null ? new Date(decision.runsOutAt) : null,
    pending,
  };
}

/**
 * The pace of a window from its readings (oldest first, one reset cycle),
 * replayed reading by reading with `decide`. Returns undefined without readings.
 */
export function paceOf(readings: Reading[], lookbackMinutes: number): Pace | undefined {
  const decision = replay(readings, lookbackMinutes);
  return decision ? paceFrom(rawOf(readings, lookbackMinutes), decision) : undefined;
}

/**
 * A window's entry after one more reading. The saved decision carries the
 * hysteresis forward, so pruning readings (spacing, lookback) never changes
 * it; a new reset cycle starts without one. A reading that is not newer than
 * the entry's latest changes nothing.
 */
export function advance(entry: Entry | undefined, reading: Reading, kind: LimitKind): Entry {
  const lookback = LOOKBACK_MINUTES[kind];
  const readings = entry?.readings ?? [];
  const last = readings.at(-1);
  if (entry && last && reading.t <= last.t) return entry;
  const sameRun = last !== undefined && sameCycle(last.resetsAt, reading.resetsAt);
  const previous = !sameRun ? null : entry?.decision?.t === last.t ? entry.decision : replay(readings, lookback);
  const next = addReading(readings, reading, kind);
  return { readings: next, decision: decide(previous, rawOf(next, lookback), reading.t) };
}

/** Readings dated beyond the clock skew are dropped, as are windows not read for a day. */
function prune(history: History, now: Date): History {
  const latest = now.getTime() + MAX_CLOCK_SKEW_MS;
  const next: History = {};
  for (const [key, entry] of Object.entries(history)) {
    const readings = entry.readings.filter((r) => r.t <= latest);
    const last = readings.at(-1);
    if (!last || last.t < now.getTime() - EXPIRE_AFTER_MS) continue;
    next[key] = { readings, decision: entry.decision?.t === last.t ? entry.decision : null };
  }
  return next;
}

/** The history with every current or old reading of these reports added. */
export function recordReadings(history: History, reports: HarnessReport[], now: Date): History {
  const next = prune(history, now);
  for (const report of reports) {
    if (report.status !== "ok" && report.status !== "stale") continue;
    for (const window of report.windows) {
      const reading = readingOf(report, window, now);
      const kind = limitKind(window.windowMinutes);
      if (!reading || !kind) continue;
      const key = historyKey(report.harness, window.id);
      next[key] = advance(next[key], reading, kind);
    }
  }
  return next;
}

/** Reports with a pace on each window of a current reading that the history can forecast. */
export function attachPace(reports: HarnessReport[], history: History, now: Date): HarnessReport[] {
  return reports.map((report) => {
    if (report.status !== "ok") return report;
    return {
      ...report,
      windows: report.windows.map((window) => {
        const kind = limitKind(window.windowMinutes);
        const reading = readingOf(report, window, now);
        if (!kind || !reading) return window;
        const lookback = LOOKBACK_MINUTES[kind];
        const entry = advance(history[historyKey(report.harness, window.id)], reading, kind);
        if (entry.readings.at(-1)?.t === reading.t && entry.decision?.t === reading.t) {
          return { ...window, pace: paceFrom(rawOf(entry.readings, lookback), entry.decision) };
        }
        // The history holds a newer reading (another run): replay this cycle up to this one.
        const readings = entry.readings.filter((r) => r.t < reading.t && sameCycle(r.resetsAt, reading.resetsAt));
        const pace = paceOf([...readings, reading], lookback);
        return pace ? { ...window, pace } : window;
      }),
    };
  });
}
