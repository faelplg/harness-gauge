// Renders the Harness Gauge captures (AC-G18) from fictional fixture readings, never from real usage data.
// Each fixture's pace comes from the real src/history.ts and src/pace.ts, fed the prototype's reading histories.
// Usage: bun scripts/render-captures.ts <out-dir> [--scratch-path <swift build dir>]
import { mkdir } from "node:fs/promises";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { formatAlert } from "../src/alerts.ts";
import type { History } from "../src/history.ts";
import { attachPace, recordReadings } from "../src/pace.ts";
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
type Points = Array<[minutes: number, pct: number]>;
/** A window and its recent readings ([minutes from now, %], oldest first), told apart by its length in minutes. */
interface Hist { id: string; minutes: number; resetIn: number; points: Points }
const fiveHour = (id: string, resetIn: number, points: Points): Hist => ({ id, minutes: 300, resetIn, points });
const weekly = (id: string, resetIn: number, points: Points): Hist => ({ id, minutes: 10080, resetIn, points });

const window = (h: Hist, pct: number): Window =>
  ({ id: h.id, label: h.minutes === 300 ? "5h" : "Week", windowMinutes: h.minutes, usedPct: pct, resetsAt: inMinutes(h.resetIn) });
const base = (harness: "claude" | "codex"): Omit<HarnessReport, "windows"> =>
  harness === "claude"
    ? { harness, name: "Claude Code", short: "CC", status: "ok" }
    : { harness, name: "Codex", short: "CX", status: "ok" };

/**
 * A current report whose pace comes from the real collector path: every
 * earlier reading goes through recordReadings in time order, then attachPace
 * runs on the latest one, exactly as full runs of src/cli.ts would.
 */
function paced(harness: "claude" | "codex", windows: Hist[]): HarnessReport {
  const times = [...new Set(windows.flatMap((w) => w.points.map(([m]) => m)))].sort((a, b) => a - b);
  let history: History = {};
  let report: HarnessReport | undefined;
  for (const m of times) {
    const at = minutesAgo(-m);
    report = {
      ...base(harness), dataAsOf: at,
      windows: windows.flatMap((w) => w.points.filter(([t]) => t === m).map(([, pct]) => window(w, pct))),
    };
    history = recordReadings(history, [report], at);
  }
  const latest = minutesAgo(-times.at(-1)!);
  const current: HarnessReport = { ...base(harness), dataAsOf: latest, windows: windows.map((w) => window(w, w.points.at(-1)![1])) };
  return attachPace([current], history, now)[0]!;
}

// The prototype's fictional fixtures (ux-prototypes harness-gauge-v2/index.html), with their reading histories.
const claudeOK = paced("claude", [fiveHour("five_hour", 190, [[-40, 22], [-30, 24], [-20, 26], [-10, 28], [-1, 30]]), weekly("seven_day", 3120, [[-1200, 33], [-800, 34], [-400, 35], [-1, 36]])]);
const codexOK = paced("codex", [fiveHour("primary", 260, [[-45, 10], [-30, 12], [-15, 14], [-2, 16]]), weekly("secondary", 7320, [[-1300, 18], [-600, 20], [-2, 22]])]);
const plain = (harness: "claude" | "codex", windows: Window[], over: Partial<HarnessReport>): HarnessReport =>
  ({ ...base(harness), windows, ...over });

