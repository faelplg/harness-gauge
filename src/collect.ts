import { antigravity } from "./adapters/antigravity.ts";
import { claude } from "./adapters/claude.ts";
import { codex } from "./adapters/codex.ts";
import { copilot } from "./adapters/copilot.ts";
import { cursor } from "./adapters/cursor.ts";
import { UnavailableError, type Adapter, type CollectOptions, type HarnessId, type HarnessReport } from "./types.ts";

export const adapters: Adapter[] = [copilot, codex, claude, antigravity, cursor];

const TIMEOUT_MS = 12_000;
const STALE_AFTER_HOURS = 1;

async function run(adapter: Adapter, now: Date, options: CollectOptions): Promise<HarnessReport> {
  const base = { harness: adapter.harness, name: adapter.name, short: adapter.short };
  try {
    const timeout = new Promise<never>((_, reject) =>
      setTimeout(() => reject(new Error("Query timed out.")), TIMEOUT_MS).unref(),
    );
    const report = await Promise.race([adapter.collect(now, options), timeout]);
    if (report.status === "ok" && report.dataAsOf) {
      const ageHours = (now.getTime() - report.dataAsOf.getTime()) / (60 * 60 * 1000);
      if (!Number.isFinite(ageHours)) {
        throw new UnavailableError(`The recorded ${adapter.name} usage has an invalid timestamp.`);
      }
      if (ageHours >= STALE_AFTER_HOURS) {
        const age = ageHours < 24 ? `${Math.floor(ageHours)}h` : `${Math.floor(ageHours / 24)}d`;
        return { ...base, ...report, status: "stale", message: `Stale (${age} old)` };
      }
    }
    return { ...base, ...report };
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return {
      ...base,
      status: err instanceof UnavailableError ? "unavailable" : "error",
      windows: [],
      message,
    };
  }
}

export function collectAll(
  now = new Date(),
  { only, ...options }: CollectOptions & { only?: HarnessId[] } = {},
): Promise<HarnessReport[]> {
  const selected = only ? adapters.filter((a) => only.includes(a.harness)) : adapters;
  return Promise.all(selected.map((a) => run(a, now, options)));
}
