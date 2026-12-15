import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { parseClaude } from "../src/adapters/claude.ts";
import { collectWithPace } from "../src/collect.ts";
import {
  addReading, EXPIRE_AFTER_MS, loadHistory, saveHistory, updateHistoryFile, type History, type Reading,
} from "../src/history.ts";
import { recordReadings } from "../src/pace.ts";
import type { HarnessReport } from "../src/types.ts";

const root = join(import.meta.dir, "..");
const now = new Date("2026-12-14T12:00:00Z");
const at = (minutes: number) => now.getTime() + minutes * 60_000;
const reset = at(130);
const reading = (minutes: number, pct: number, resetsAt = reset): Reading => ({ t: at(minutes), pct, resetsAt });
const readingsOf = (history: History, key: string) => history[key]?.readings;

const report = (minutes: number, pct: number, over: Partial<HarnessReport> = {}): HarnessReport => ({
  harness: "claude", name: "Claude Code", short: "CC", status: "ok", dataAsOf: new Date(at(minutes)),
  windows: [
    { id: "five_hour", label: "5h", windowMinutes: 300, usedPct: pct, resetsAt: new Date(reset) },
    { id: "seven_day", label: "Week", windowMinutes: 10080, usedPct: 40, resetsAt: new Date(at(5000)) },
  ],
  ...over,
});
const record = (history: History, reports: HarnessReport[]) => recordReadings(history, reports, now);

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
    const history = record(record({}, [report(-5, 30)]), [report(-5, 30)]);
    expect(readingsOf(history, "claude:five_hour")).toEqual([reading(-5, 30)]);
    expect(readingsOf(history, "claude:seven_day")).toHaveLength(1);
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
    for (let s = -600; s <= 0; s += 20) five = addReading(five, { t: now.getTime() + s * 1000, pct: 50 + s / 600, resetsAt: reset }, "fiveHour");
    expect(five.at(-1)!.t).toBe(now.getTime());
    const gaps = five.slice(1, -1).map((r, i) => r.t - five[i]!.t);
    expect(gaps.every((g) => g >= 60_000)).toBe(true);
    expect(five[0]!.t).toBe(at(-10));
    expect(five.length).toBeGreaterThanOrEqual(10);
    expect(five.length).toBeLessThanOrEqual(12);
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
  });

  test("M2: an older or repeated time never replaces newer data, whatever its cycle", () => {
    const current = [reading(-20, 10, reset + 300 * 60_000), reading(-10, 12, reset + 300 * 60_000)];
    // A late reading from the previous cycle, or a repeat of the latest time with another reset.
    expect(addReading(current, reading(-15, 99), "fiveHour")).toBe(current);
    expect(addReading(current, reading(-10, 99), "fiveHour")).toBe(current);
    const history = record({ "claude:five_hour": { readings: current, decision: null } }, [report(-15, 99)]);
    expect(readingsOf(history, "claude:five_hour")).toEqual(current);
  });

  test("M2: a window zeroed after its reset (no reset time) never enters or rewrites the history", () => {
    const before = record({}, [report(-10, 40)]);
    const zeroed = report(-5, 0, { windows: [{ id: "five_hour", label: "5h", windowMinutes: 300, usedPct: 0, detail: "reset since last use" }] });
    const after = record(before, [zeroed]);
    expect(readingsOf(after, "claude:five_hour")).toEqual([reading(-10, 40)]);
    expect(record({}, [zeroed])).toEqual({});
  });

  test("M2: a reading stamped far ahead of the clock is ignored, and saved ones cannot stall new readings", () => {
    expect(record({}, [report(60, 30)])["claude:five_hour"]).toBeUndefined();
    // A file written by a clock that ran ahead holds a reading 2 h in the future.
    const skewed: History = { "claude:five_hour": { readings: [reading(120, 30)], decision: null } };
    expect(readingsOf(record(skewed, [report(-1, 31)]), "claude:five_hour")).toEqual([reading(-1, 31)]);
    // Within 5 minutes of skew a reading still counts.
    expect(readingsOf(record({}, [report(4, 32)]), "claude:five_hour")).toEqual([reading(4, 32)]);
  });

  test("M3: a % outside 0-100 never enters the history", () => {
    for (const pct of [-1, 100.5, 1e9, Number.NaN, Number.POSITIVE_INFINITY]) {
      expect(record({}, [report(-1, pct)])["claude:five_hour"]).toBeUndefined();
    }
    expect(readingsOf(record({}, [report(-1, 100)]), "claude:five_hour")).toEqual([reading(-1, 100)]);
    expect(readingsOf(record({}, [report(-1, 0)]), "claude:five_hour")).toEqual([reading(-1, 0)]);
  });

  test("M3: a snapshot older than the retention never re-enters, even with a future reset", () => {
    const old = report(-2 * 24 * 60, 30, { windows: [
      { id: "seven_day", label: "Week", windowMinutes: 10080, usedPct: 30, resetsAt: new Date(at(5000)) },
    ] });
    expect(record({}, [old])).toEqual({});
    const kept = { "claude:seven_day": { readings: [reading(-60, 29, at(5000))], decision: null } };
    expect(record(kept, [old])).toEqual(kept);
    // Just inside the retention it still counts.
    const recent = report(-23 * 60, 30, { windows: [old.windows[0]!] });
    expect(readingsOf(record({}, [recent]), "claude:seven_day")).toEqual([reading(-23 * 60, 30, at(5000))]);
  });

  test("a report that does not say when its data was produced adds no reading, however often it is polled", async () => {
    const undated = report(0, 30, { dataAsOf: undefined });
    expect(record({}, [undated])).toEqual({});
    // Polls a minute apart would each have made a new reading at the poll time.
    for (let m = 0; m < 4; m++) {
      const out = await collectWithPace(new Date(at(m)), { historyPath: path }, async () => [undated]);
      expect(out[0]!.windows[0]!.pace).toBeUndefined();
    }
    expect(await readdir(dir)).toEqual([]);
  });

  test.each([150, -1])("a Claude Code %p%% is shown clamped but never recorded as a reading", (percentUsed) => {
    const parsed = parseClaude({
      capturedAt: new Date(at(-1)).toISOString(),
      rateLimits: [
        { kind: "five_hour", percentUsed, resetsAt: new Date(reset).toISOString() },
        { kind: "seven_day", percentUsed: 40, resetsAt: new Date(at(5000)).toISOString() },
      ],
    } as never, now);
    expect(parsed.windows[0]).toMatchObject({ usedPct: percentUsed > 100 ? 100 : 0, pctOutOfRange: true });
    expect(parsed.windows[1]!.pctOutOfRange).toBeUndefined();
    const claude: HarnessReport = { harness: "claude", name: "Claude Code", short: "CC", ...parsed };
    // A history that was lasting at 30%: a synthetic 100% would mark it reached, a synthetic 0% would flatten it.
    const before: History = { "claude:five_hour": { readings: [reading(-30, 20), reading(-20, 25), reading(-10, 30)], decision: null } };
    const after = record(before, [claude]);
    expect(after["claude:five_hour"]!.readings).toEqual(before["claude:five_hour"]!.readings);
    expect(readingsOf(after, "claude:seven_day")).toEqual([reading(-1, 40, at(5000))]);
  });

  test("M3: windows not read for a day are dropped", () => {
    const old: History = {
      "codex:primary": { readings: [{ t: now.getTime() - EXPIRE_AFTER_MS - 60_000, pct: 5, resetsAt: reset }], decision: null },
      "codex:secondary": { readings: [{ t: now.getTime() - EXPIRE_AFTER_MS + 60_000, pct: 5, resetsAt: reset }], decision: null },
    };
    expect(Object.keys(record(old, []))).toEqual(["codex:secondary"]);
  });

  test("credit balances, windows of unknown length and failed reports are not recorded", () => {
    const history = record({}, [
      report(-1, 10, { windows: [
        { id: "credits", label: "Credits", windowMinutes: 300, usedPct: 10, creditBalance: true, resetsAt: new Date(reset) },
        { id: "daily", label: "Day", windowMinutes: 1440, usedPct: 10, resetsAt: new Date(reset) },
        { id: "none", label: "None", windowMinutes: 300, usedPct: null, resetsAt: new Date(reset) },
      ] }),
      report(-1, 10, { harness: "codex", status: "error" }),
    ]);
    expect(history).toEqual({});
  });
});

