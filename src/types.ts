export type HarnessId = "copilot" | "codex" | "claude" | "antigravity" | "cursor";

export interface QuotaWindow {
  id: string;
  label: string;
  /** Length of the window in minutes (300 for 5 hours, 10080 for a week), when known. The app tells windows apart by this. */
  windowMinutes?: number;
  /** 0-100, already clamped; null when the source has no limit. */
  usedPct: number | null;
  /** Prepaid credit balance: exclude from the headline and alerts; use neutral row colors. */
  creditBalance?: boolean;
  resetsAt?: Date;
  detail?: string;
}

export type ReportStatus = "ok" | "stale" | "unavailable" | "error";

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
  /** Compact age of a stale reading, such as "6h" or "2d". */
  staleAge?: string;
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
