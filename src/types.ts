export type HarnessId = "copilot" | "codex" | "claude" | "antigravity" | "cursor";

export interface QuotaWindow {
  id: string;
  label: string;
  /** Length of the window in minutes (300 for 5 hours, 10080 for a week), when known. The app tells windows apart by this. */
  windowMinutes?: number;
  /** 0-100, already clamped; null when the source has no limit. */
  usedPct: number | null;
  /**
   * The source reported a % outside 0-100, so usedPct is only its clamped
   * value: shown, but never recorded as a reading for the pace forecast.
   */
  pctOutOfRange?: boolean;
  /** Prepaid credit balance: exclude from the headline and alerts; use neutral row colors. */
  creditBalance?: boolean;
  resetsAt?: Date;
  detail?: string;
  /** The pace forecast, from the collector's reading history (src/pace.ts). */
  pace?: Pace;
}

export type PaceState = "lasts" | "runsOut" | "reached";

/**
 * The forecast of one window, attached by the collector. The app prefers it
 * over its plain-% rule.
 */
export interface Pace {
  /** The state shown, after hysteresis. */
  state: PaceState;
  /** pace: least-squares projection; early: too few readings, plain % (attention from 80); limit: 100% used. */
  basis: "pace" | "early" | "limit";
  /** Projected % at reset, uncapped (only the end mark uses values over 100); null when early or limit. */
  projectedPct: number | null;
  /** When the latest reading's projection reaches 100%, when it does so before reset; null otherwise. */
  runsOutAt: Date | null;
  /**
   * While a slowdown is pending (state runsOut, pending lasts): the run-out
   * time the confirmed state rested on, so the attention it still shows keeps
   * its time. Null otherwise, or when that state had no estimate (early window).
   */
  confirmedRunsOutAt: Date | null;
  /** The state the latest reading points to, while it waits for a second agreeing reading. */
  pending: "lasts" | "runsOut" | null;
}

/**
 * unavailable: nothing to read yet (no usage recorded, no plan limits).
 * invalid: the source has a reading, but it cannot be used (a bad %, a limit
 * without a kind, a bad time). The app shows it as an error, never as empty.
 */
export type ReportStatus = "ok" | "stale" | "unavailable" | "invalid" | "error";

export interface HarnessReport {
  harness: HarnessId;
  name: string;
  short: string;
  status: ReportStatus;
  plan?: string;
  windows: QuotaWindow[];
  /** Actionable explanation when status is not "ok", or a caveat when it is. */
  message?: string;
  /** When the underlying data was produced, if older than the fetch itself. */
  dataAsOf?: Date;
  /** When the collector finished a successful read, used when dataAsOf is absent. */
  readAt?: Date;
  /** Compact age of a stale reading, such as "6h" or "2d". */
  staleAge?: string;
  /** Set on an "error" report when the source did not answer in time, so the app can say so without reading the message. */
  timedOut?: true;
}

export interface CollectOptions {
  /** Set for manual refreshes. Current adapters always read their source directly. */
  force?: boolean;
}

export interface Adapter {
  harness: HarnessId;
  name: string;
  short: string;
  collect(now: Date, options: CollectOptions): Promise<Omit<HarnessReport, "harness" | "name" | "short">>;
}

/** Thrown for expected, user-fixable conditions; the message is shown as is. */
export class UnavailableError extends Error {}

/** Thrown when the source has a reading the collector cannot use; reported as status "invalid". */
export class InvalidReadingError extends UnavailableError {}

/**
 * The cause the app shows for an invalid reading (design §4.7). It sits under
 * the tool's name, so it does not repeat it.
 */
export function invalidReading(): InvalidReadingError {
  return new InvalidReadingError("The last reading couldn't be understood.");
}

/** Whether a source's % is a real reading in 0-100, before any clamping. */
export function pctInRange(n: number): boolean {
  return Number.isFinite(n) && n >= 0 && n <= 100;
}

export function clampPct(n: number): number {
  if (!Number.isFinite(n)) return 0;
  return Math.min(100, Math.max(0, n));
}

export function worstPct(report: HarnessReport): number | undefined {
  if (report.status !== "ok" || report.windows.length === 0) return undefined;
  const percentages = report.windows.filter((w) => !w.creditBalance)
    .flatMap((w) => w.usedPct === null ? [] : [w.usedPct]);
  return percentages.length ? Math.max(...percentages) : undefined;
}
