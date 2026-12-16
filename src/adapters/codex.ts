import { readdir, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { clampPct, invalidReading, pctInRange, UnavailableError, type Adapter, type QuotaWindow } from "../types.ts";

interface RawWindow {
  used_percent?: unknown;
  window_minutes?: unknown;
  resets_at?: number;
}

interface RateLimits {
  primary?: RawWindow | null;
  secondary?: RawWindow | null;
  plan_type?: string | null;
}

export interface CodexSnapshot {
  timestamp: Date;
  rateLimits: RateLimits;
}

export function windowLabel(value: unknown): string {
  const minutes = windowMinutes(value);
  if (!minutes) return "Window";
  if (minutes === 10080) return "Week";
  if (minutes % 1440 === 0) return `${minutes / 1440}d`;
  if (minutes % 60 === 0) return `${minutes / 60}h`;
  return `${minutes}min`;
}

/** The window length only when it is a positive whole number of minutes; anything else is omitted. */
export function windowMinutes(value: unknown): number | undefined {
  return typeof value === "number" && Number.isInteger(value) && value > 0 ? value : undefined;
}

/** Returns the last token_count event that carries rate limits, scanning from the end. */
export function findLatestSnapshot(jsonl: string): CodexSnapshot | undefined {
  let end = jsonl.length;
  while (end > 0) {
    const start = jsonl.lastIndexOf("\n", end - 1) + 1;
    const line = jsonl.slice(start, end);
    end = start - 1;
    if (!line.includes('"rate_limits"')) continue;
    try {
      const event = JSON.parse(line);
      const rl = event?.payload?.rate_limits;
      if (rl && (rl.primary || rl.secondary)) {
        return { timestamp: new Date(event.timestamp), rateLimits: rl };
      }
    } catch {
      // A partially written last line is expected while Codex is running.
    }
  }
  return undefined;
}

export function parseCodex(snapshot: CodexSnapshot, now: Date) {
  const windows: QuotaWindow[] = [];
  for (const [id, raw] of Object.entries({
    primary: snapshot.rateLimits.primary,
    secondary: snapshot.rateLimits.secondary,
  })) {
    if (!raw) continue;
    const usedPct = raw.used_percent;
    // A negative % is invalid, not 0% used (AC3). Over 100 stays valid: an exceeded limit, shown as 100%.
    if (typeof usedPct !== "number" || !Number.isFinite(usedPct) || usedPct < 0) {
      throw invalidReading();
    }
    // A present length must be a positive whole number. Read as "unknown", a malformed one
    // could leave the other window shown as current and alone (AC3). Absent or null is unknown.
    if (raw.window_minutes != null && windowMinutes(raw.window_minutes) === undefined) {
      throw invalidReading();
    }
    const resetsAt = raw.resets_at ? new Date(raw.resets_at * 1000) : undefined;
    const expired = resetsAt !== undefined && resetsAt <= now;
    windows.push({
      id,
      label: windowLabel(raw.window_minutes),
      windowMinutes: windowMinutes(raw.window_minutes),
      usedPct: expired ? 0 : clampPct(usedPct),
      pctOutOfRange: !expired && !pctInRange(usedPct) ? true : undefined,
      resetsAt: expired ? undefined : resetsAt,
      detail: expired ? "reset since last use" : undefined,
    });
  }
  const plan = snapshot.rateLimits.plan_type ?? undefined;
  return {
    status: "ok" as const,
    plan: plan ? plan[0]!.toUpperCase() + plan.slice(1) : undefined,
    windows,
    dataAsOf: snapshot.timestamp,
    message: "Updates when you use Codex.",
  };
}

async function listSessionFiles(dir: string, since: number): Promise<{ path: string; mtime: number }[]> {
  let entries: string[];
  try {
    entries = await readdir(dir, { recursive: true });
  } catch {
    return [];
  }
  const files = await Promise.all(
    entries
      .filter((e) => e.endsWith(".jsonl"))
      .map(async (e) => {
        const path = join(dir, e);
        const s = await stat(path).catch(() => undefined);
        return s && s.mtimeMs >= since ? { path, mtime: s.mtimeMs } : undefined;
      }),
  );
  return files.filter((f) => f !== undefined).sort((a, b) => b.mtime - a.mtime);
}

export const codex: Adapter = {
  harness: "codex",
  name: "Codex",
  short: "CX",
  async collect(now) {
    const home = process.env.CODEX_HOME || join(homedir(), ".codex");
    // The weekly window bounds how old a snapshot can be and still matter.
    const since = now.getTime() - 8 * 24 * 3600 * 1000;
    const files = await listSessionFiles(join(home, "sessions"), since);
    for (const file of files.slice(0, 20)) {
      const snapshot = findLatestSnapshot(await Bun.file(file.path).text());
      if (snapshot) return parseCodex(snapshot, now);
    }
    throw new UnavailableError("No Codex session in the last 8 days. Use Codex once to record one.");
  },
};
