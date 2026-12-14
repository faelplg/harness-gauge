import { describe, expect, test } from "bun:test";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  colorEnabled, compactAge, formatDuration, formatText, reportState, rowText, stateForPct, worstState,
} from "../src/state.ts";
import type { HarnessReport } from "../src/types.ts";

const now = new Date("2026-10-10T03:00:00Z");
const MINUTE = 60_000;

const reading = (usedPct: number, ageMs = 3 * MINUTE, over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "claude",
  name: "Claude Code",
  short: "CC",
  status: "ok",
  windows: [{ id: "five_hour", label: "5h", usedPct }],
  dataAsOf: new Date(now.getTime() - ageMs),
  ...over,
});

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

  test("stale, unavailable, failed and percentage-free readings are stale/unknown", () => {
    expect(reportState(reading(91, 3 * 24 * 60 * MINUTE, { status: "stale", staleAge: "3d" }))).toBe("stale");
    expect(reportState(reading(0, 0, { status: "unavailable", windows: [] }))).toBe("stale");
    expect(reportState(reading(0, 0, { status: "error", windows: [] }))).toBe("stale");
    expect(reportState(reading(0, 0, { windows: [] }))).toBe("stale");
    expect(reportState(reading(62))).toBe("ok");
    expect(reportState(reading(82))).toBe("warn");
    expect(reportState(reading(96))).toBe("critical");
  });

  test("the summary is the worst state: critical > warn > stale > ok", () => {
    expect(worstState(["ok", "ok"])).toBe("ok");
    expect(worstState(["ok", "critical"])).toBe("critical");
    expect(worstState(["warn", "critical"])).toBe("critical");
    expect(worstState(["ok", "warn"])).toBe("warn");
    expect(worstState(["ok", "stale"])).toBe("stale");
    expect(worstState(["stale", "warn"])).toBe("warn");
    expect(worstState(["stale", "critical"])).toBe("critical");
    expect(worstState([])).toBe("stale");
  });
});

describe("row text", () => {
  test("integer percent and compact data age", () => {
    expect(rowText(reading(62), now)).toBe("62% · 3m");
    expect(rowText(reading(62.9, 59 * 1000), now)).toBe("62% · now");
    expect(rowText(reading(79.6, 2 * 60 * MINUTE), now)).toBe("79% · 2h");
    expect(rowText(reading(40, 0, { dataAsOf: undefined }), now)).toBe("40% · now");
  });

  test("stale readings show the age and never a percentage", () => {
    const stale = reading(91, 3 * 24 * 60 * MINUTE, { status: "stale", staleAge: "3d" });
    expect(rowText(stale, now)).toBe("stale · 3d");
    expect(rowText({ ...stale, dataAsOf: undefined }, now)).toBe("stale · 3d");
    expect(rowText({ ...stale, dataAsOf: undefined, staleAge: undefined }, now)).toBe("stale");
  });

  test("unknown readings show – and failures show !", () => {
    expect(rowText(reading(0, 0, { status: "unavailable", windows: [] }), now)).toBe("–");
    expect(rowText(reading(0, 0, { status: "error", windows: [] }), now)).toBe("!");
  });

  test("compact ages and reset durations", () => {
    expect([0, 59_999, MINUTE, 59 * MINUTE, 60 * MINUTE, 1439 * MINUTE, 1440 * MINUTE, -MINUTE].map(compactAge))
      .toEqual(["now", "now", "1m", "59m", "1h", "23h", "1d", "now"]);
    expect([45 * MINUTE, 130 * MINUTE, (3 * 24 + 4) * 60 * MINUTE].map(formatDuration))
      .toEqual(["45m", "2h 10m", "3d 4h"]);
  });
});

describe("terminal output", () => {
  const reports = [
    reading(62),
    { ...reading(96), harness: "codex", name: "Codex", short: "CX" } as HarnessReport,
  ];

  test("NO_COLOR or a pipe turns colour off", () => {
    expect(colorEnabled({}, true)).toBe(true);
    expect(colorEnabled({ NO_COLOR: "1" }, true)).toBe(false);
    expect(colorEnabled({ NO_COLOR: "" }, true)).toBe(true);
    expect(colorEnabled({}, false)).toBe(false);
  });

  test("without colour, glyphs and words carry every state", () => {
    const text = formatText(reports, now, false);
    expect(text).not.toContain("\x1b");
    expect(text).toBe(
      "■ critical overall\n" +
      "✓ ok       Claude Code  62% · 3m\n" +
      "■ critical Codex        96% · 3m\n",
    );
  });

  test("with colour, the plain text is unchanged once escapes are removed", () => {
    const colored = formatText(reports, now, true);
    expect(colored).toContain("\x1b[");
    expect(colored.replace(/\x1b\[[0-9;]*m/g, "")).toBe(formatText(reports, now, false));
  });

  test("the CLI prints readable text with NO_COLOR=1 and only Claude Code and Codex", async () => {
    const home = await mkdtemp(join(tmpdir(), "quota-pill-text-"));
    try {
      const child = Bun.spawn([process.execPath, "src/cli.ts", "--text", "--no-alerts"], {
        cwd: join(import.meta.dir, ".."),
        env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "cache"), NO_COLOR: "1" },
        stdout: "pipe",
      });
      const output = await new Response(child.stdout).text();
      expect(await child.exited).toBe(0);
      expect(output).not.toContain("\x1b");
      const lines = output.trimEnd().split("\n");
      expect(lines[0]).toBe("○ stale    overall");
      expect(lines.slice(1).map((l) => l.slice(0, 22))).toEqual(["○ stale    Claude Code", "○ stale    Codex      "]);
      expect(output).not.toMatch(/Cursor|Copilot|Antigravity/);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });
});

describe("v1 scope", () => {
  test("the default collection covers only Claude Code and Codex, in pill order", async () => {
    const home = await mkdtemp(join(tmpdir(), "quota-pill-scope-"));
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
