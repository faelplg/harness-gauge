// Renders the AC18 pill captures from fixture readings, never from real usage data.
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

const claude = (usedPct: number, over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "claude", name: "Claude Code", short: "CC", status: "ok",
  windows: [{ id: "five_hour", label: "5h", usedPct, resetsAt: inMinutes(130) }],
  dataAsOf: minutesAgo(3), ...over,
});
const codex = (usedPct: number, over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "codex", name: "Codex", short: "CX", status: "ok",
  windows: [{ id: "primary", label: "5h", usedPct, resetsAt: inMinutes(200) }],
  dataAsOf: minutesAgo(1), ...over,
});

const scenarios = [
  { name: "ok", reports: [claude(62), codex(41)] },
  { name: "warn", reports: [claude(82), codex(41)] },
  { name: "critical", reports: [claude(62), codex(96, { dataAsOf: minutesAgo(2) })] },
  { name: "stale", reports: [claude(91, { status: "stale", dataAsOf: minutesAgo(3 * 24 * 60), staleAge: "3d" }), codex(41)] },
];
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
