import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { collectWithPace } from "../src/collect.ts";
import { addReading, loadHistory, recordReadings, updateHistory, type Reading } from "../src/history.ts";
import type { HarnessReport } from "../src/types.ts";

const now = new Date("2026-12-14T12:00:00Z");
const at = (minutes: number) => now.getTime() + minutes * 60_000;
const reset = at(130);
const reading = (minutes: number, pct: number, resetsAt: number | null = reset): Reading => ({ t: at(minutes), pct, resetsAt });

const report = (minutes: number, pct: number, over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "claude", name: "Claude Code", short: "CC", status: "ok", dataAsOf: new Date(at(minutes)),
  windows: [
    { id: "five_hour", label: "5h", windowMinutes: 300, usedPct: pct, resetsAt: new Date(reset) },
    { id: "seven_day", label: "Week", windowMinutes: 10080, usedPct: 40, resetsAt: new Date(at(5000)) },
  ],
  ...over,
});

let dir: string;
let path: string;
beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "qp-history-"));
  path = join(dir, "history.json");
});
afterEach(() => rm(dir, { recursive: true, force: true }));

describe("readings", () => {
  test("a reading is a new dataAsOf: polls of the same data add nothing", () => {
    let list: Reading[] = [];
    list = addReading(list, reading(-10, 20), "fiveHour");
    list = addReading(list, reading(-10, 20), "fiveHour");
    list = addReading(list, reading(-12, 19), "fiveHour");
    // The same dataAsOf is the same reading, whatever a later poll reports with it.
    list = addReading(list, reading(-10, 25), "fiveHour");
    expect(list).toEqual([reading(-10, 20)]);
    const history = recordReadings(recordReadings({}, [report(-5, 30)], now), [report(-5, 30)], now);
    expect(history["claude:five_hour"]).toEqual([reading(-5, 30)]);
    expect(history["claude:seven_day"]).toHaveLength(1);
  });

  test("only the lookback is kept: 60 min for 5-hour, 24 h for weekly", () => {
    let five: Reading[] = [];
    let week: Reading[] = [];
    for (let m = -3000; m <= 0; m += 10) {
      five = addReading(five, reading(m, 10), "fiveHour");
      week = addReading(week, reading(m, 10), "weekly");
    }
    expect(five[0]!.t).toBe(at(-60));
    expect(five.at(-1)!.t).toBe(at(0));
    expect(five).toHaveLength(7);
    expect(week[0]!.t).toBe(at(-1440));
    expect(week).toHaveLength(145);
  });

  test("kept readings are spaced, the newest is always kept, and fast polls cannot push old ones out", () => {
    let five: Reading[] = [];
    // Every 20 s for 10 minutes.
    for (let s = -600; s <= 0; s += 20) five = addReading(five, { t: now.getTime() + s * 1000, pct: 50 + s / 600, resetsAt: reset }, "fiveHour");
    expect(five.at(-1)!.t).toBe(now.getTime());
    const gaps = five.slice(1, -1).map((r, i) => r.t - five[i]!.t);
    expect(gaps.every((g) => g >= 60_000)).toBe(true);
    expect(five[0]!.t).toBe(at(-10));
    expect(five.length).toBeGreaterThanOrEqual(10);
    expect(five.length).toBeLessThanOrEqual(12);
    // Weekly: 5 minutes, with the app's 2-minute polls.
    let week: Reading[] = [];
    for (let m = -60; m <= 0; m += 2) week = addReading(week, reading(m, 10), "weekly");
    const weekGaps = week.slice(1, -1).map((r, i) => r.t - week[i]!.t);
    expect(weekGaps.every((g) => g >= 5 * 60_000)).toBe(true);
    expect(week.at(-1)!.t).toBe(at(0));
    expect(week[0]!.t).toBe(at(-60));
  });

  test("readings from another reset cycle are dropped, allowing 2 minutes of jitter", () => {
    let list = [reading(-30, 90), reading(-20, 95)];
    list = addReading(list, reading(-10, 96, reset + 90_000), "fiveHour");
    expect(list).toHaveLength(3);
    list = addReading(list, reading(-1, 2, reset + 300 * 60_000), "fiveHour");
    expect(list).toEqual([reading(-1, 2, reset + 300 * 60_000)]);
    // An unknown reset time is its own cycle.
    expect(addReading(list, reading(0, 3, null), "fiveHour")).toEqual([reading(0, 3, null)]);
  });

  test("credit balances, windows of unknown length and failed reports are not recorded", () => {
    const history = recordReadings({}, [
      report(-1, 10, { windows: [
        { id: "credits", label: "Credits", windowMinutes: 300, usedPct: 10, creditBalance: true },
        { id: "daily", label: "Day", windowMinutes: 1440, usedPct: 10 },
        { id: "none", label: "None", windowMinutes: 300, usedPct: null },
      ] }),
      report(-1, 10, { harness: "codex", status: "error" }),
    ], now);
    expect(history).toEqual({});
  });
});