describe("file", () => {
  test("a missing file is empty", async () => {
    expect(await loadHistory(join(dir, "missing.json"))).toEqual({});
  });

  test("a corrupt file is empty", async () => {
    await writeFile(path, "{not json");
    expect(await loadHistory(path)).toEqual({});
    await writeFile(path, JSON.stringify([1, 2]));
    expect(await loadHistory(path)).toEqual({});
  });

  test("M3: entries are canonical: valid ranges only, extra fields dropped, one per time, sorted, one cycle", async () => {
    const r = (m: number, pct: unknown, resetsAt: unknown = reset, extra = {}) => ({ t: at(m), pct, resetsAt, ...extra });
    await writeFile(path, JSON.stringify({
      "claude:five_hour": {
        readings: [
          r(-5, 30, reset, { note: "x", nested: { a: 1 } }), r(-9, 25), r(-9, 99), r(-7, "x"), r(-6, -1), r(-4, 31, null), r(-2, 1e9), r(-1.5, 100.01),
          { t: 5, pct: 1, resetsAt: reset }, { t: at(-3), pct: 1, resetsAt: 1e20 }, null, r(-20, 10, reset - 300 * 60_000),
        ],
        decision: { t: at(-5), state: "runsOut", raw: "lasts", runsOutAt: at(30), extra: true },
      },
      "claude:seven_day": { readings: [r(-1, 40, at(5000))], decision: { t: at(-2), state: "lasts", raw: "lasts", runsOutAt: null } },
      "codex:primary": [r(-3, 7)],
      "codex:secondary": "nope",
      "codex:other": { readings: [r(-3, "bad")] },
    }));
    expect(await loadHistory(path)).toEqual({
      "claude:five_hour": {
        readings: [reading(-9, 25), reading(-5, 30)],
        decision: { t: at(-5), state: "runsOut", raw: "lasts", runsOutAt: at(30) },
      },
      // A decision made at another reading than the latest is dropped (it is replayed instead).
      "claude:seven_day": { readings: [reading(-1, 40, at(5000))], decision: null },
      // The 3a-era list format still loads.
      "codex:primary": { readings: [reading(-3, 7)], decision: null },
    });
  });

  test("a full run writes the file and keeps other windows", async () => {
    await writeFile(path, JSON.stringify({ "codex:primary": { readings: [reading(-3, 7)], decision: null } }));
    await updateHistoryFile((h) => record(h, [report(-1, 30)]), { path });
    const saved = JSON.parse(await readFile(path, "utf8"));
    expect(saved["claude:five_hour"].readings).toEqual([reading(-1, 30)]);
    expect(saved["codex:primary"]).toEqual({ readings: [reading(-3, 7)], decision: null });
  });

  test("--only reads the history and adds its reading in memory, without writing", async () => {
    const before = { "claude:five_hour": { readings: [reading(-30, 10), reading(-20, 17), reading(-10, 24)], decision: null } };
    await writeFile(path, JSON.stringify(before));
    const mtime = (await stat(path)).mtimeMs;
    const out = await collectWithPace(now, { only: ["claude"], historyPath: path }, async () => [report(-1, 31)]);
    expect(JSON.parse(await readFile(path, "utf8"))).toEqual(before);
    expect((await stat(path)).mtimeMs).toBe(mtime);
    expect(await readdir(dir)).toEqual(["history.json"]);
    // The in-memory reading still counts: four readings over 29 min give a pace.
    expect(out[0]!.windows[0]!.pace!.basis).toBe("pace");
    await collectWithPace(now, { historyPath: path }, async () => [report(-1, 31)]);
    expect(JSON.parse(await readFile(path, "utf8"))["claude:five_hour"].readings)
      .toEqual([...before["claude:five_hour"].readings, reading(-1, 31)]);
  });

  test("a run with no new reading does not create or rewrite the file", async () => {
    await updateHistoryFile((h) => record(h, [report(-1, 10, { status: "unavailable", windows: [] })]), { path });
    expect(await readdir(dir)).toEqual([]);
    await updateHistoryFile((h) => record(h, [report(-1, 30)]), { path });
    const mtime = (await stat(path)).mtimeMs;
    await Bun.sleep(5);
    await updateHistoryFile((h) => record(h, [report(-1, 30)]), { path });
    expect((await stat(path)).mtimeMs).toBe(mtime);
  });

  test("N2: a reader in another process always sees the complete old or new document", async () => {
    // A few MB, so a non-atomic write would be visible half-done.
    const doc = (pct: number): History => Object.fromEntries(Array.from({ length: 2000 }, (_, i) =>
      [`claude:w${i}`, { readings: Array.from({ length: 20 }, (_, j) => reading(-j, pct)), decision: null }]));
    await saveHistory(doc(10), path);
    const stop = join(dir, "stop");
    const reader = Bun.spawn([process.execPath, "-e", `
      const { readFileSync, existsSync } = require("node:fs");
      let reads = 0, bad = 0;
      while (!existsSync(process.env.STOP)) {
        try {
          const d = JSON.parse(readFileSync(process.env.FILE, "utf8"));
          const pct = d["claude:w1999"].readings[19].pct;
          if (Object.keys(d).length !== 2000 || (pct !== 10 && pct !== 20)) bad++;
        } catch { bad++; }
        reads++;
      }
      console.log(JSON.stringify({ reads, bad }));
    `], { env: { ...Bun.env, FILE: path, STOP: stop }, stdout: "pipe" });
    for (let i = 0; i < 30; i++) await saveHistory(doc(i % 2 ? 10 : 20), path);
    await writeFile(stop, "");
    const { reads, bad } = JSON.parse(await new Response(reader.stdout).text());
    expect(await reader.exited).toBe(0);
    expect(reads).toBeGreaterThan(3);
    expect(bad).toBe(0);
    expect((await readdir(dir)).filter((f) => f.endsWith(".tmp"))).toEqual([]);
  }, 30_000);

  test("B5: repeated failed saves leave no temp files behind", async () => {
    // The target is a non-empty directory: each write succeeds, each rename fails.
    await mkdir(join(path, "blocker"), { recursive: true });
    const errors: unknown[] = [];
    for (let i = 0; i < 5; i++) {
      await updateHistoryFile((h) => record(h, [report(-10 + i, 30 + i)]), { path, onError: (e) => errors.push(e) });
      await expect(saveHistory({}, path)).rejects.toThrow();
    }
    expect(errors).toHaveLength(5);
    expect((await readdir(dir)).filter((f) => f.endsWith(".tmp"))).toEqual([]);
  });

  test("B4: concurrent full runs in separate processes lose no reading", async () => {
    const script = `
      import { updateHistoryFile } from ${JSON.stringify(join(root, "src/history.ts"))};
      const { HISTORY, TAG, NOW } = process.env;
      const now = Number(NOW);
      for (let i = 0; i < 25; i++) {
        await updateHistoryFile((h) => {
          // A slow merge widens the window in which an unlocked writer would lose the other's keys.
          const until = Date.now() + 2; while (Date.now() < until) {}
          return { ...h, [TAG + ":" + i]: { readings: [{ t: now, pct: i, resetsAt: now + 3600000 }], decision: null } };
        }, { path: HISTORY });
      }
    `;
    const spawn = (tag: string) => Bun.spawn([process.execPath, "-e", script], {
      cwd: root, env: { ...Bun.env, HISTORY: path, TAG: tag, NOW: String(Date.now()) }, stderr: "pipe",
    });
    const children = [spawn("a"), spawn("b"), spawn("c")];
    expect(await Promise.all(children.map((c) => c.exited))).toEqual([0, 0, 0]);
    const keys = Object.keys(JSON.parse(await readFile(path, "utf8")));
    expect(keys.length).toBe(75);
  }, 30_000);

  test.each([150, -1])("end to end: a Codex %p%% is shown clamped, gets no pace and stays out of the saved history", async (pct) => {
    const home = await mkdtemp(join(tmpdir(), "quota-pill-home-"));
    try {
      const time = Date.now();
      const resetsAt = Math.floor((time + 3_600_000) / 1000);
      await Bun.write(join(home, ".codex", "sessions", "session.jsonl"), JSON.stringify({
        timestamp: new Date(time - 60_000).toISOString(), type: "event_msg",
        payload: { type: "token_count", rate_limits: {
          primary: { used_percent: pct, window_minutes: 300, resets_at: resetsAt },
          secondary: { used_percent: 20, window_minutes: 10080, resets_at: resetsAt + 86_400 },
        } },
      }) + "\n");
      const child = Bun.spawn([process.execPath, "src/cli.ts", "--no-alerts"], {
        cwd: root,
        env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "cache") },
        stdout: "pipe", stderr: "pipe",
      });
      const stdout = await new Response(child.stdout).text();
      expect(await child.exited).toBe(0);
      const codex = (JSON.parse(stdout) as HarnessReport[]).find((r) => r.harness === "codex")!;
      const [primary, secondary] = codex.windows;
      expect(primary).toMatchObject({ usedPct: pct > 100 ? 100 : 0, pctOutOfRange: true });
      expect(primary!.pace).toBeUndefined();
      expect(secondary!.pace).toMatchObject({ state: "lasts", basis: "early" });
      const saved = JSON.parse(await readFile(join(home, "cache", "quota-pill", "history.json"), "utf8"));
      expect(Object.keys(saved)).toEqual(["codex:secondary"]);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test("M1: a history that cannot be written still gives the report, its pace and the CLI's JSON", async () => {
    const home = await mkdtemp(join(tmpdir(), "quota-pill-home-"));
    try {
      const time = Date.now();
      await Bun.write(join(home, ".codex", "sessions", "session.jsonl"), JSON.stringify({
        timestamp: new Date(time - 60_000).toISOString(), type: "event_msg",
        payload: { type: "token_count", rate_limits: { primary: { used_percent: 12, window_minutes: 300, resets_at: Math.floor((time + 3_600_000) / 1000) } } },
      }) + "\n");
      // The history path is a directory: the lock works, but the file can be neither read nor replaced.
      await mkdir(join(home, "cache", "quota-pill", "history.json", "blocker"), { recursive: true });
      const child = Bun.spawn([process.execPath, "src/cli.ts", "--no-alerts"], {
        cwd: root,
        env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "cache") },
        stdout: "pipe", stderr: "pipe",
      });
      const [stdout, stderr] = [await new Response(child.stdout).text(), await new Response(child.stderr).text()];
      expect(await child.exited).toBe(0);
      const reports = JSON.parse(stdout) as HarnessReport[];
      const codex = reports.find((r) => r.harness === "codex")!;
      expect(codex.status).toBe("ok");
      expect(codex.windows[0]!.pace).toMatchObject({ state: "lasts", basis: "early" });
      expect(stderr).toContain("reading history not saved");
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });
});
