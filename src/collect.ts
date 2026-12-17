import { claude } from "./adapters/claude.ts";
import { codex } from "./adapters/codex.ts";
import { updateHistoryFile } from "./history.ts";
import { attachPace, recordReadings } from "./pace.ts";
import { formatAge } from "./state.ts";
import { InvalidReadingError, invalidReading, UnavailableError, type Adapter, type CollectOptions, type HarnessId, type HarnessReport } from "./types.ts";

/**
 * The v1 build collects only Claude Code and Codex, in menu bar order. The Copilot,
 * Antigravity and Cursor adapters stay in src/adapters/ for v1.1 but are not
 * collected, so they read nothing.
 */
export const adapters: Adapter[] = [claude, codex];

const TIMEOUT_MS = 12_000;
/** A reading counts as old after more than 30 minutes without a new one. Mirrored by Status.staleAfter in the app. */
export const STALE_AFTER_MINUTES = 30;

/** Whether a reading of this age is old: more than STALE_AFTER_MINUTES, so exactly 30 minutes is still current. */
export function isStale(ageMs: number): boolean {
  return ageMs > STALE_AFTER_MINUTES * 60_000;
}

class TimeoutError extends Error {}

/**
 * Runs one adapter into a report. A failure never throws: it becomes an
 * "invalid", "unavailable" or "error" report, and an error from a source that
 * did not answer within `timeoutMs` is marked `timedOut`.
 */
export async function runAdapter(
  adapter: Adapter,
  now: Date,
  options: CollectOptions,
  timeoutMs = TIMEOUT_MS,
): Promise<HarnessReport> {
  const base = { harness: adapter.harness, name: adapter.name, short: adapter.short };
  try {
    const timeout = new Promise<never>((_, reject) =>
      setTimeout(() => reject(new TimeoutError("Query timed out.")), timeoutMs).unref(),
    );
    const report = await Promise.race([adapter.collect(now, options), timeout]);
    if (report.status === "ok" && report.dataAsOf) {
      const ageMs = now.getTime() - report.dataAsOf.getTime();
      if (!Number.isFinite(ageMs)) {
        throw invalidReading();
      }
      if (isStale(ageMs)) {
        return { ...base, ...report, status: "stale", staleAge: formatAge(ageMs) };
      }
    }
    return { ...base, ...report };
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return {
      ...base,
      status: err instanceof InvalidReadingError ? "invalid" : err instanceof UnavailableError ? "unavailable" : "error",
      windows: [],
      message,
      ...(err instanceof TimeoutError ? { timedOut: true as const } : {}),
    };
  }
}

export function collectAll(
  now = new Date(),
  { only, ...options }: CollectOptions & { only?: HarnessId[] } = {},
): Promise<HarnessReport[]> {
  const selected = only ? adapters.filter((a) => only.includes(a.harness)) : adapters;
  return Promise.all(selected.map((a) => runAdapter(a, now, options)));
}

/**
 * Collects, adds the readings to the history and attaches each window's pace.
 * A partial run (only) reads the history and adds its reading in memory, but
 * only a full run writes it. If the history cannot be read or written, the
 * forecast uses what this run has in memory and the collection goes on.
 */
export async function collectWithPace(
  now = new Date(),
  options: CollectOptions & { only?: HarnessId[]; historyPath?: string; onHistoryError?: (error: unknown) => void } = {},
  collect: typeof collectAll = collectAll,
): Promise<HarnessReport[]> {
  const { historyPath, onHistoryError, ...rest } = options;
  const reports = await collect(now, rest);
  const history = await updateHistoryFile((saved) => recordReadings(saved, reports, now), {
    partial: rest.only !== undefined,
    path: historyPath,
    onError: onHistoryError,
  });
  return attachPace(reports, history, now);
}
