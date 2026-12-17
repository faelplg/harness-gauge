// Renders the Harness Gauge captures (AC-G18) from fictional fixture readings, never from real usage data.
// Each fixture's pace comes from the real src/history.ts and src/pace.ts, fed the prototype's reading histories.
// Usage: bun scripts/render-captures.ts <out-dir> [--scratch-path <swift build dir>]
import { mkdir } from "node:fs/promises";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { notification, now, scenarios } from "./capture-fixtures.ts";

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

await mkdir(outDir, { recursive: true });
const fixture = join(outDir, "captures-fixture.json");
await Bun.write(fixture, JSON.stringify({ now, scenarios, notification }, null, 2));

const scratch = values["scratch-path"] ? ["--scratch-path", resolve(values["scratch-path"])] : [];
const build = ["swift", "build", "--package-path", join(root, "app"), ...scratch];
if ((await Bun.spawn(build, { stdout: "inherit", stderr: "inherit" }).exited) !== 0) process.exit(1);
const binPath = (await new Response(Bun.spawn([...build, "--show-bin-path"], { stdout: "pipe" }).stdout).text()).trim();

const render = Bun.spawn([join(binPath, "HarnessGauge"), "--render-captures", outDir, "--fixture", fixture], {
  stdout: "inherit",
  stderr: "inherit",
});
process.exit(await render.exited);
