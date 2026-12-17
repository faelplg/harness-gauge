import { homedir } from "node:os";
import { snapshotPath, type RateLimitSnapshot } from "../../plugins/harness-gauge/hooks/snapshot.ts";
import { readJson } from "../cache.ts";
import { clampPct, InvalidReadingError, invalidReading, pctInRange, UnavailableError, type Adapter, type QuotaWindow } from "../types.ts";

/** Known windows, in display order. Unknown kinds follow, labeled as reported. */
const LABELS: Record<string, string> = {
  five_hour: "5h",
  seven_day: "Week",
  spend_limit: "Spend limit",
};

/** Window lengths in minutes, so the app can tell the 5-hour and weekly limits apart by duration. */
const MINUTES: Record<string, number> = {
  five_hour: 300,
  seven_day: 10080,
};

const ORDER = Object.keys(LABELS);

const rank = (kind: string) => {
  const index = ORDER.indexOf(kind);
  return index === -1 ? ORDER.length : index;
};

export function parseClaude(snapshot: RateLimitSnapshot, now: Date) {
  // A negative % is invalid, not 0% used (AC3). Over 100 stays valid: an exceeded limit, shown as 100%.
  if (snapshot.rateLimits.some((limit) => !Number.isFinite(limit?.percentUsed) || limit.percentUsed < 0)) {
    throw invalidReading();
  }
  // Without its kind a limit cannot be told apart; dropping it could show the
  // other one as the only limit, so the whole reading is unavailable (AC3).
  if (snapshot.rateLimits.some((limit) => typeof limit.kind !== "string" || limit.kind.trim() === "")) {
    throw new InvalidReadingError(
      "The last limit saved doesn't say if it's 5-hour or weekly. Use Claude Code once to refresh it.",
    );
  }
  const windows: QuotaWindow[] = [...snapshot.rateLimits]
    .sort((a, b) => rank(a.kind) - rank(b.kind))
    .map((limit) => {
      const resetsAt = limit.resetsAt ? new Date(limit.resetsAt) : undefined;
      const expired = resetsAt !== undefined && resetsAt <= now;
      return {
        id: limit.kind,
        label: LABELS[limit.kind] ?? limit.kind,
        windowMinutes: MINUTES[limit.kind],
        usedPct: expired ? 0 : clampPct(limit.percentUsed),
        pctOutOfRange: !expired && !pctInRange(limit.percentUsed) ? true : undefined,
        resetsAt: expired ? undefined : resetsAt,
        detail: expired ? "reset since last use" : undefined,
      };
    });
  return {
    status: "ok" as const,
    windows,
    dataAsOf: new Date(snapshot.capturedAt),
    message: "Updates when you use Claude Code.",
  };
}

/**
 * Reads the windows the harness-gauge Claude Code plugin records from the
 * session's own measurements, so no credential or private endpoint is involved.
 */
export const claude: Adapter = {
  harness: "claude",
  name: "Claude Code",
  short: "CC",
  async collect(now) {
    const snapshot = await readJson<RateLimitSnapshot>(snapshotPath(homedir()));
    if (!snapshot) {
      throw new UnavailableError(
        "No Claude Code usage recorded yet. Install the Harness Gauge plugin (harness-gauge@harness-gauge) in Claude Code, then send a message.",
      );
    }
    if (!snapshot.rateLimits?.length) {
      throw new UnavailableError("Claude Code reports no plan limits. They exist only on Pro and Max plans.");
    }
    return parseClaude(snapshot, now);
  },
};
