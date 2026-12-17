import { describe, expect, test } from "bun:test";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { formatDuration, formatPct, stateForPct } from "../src/state.ts";
import type { HarnessReport } from "../src/types.ts";

const MINUTE = 60_000;

describe("states", () => {
  test("thresholds: below 80 is OK, from 80 warn, from 95 critical", () => {
    expect(stateForPct(0)).toBe("ok");
    expect(stateForPct(79)).toBe("ok");
    expect(stateForPct(79.9)).toBe("ok");
    expect(stateForPct(80)).toBe("warn");
    expect(stateForPct(94)).toBe("warn");
    expect(stateForPct(94.9)).toBe("warn");
    expect(stateForPct(95)).toBe("critical");
    expect(stateForPct(100)).toBe("critical");
  });

  test("whole percent rounds down and reset durations stay compact", () => {
    expect([62.9, 79.6, 94.99, 100].map(formatPct)).toEqual(["62%", "79%", "94%", "100%"]);
    expect([45 * MINUTE, 130 * MINUTE, (3 * 24 + 4) * 60 * MINUTE, -MINUTE].map(formatDuration))
      .toEqual(["45m", "2h 10m", "3d 4h", "0m"]);
  });
});

describe("terminal output", () => {
  test("with NO_COLOR=1 the CLI output and usage errors carry no ANSI escapes", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-nocolor-"));
    try {
      const env = { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "cache"), NO_COLOR: "1" };
      const run = async (args: string[]) => {
        const child = Bun.spawn([process.execPath, "src/cli.ts", ...args], {
          cwd: join(import.meta.dir, ".."), env, stdout: "pipe", stderr: "pipe",
        });
        const [stdout, stderr] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text()]);
        return { code: await child.exited, stdout, stderr };
      };
      const report = await run(["--no-alerts"]);
      expect(report.code).toBe(0);
      expect(report.stdout + report.stderr).not.toContain("\x1b");
      expect((JSON.parse(report.stdout) as HarnessReport[]).map((r) => r.status)).toEqual(["unavailable", "unavailable"]);

      const usage = await run(["--bogus"]);
      expect(usage.code).toBe(2);
      expect(usage.stdout + usage.stderr).not.toContain("\x1b");
      expect(usage.stderr).toContain("Usage: harness-gauge");
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });
});

describe("v1 scope", () => {
  test("the default collection covers only Claude Code and Codex, in menu bar order", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-scope-"));
    try {
      const child = Bun.spawn([process.execPath, "src/cli.ts", "--no-alerts"], {
        cwd: join(import.meta.dir, ".."),
        env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "cache") },
        stdout: "pipe",
      });
      const reports = JSON.parse(await new Response(child.stdout).text()) as HarnessReport[];
      expect(await child.exited).toBe(0);
      expect(reports.map((r) => [r.harness, r.short])).toEqual([["claude", "CC"], ["codex", "CX"]]);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });
});