const scenarios = [
  { name: "all-ok", reports: [claudeOK, codexOK] },
  { name: "pace-attention", reports: [paced("claude", [fiveHour("five_hour", 130, [[-40, 17.4], [-30, 24.3], [-20, 31.2], [-10, 38.1], [-1, 45]]), weekly("seven_day", 3120, [[-1200, 46], [-800, 48], [-400, 50], [-1, 52]])]), codexOK] },
  { name: "codex-done", reports: [claudeOK, paced("codex", [fiveHour("primary", 65, [[-40, 88], [-30, 93], [-20, 97], [-10, 100], [-1, 100]]), weekly("secondary", 7320, [[-1300, 55], [-600, 58], [-1, 61]])])] },
  { name: "weekly-attention", reports: [paced("claude", [fiveHour("five_hour", 200, [[-40, 22], [-30, 24], [-20, 26], [-10, 28], [-1, 30]]), weekly("seven_day", 3120, [[-1200, 60], [-900, 64.5], [-600, 69], [-300, 73.5], [-1, 78]])]), codexOK] },
  { name: "codex-weekly-only", reports: [claudeOK, paced("codex", [weekly("primary", 7320, [[-1300, 18], [-600, 20], [-2, 22]])])] },
  { name: "early-window", reports: [paced("claude", [fiveHour("five_hour", 296, [[-2, 3]]), weekly("seven_day", 3120, [[-1200, 33], [-800, 34], [-400, 35], [-2, 36]])]), paced("codex", [fiveHour("primary", 290, [[-9, 4], [-1, 6]]), weekly("secondary", 7320, [[-1300, 18], [-600, 20], [-1, 22]])])] },
  { name: "hysteresis", reports: [paced("claude", [fiveHour("five_hour", 150, [[-50, 30], [-40, 31], [-30, 32], [-20, 33], [-10, 34], [-1, 58]]), weekly("seven_day", 3120, [[-1200, 33], [-800, 34], [-400, 35], [-1, 40]])]), codexOK] },
  { name: "both-reached", reports: [paced("claude", [fiveHour("five_hour", 45, [[-30, 90], [-20, 96], [-10, 100], [-1, 100]]), weekly("seven_day", 3120, [[-1200, 62], [-600, 66], [-1, 70]])]), paced("codex", [fiveHour("primary", 65, [[-40, 88], [-30, 93], [-20, 97], [-10, 100], [-1, 100]]), weekly("secondary", 7320, [[-1300, 55], [-600, 58], [-1, 61]])])] },
  { name: "extremes", reports: [paced("claude", [fiveHour("five_hour", 299, [[-30, 96], [-20, 99], [-10, 100], [-1, 100]]), weekly("seven_day", 8640, [[-1300, 97], [-600, 99], [-1, 100]])]), paced("codex", [fiveHour("primary", 300, [[-50, 0], [-25, 0], [-1, 0]]), weekly("secondary", 10020, [[-1300, 98], [-600, 98.5], [-1, 99]])])] },
  { name: "over-100-input", reports: [paced("claude", [fiveHour("five_hour", 120, [[-30, 90], [-15, 101], [-1, 112.5]]), weekly("seven_day", 3000, [[-1200, 120], [-1, 140]])]), codexOK] },
  { name: "stale", reports: [claudeOK, plain("codex", [window(fiveHour("primary", 0, []), 62), window(weekly("secondary", 3000, []), 44)], { status: "stale", dataAsOf: minutesAgo(3 * 24 * 60), staleAge: "3d" })] },
  { name: "error", reports: [claudeOK, plain("codex", [], { status: "error", message: "EACCES: permission denied" })], lastReadings: { claude: minutesAgo(1), codex: minutesAgo(2 * 60) } },
  { name: "codex-not-found", reports: [claudeOK, plain("codex", [], { status: "unavailable", message: "No Codex session in the last 8 days. Use Codex once to record one." })], lastReadings: { claude: minutesAgo(1) } },
  { name: "timeout", reports: [claudeOK, plain("codex", [], { status: "error", message: "Query timed out.", timedOut: true })], lastReadings: { claude: minutesAgo(1), codex: minutesAgo(2 * 60) } },
  // Slice 1 of #34 (AC22, AC23, AC25), for the design review:
  // (i) Claude Code old data, with its age.
  { name: "claude-old", reports: [plain("claude", [window(fiveHour("five_hour", 0, []), 40), window(weekly("seven_day", 3000, []), 55)], { status: "stale", dataAsOf: minutesAgo(3 * 24 * 60), staleAge: "3d" }), codexOK] },
  // (ii) An invalid Claude Code value, as the collector reports it: the error state, never 0% and never empty.
  { name: "invalid-value", reports: [plain("claude", [], { status: "invalid", message: "The last reading couldn't be understood." }), codexOK], lastReadings: { claude: minutesAgo(2 * 60), codex: minutesAgo(2) } },
  // A Claude Code limit without its kind: the error state with its own cause.
  { name: "claude-no-kind", reports: [plain("claude", [], { status: "invalid", message: "The last limit saved doesn't say if it's 5-hour or weekly. Use Claude Code once to refresh it." }), codexOK] },
  // (iii) The whole check failed after readings were shown: only the header says so; each tool keeps
  // its last good reading by its age (design §4.7), here Claude Code fresh and Codex old.
  { name: "collector-failure", reports: [claudeOK, plain("codex", [window(fiveHour("primary", 0, []), 62), window(weekly("secondary", 3000, []), 44)], { status: "stale", dataAsOf: minutesAgo(3 * 24 * 60), staleAge: "3d" })], failure: "The collector exited with code 1.", lastReadings: { claude: minutesAgo(1), codex: minutesAgo(3 * 24 * 60) } },
  // The whole check failed before any good reading: "No reading yet" per tool.
  { name: "collector-failure-first", reports: [], failure: "bun not found. Install it with: brew install bun" },
  { name: "loading", reports: [], loading: true },
  { name: "empty", reports: [
    plain("claude", [], { status: "unavailable", message: "No Claude Code usage recorded yet. Install the quota-pill plugin in Claude Code and send a message." }),
    plain("codex", [], { status: "unavailable", message: "No Codex session in the last 8 days. Use Codex once to record one." }),
  ] },
].map((s) => ({ lastAttempt: s.loading ? undefined : minutesAgo(1), ...s }));

// The pace of every window, from src/pace.ts, before the app draws it.
console.log("## Pace per window (src/pace.ts on the fixture histories)\n");
console.log("| fixture | tool | window | % | state | basis | projected | runs out in | pending |");
console.log("| --- | --- | --- | --- | --- | --- | --- | --- | --- |");
for (const s of scenarios) {
  for (const r of s.reports) {
    for (const w of r.windows) {
      const p = w.pace;
      const runsOut = p?.runsOutAt ? `${((p.runsOutAt.getTime() - now.getTime()) / 60_000).toFixed(2)} min` : "-";
      console.log(`| ${s.name} | ${r.name} | ${w.windowMinutes === 300 ? "5-hour" : "weekly"} | ${w.usedPct} | ${p?.state ?? "(no pace)"} | ${p?.basis ?? "-"} | ${p?.projectedPct?.toFixed(1) ?? "-"} | ${runsOut} | ${p?.pending ?? "-"} |`);
    }
  }
}
console.log("");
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
