import { historyKey, limitKind, LOOKBACK_MINUTES, readingOf, sameCycle, type History, type Reading } from "./history.ts";
import type { HarnessReport, Pace, PaceState } from "./types.ts";

export type { Pace, PaceState };

/** Fewer readings than this, or less data than MIN_SPAN_MINUTES, falls back to the plain %. */
export const MIN_READINGS = 3;
export const MIN_SPAN_MINUTES = 15;
/** The plain-% rule of the early window: attention from 80%. */
export const FALLBACK_PCT = 80;
export const REACHED_PCT = 100;

const MINUTE = 60_000;

/** Least-squares slope of % over minutes; 0 when every reading has the same time. */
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
  return den ? num / den : 0;
}

interface Raw {
  state: PaceState;
  basis: Pace["basis"];
  projectedPct: number | null;
  runsOutAt: number | null;
}

/** The state reading i points to on its own, from the readings up to it within the lookback. */
function rawAt(readings: Reading[], i: number, resetsAt: number, lookbackMinutes: number): Raw {
  const { t, pct } = readings[i]!;
  if (pct >= REACHED_PCT) return { state: "reached", basis: "limit", projectedPct: null, runsOutAt: null };
  const recent = readings.slice(0, i + 1).filter((r) => r.t >= t - lookbackMinutes * MINUTE);
  const spanMinutes = (t - recent[0]!.t) / MINUTE;
  if (recent.length < MIN_READINGS || spanMinutes < MIN_SPAN_MINUTES) {
    return { state: pct >= FALLBACK_PCT ? "runsOut" : "lasts", basis: "early", projectedPct: null, runsOutAt: null };
  }
  const perMinute = slope(recent.map((r) => [(r.t - t) / MINUTE, r.pct]));
  if (perMinute <= 0) return { state: "lasts", basis: "pace", projectedPct: pct, runsOutAt: null };
  const projectedPct = pct + perMinute * ((resetsAt - t) / MINUTE);
  if (projectedPct < REACHED_PCT) return { state: "lasts", basis: "pace", projectedPct, runsOutAt: null };
  return { state: "runsOut", basis: "pace", projectedPct, runsOutAt: t + ((REACHED_PCT - pct) / perMinute) * MINUTE };
}

/**
 * The pace of a window from its readings (oldest first, one reset cycle),
 * replayed reading by reading:
 * - the first reading sets the state;
 * - a reached limit applies at once, without hysteresis;
 * - a change between lasts and runsOut needs two consecutive readings that agree;
 * - while the latest reading disagrees with the state, it is reported as pending.
 * Returns undefined without readings or a reset time: the app then keeps its plain-% rule.
 */
export function paceOf(readings: Reading[], resetsAt: number | null, lookbackMinutes: number): Pace | undefined {
  if (!readings.length || resetsAt === null) return undefined;
  const raws = readings.map((_, i) => rawAt(readings, i, resetsAt, lookbackMinutes));
  let state = raws[0]!.state;
  for (let i = 1; i < raws.length; i++) {
    const raw = raws[i]!.state;
    if (raw === "reached") state = "reached";
    else if (raw !== state && raws[i - 1]!.state === raw) state = raw;
  }
  const last = raws.at(-1)!;
  return {
    state,
    basis: last.basis,
    projectedPct: last.projectedPct,
    runsOutAt: last.runsOutAt === null ? null : new Date(last.runsOutAt),
    pending: last.state !== state && last.state !== "reached" ? last.state : null,
  };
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
        // Only this cycle's readings up to this one; the history may hold a newer one from another run.
        const readings = (history[historyKey(report.harness, window.id)] ?? [])
          .filter((r) => r.t <= reading.t && sameCycle(r.resetsAt, reading.resetsAt));
        if (readings.at(-1)?.t !== reading.t) readings.push(reading);
        const pace = paceOf(readings, reading.resetsAt, LOOKBACK_MINUTES[kind]);
        return pace ? { ...window, pace } : window;
      }),
    };
  });
}
