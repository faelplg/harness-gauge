// Renders the Harness Gauge captures (AC-G18) from fictional fixture readings, never from real usage data.
// Usage: bun scripts/render-captures.ts <out-dir> [--scratch-path <swift build dir>]
import { mkdir } from "node:fs/promises";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { formatAlert } from "../src/alerts.ts";
import type { HarnessReport } from "../src/types.ts";

const { values, positionals } = parseArgs({
  args: Bun.argv.slice(2),
  options: { "scratch-path": { type: "string" } },
  allowPositionals: true,
});
if (positionals.length !== 1) {
  console.error("Usage: bun scripts/render-captures.ts <out-dir> [--scratch-path <swift build dir>]");
  process.exit(2);
}
const outDir = resolve(positionals[0]!);
const root = join(import.meta.dir, "..");

const now = new Date("2026-12-14T12:00:00Z");
const minutesAgo = (m: number) => new Date(now.getTime() - m * 60_000);
const inMinutes = (m: number) => new Date(now.getTime() + m * 60_000);

type Window = HarnessReport["windows"][number];
/** A window as the collector reports it, told apart by its length in minutes. */
const fiveHour = (id: string, usedPct: number, resetIn: number): Window =>
  ({ id, label: "5h", windowMinutes: 300, usedPct, resetsAt: inMinutes(resetIn) });
const weekly = (id: string, usedPct: number, resetIn: number): Window =>
  ({ id, label: "Week", windowMinutes: 10080, usedPct, resetsAt: inMinutes(resetIn) });

const claude = (windows: Window[], over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "claude", name: "Claude Code", short: "CC", status: "ok", windows, dataAsOf: minutesAgo(1), ...over,
});
const codex = (windows: Window[], over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "codex", name: "Codex", short: "CX", status: "ok", windows, dataAsOf: minutesAgo(2), ...over,
});
const claudeOK = claude([fiveHour("five_hour", 30, 190), weekly("seven_day", 36, 3120)]);
const codexOK = codex([fiveHour("primary", 16, 260), weekly("secondary", 22, 7320)]);

// The prototype's fixtures, on the plain-% rule of slice 3a (from 80% runs out, 100% reached).
const scenarios = [
  { name: "all-ok", reports: [claudeOK, codexOK] },
  { name: "attention", reports: [claude([fiveHour("five_hour", 85, 130), weekly("seven_day", 52, 3120)]), codexOK] },
  { name: "codex-done", reports: [claudeOK, codex([fiveHour("primary", 100, 65), weekly("secondary", 61, 7320)], { dataAsOf: minutesAgo(1) })] },
  { name: "weekly-attention", reports: [claude([fiveHour("five_hour", 30, 200), weekly("seven_day", 84, 3120)]), codexOK] },
  { name: "codex-weekly-only", reports: [claudeOK, codex([weekly("primary", 22, 7320)])] },
  { name: "low", reports: [claude([fiveHour("five_hour", 3, 296), weekly("seven_day", 36, 3120)], { dataAsOf: minutesAgo(2) }), codex([fiveHour("primary", 6, 290), weekly("secondary", 22, 7320)], { dataAsOf: minutesAgo(1) })] },
  { name: "both-reached", reports: [claude([fiveHour("five_hour", 100, 45), weekly("seven_day", 70, 3120)]), codex([fiveHour("primary", 100, 65), weekly("secondary", 61, 7320)], { dataAsOf: minutesAgo(1) })] },
  { name: "extremes", reports: [claude([fiveHour("five_hour", 100, 299), weekly("seven_day", 100, 8640)]), codex([fiveHour("primary", 0, 300), weekly("secondary", 99, 10020)], { dataAsOf: minutesAgo(1) })] },
  { name: "over-100-input", reports: [claude([fiveHour("five_hour", 112.5, 120), weekly("seven_day", 140, 3000)]), codexOK] },
  { name: "stale", reports: [claudeOK, codex([fiveHour("primary", 62, 0), weekly("secondary", 44, 3000)], { status: "stale", dataAsOf: minutesAgo(3 * 24 * 60), staleAge: "3d" })] },
  { name: "error", reports: [claudeOK, codex([], { status: "error", message: "Couldn't read the Codex session log.", dataAsOf: undefined })], lastAttempt: minutesAgo(1) },
  { name: "loading", reports: [], loading: true },
  { name: "empty", reports: [
    claude([], { status: "unavailable", dataAsOf: undefined, message: "No Claude Code usage recorded yet. Install the quota-pill plugin in Claude Code and send a message." }),
    codex([], { status: "unavailable", dataAsOf: undefined, message: "No Codex session in the last 8 days. Use Codex once to record one." }),
  ] },
].map((s) => ({ lastUpdated: s.loading ? undefined : minutesAgo(1), ...s }));
const notification = formatAlert("Claude Code", 82, inMinutes(130), now);

await mkdir(outDir, { recursive: true });
const fixture = join(outDir, "captures-fixture.json");
await Bun.write(fixture, JSON.stringify({ now, scenarios, notification }, null, 2));

const scratch = values["scratch-path"] ? ["--scratch-path", resolve(values["scratch-path"])] : [];
const build = ["swift", "build", "--package-path", join(root, "app"), ...scratch];
if ((await Bun.spawn(build, { stdout: "inherit", stderr: "inherit" }).exited) !== 0) process.exit(1);
const binPath = (await new Response(Bun.spawn([...build, "--show-bin-path"], { stdout: "pipe" }).stdout).text()).trim();

const render = Bun.spawn([join(binPath, "QuotaPill"), "--render-captures", outDir, "--fixture", fixture], {
  stdout: "inherit",
  stderr: "inherit",
});
process.exit(await render.exited);
