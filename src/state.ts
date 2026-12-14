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

export function stateForPct(pct: number): GaugeState {
  return pct >= THRESHOLDS[1] ? "critical" : pct >= THRESHOLDS[0] ? "warn" : "ok";
}

/** Whole percent, rounded down so the number never shows a state it has not reached. */
export function formatPct(pct: number): string {
  return `${Math.floor(pct)}%`;
}

/** Compact age, as the pill shows it: "now", "3m", "2h", "3d". */
export function formatAge(ms: number): string {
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
