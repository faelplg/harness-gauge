import { worstPct, type HarnessReport } from "./types.ts";

/** Warn and critical thresholds, in %. Mirrored by GaugeState in app/Sources/QuotaPill/Gauge.swift. */
export const THRESHOLDS = [80, 95] as const;

/**
 * Four reading states. "stale" also covers unknown readings: unavailable,
 * failed, or without a percentage.
 */
export type GaugeState = "ok" | "warn" | "critical" | "stale";

export const GLYPHS: Record<GaugeState, string> = {
  ok: "✓",
  warn: "▲",
  critical: "■",
  stale: "○",
};

/**
 * Summary order, least to most urgent. A known critical or warn reading
 * outranks an unknown one, and an unknown reading outranks OK because the
 * pill cannot claim everything is fine while one source is blind.
 */
const RANK: GaugeState[] = ["ok", "stale", "warn", "critical"];

export function stateForPct(pct: number): GaugeState {
  return pct >= THRESHOLDS[1] ? "critical" : pct >= THRESHOLDS[0] ? "warn" : "ok";
}

export function reportState(report: HarnessReport): GaugeState {
  const pct = worstPct(report);
  return pct === undefined ? "stale" : stateForPct(pct);
}

export function worstState(states: GaugeState[]): GaugeState {
  if (states.length === 0) return "stale";
  return states.reduce((worst, s) => (RANK.indexOf(s) > RANK.indexOf(worst) ? s : worst));
}

/** Whole percent, rounded down so the number never shows a state it has not reached. */
export function formatPct(pct: number): string {
  return `${Math.floor(pct)}%`;
}

/** Compact data age: "now", "3m", "2h", "3d". */
export function compactAge(ms: number): string {
  const minutes = Math.floor(Math.max(0, ms) / 60_000);
  if (minutes < 1) return "now";
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  return hours < 24 ? `${hours}h` : `${Math.floor(hours / 24)}d`;
}

/** Time until a reset: "45m", "2h 10m", "3d 4h". */
export function formatDuration(ms: number): string {
  const minutes = Math.floor(Math.max(0, ms) / 60_000);
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ${minutes % 60}m`;
  return `${Math.floor(hours / 24)}d ${hours % 24}h`;
}

/** The text after the state glyph, such as "62% · 3m", "stale · 3d", "–" or "!". */
export function rowText(report: HarnessReport, now: Date): string {
  if (report.status === "error") return "!";
  if (report.status === "stale") {
    const age = report.dataAsOf ? compactAge(now.getTime() - report.dataAsOf.getTime()) : report.staleAge;
    return age ? `stale · ${age}` : "stale";
  }
  const pct = worstPct(report);
  if (pct === undefined) return "–";
  const asOf = report.dataAsOf ?? now;
  return `${formatPct(pct)} · ${compactAge(now.getTime() - asOf.getTime())}`;
}

/** Follows https://no-color.org: any non-empty NO_COLOR disables colour. */
export function colorEnabled(env: Record<string, string | undefined>, isTTY: boolean): boolean {
  return isTTY && !env.NO_COLOR;
}

const ANSI: Record<GaugeState, string> = {
  ok: "\x1b[36m",
  warn: "\x1b[33m",
  critical: "\x1b[31m",
  stale: "\x1b[2m",
};

/**
 * Human-readable report, one line per harness, headed by the worst state.
 * The glyph and the state word carry the meaning; colour only repeats it.
 */
export function formatText(reports: HarnessReport[], now: Date, color: boolean): string {
  const paint = (state: GaugeState, text: string) => (color ? `${ANSI[state]}${text}\x1b[0m` : text);
  const label = (state: GaugeState) => paint(state, `${GLYPHS[state]} ${state.padEnd(8)}`);
  const states = reports.map(reportState);
  const width = Math.max(0, ...reports.map((r) => r.name.length));
  const lines = [`${label(worstState(states))} overall`];
  reports.forEach((report, i) => {
    const note = report.status === "ok" || !report.message ? "" : ` - ${report.message}`;
    lines.push(`${label(states[i]!)} ${report.name.padEnd(width)}  ${rowText(report, now)}${note}`);
  });
  return lines.join("\n") + "\n";
}