describe("file", () => {
  test("a missing file is empty", async () => {
    expect(await loadHistory(join(dir, "missing.json"))).toEqual({});
  });

  test("a corrupt file is empty, and malformed entries are skipped", async () => {
    await writeFile(path, "{not json");
    expect(await loadHistory(path)).toEqual({});
    await writeFile(path, JSON.stringify([1, 2]));
    expect(await loadHistory(path)).toEqual({});
    await writeFile(path, JSON.stringify({
      "claude:five_hour": [{ t: at(-5), pct: 30, resetsAt: reset }, { t: "x", pct: 1, resetsAt: null }, null, { t: at(-9), pct: 25, resetsAt: null }],
      "codex:primary": "nope",
    }));
    expect(await loadHistory(path)).toEqual({
      "claude:five_hour": [{ t: at(-9), pct: 25, resetsAt: null }, { t: at(-5), pct: 30, resetsAt: reset }],
    });
  });

  test("a full run writes the file and keeps other windows", async () => {
    await writeFile(path, JSON.stringify({ "codex:primary": [{ t: at(-3), pct: 7, resetsAt: null }] }));
    await updateHistory([report(-1, 30)], now, { path });
    const saved = JSON.parse(await readFile(path, "utf8"));
    expect(saved["claude:five_hour"]).toEqual([reading(-1, 30)]);
    expect(saved["codex:primary"]).toEqual([{ t: at(-3), pct: 7, resetsAt: null }]);
  });

  test("--only reads the history and adds its reading in memory, without writing", async () => {
    const before = [reading(-30, 10), reading(-20, 17), reading(-10, 24)];
    await writeFile(path, JSON.stringify({ "claude:five_hour": before }));
    const mtime = (await stat(path)).mtimeMs;
    const out = await collectWithPace(now, { only: ["claude"], historyPath: path }, async () => [report(-1, 31)]);
    expect(JSON.parse(await readFile(path, "utf8"))).toEqual({ "claude:five_hour": before });
    expect((await stat(path)).mtimeMs).toBe(mtime);
    // The in-memory reading still counts: four readings over 29 min give a pace.
    expect(out[0]!.windows[0]!.pace!.basis).toBe("pace");
    // Without --only the same run writes it.
    await collectWithPace(now, { historyPath: path }, async () => [report(-1, 31)]);
    expect(JSON.parse(await readFile(path, "utf8"))["claude:five_hour"]).toEqual([...before, reading(-1, 31)]);
  });

  test("the file is written atomically, with no temp file left behind", async () => {
    await updateHistory([report(-1, 30)], now, { path });
    const { readdir } = await import("node:fs/promises");
    expect(await readdir(dir)).toEqual(["history.json"]);
  });
});

test("a run with no new reading does not create or rewrite the file", async () => {
  const dir = await mkdtemp(join(tmpdir(), "qp-history-"));
  try {
    const path = join(dir, "history.json");
    await updateHistory([report(-1, 10, { status: "unavailable", windows: [] })], now, { path });
    const { readdir } = await import("node:fs/promises");
    expect(await readdir(dir)).toEqual([]);
    await updateHistory([report(-1, 30)], now, { path });
    const mtime = (await stat(path)).mtimeMs;
    await Bun.sleep(5);
    await updateHistory([report(-1, 30)], now, { path });
    expect((await stat(path)).mtimeMs).toBe(mtime);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
