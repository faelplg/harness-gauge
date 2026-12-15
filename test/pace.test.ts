import { describe, expect, test } from "bun:test";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { collectWithPace } from "../src/collect.ts";
import { LOOKBACK_MINUTES, recordReadings, type Reading } from "../src/history.ts";
import { attachPace, paceOf, slope } from "../src/pace.ts";
import type { HarnessReport, QuotaWindow } from "../src/types.ts";

const now = new Date("2026-12-14T12:00:00Z");
const at = (minutes: number) => now.getTime() + minutes * 60_000;
/** Readings from the prototype's [minutes from now, %] pairs, in one cycle resetting `resetIn` minutes from now. */
const readings = (points: Array<[number, number]>, resetIn: number): Reading[] =>
  points.map(([m, pct]) => ({ t: at(m), pct, resetsAt: at(resetIn) }));
const pace5h = (points: Array<[number, number]>, resetIn: number) =>
  paceOf(readings(points, resetIn), at(resetIn), LOOKBACK_MINUTES.fiveHour);
const minutesFromNow = (date: Date | null) => date === null ? NaN : (date.getTime() - now.getTime()) / 60_000;

// The prototype's fixtures (ux-prototypes harness-gauge-v2/index.html).
const PACE_ATTENTION: Array<[number, number]> = [[-40, 17.4], [-30, 24.3], [-20, 31.2], [-10, 38.1], [-1, 45]];
const ALL_OK: Array<[number, number]> = [[-40, 22], [-30, 24], [-20, 26], [-10, 28], [-1, 30]];
const HYSTERESIS: Array<[number, number]> = [[-50, 30], [-40, 31], [-30, 32], [-20, 33], [-10, 34], [-1, 58]];

describe("AC-G3 pace rule", () => {
  test("rising ~0.7 pp/min to 45% with a reset in 2h 10m runs out in ~1h 17m", () => {
    const pace = pace5h(PACE_ATTENTION, 130)!;
    expect(slope(readings(PACE_ATTENTION, 130).map((r) => [(r.t - now.getTime()) / 60_000, r.pct]))).toBeCloseTo(0.7038, 3);
    expect(pace.state).toBe("runsOut");
    expect(pace.basis).toBe("pace");
    expect(pace.pending).toBeNull();
    // runsOutAt = reading time + (100 - 45) / slope = -1 + 78.15 min.
    expect(minutesFromNow(pace.runsOutAt)).toBeCloseTo(77.15, 1);
    expect(Math.floor(minutesFromNow(pace.runsOutAt))).toBe(77);
    // Uncapped: 45 + 0.7038 * 131 = 137.2.
    expect(pace.projectedPct!).toBeCloseTo(137.2, 0);
  });

  test("a projection under 100% lasts, with ~N% by reset below 100", () => {
    const pace = pace5h(ALL_OK, 190)!;
    expect(pace.state).toBe("lasts");
    expect(pace.basis).toBe("pace");
    expect(pace.runsOutAt).toBeNull();
    // About 0.2 pp/min from 30% with 191 min to reset: "~69% by reset", as in the design's example.
    expect(pace.projectedPct!).toBeCloseTo(69, 0);
    expect(pace.projectedPct!).toBeLessThan(100);
  });

  test("a projection of exactly 100% runs out", () => {
    // 1 pp/min from 40% at -1, reset in 59 min: 40 + 60 = 100.
    const pace = pace5h([[-31, 10], [-16, 25], [-1, 40]], 59)!;
    expect(pace.projectedPct!).toBe(100);
    // The earlier readings were early (lasts), so this first run-out reading is pending.
    expect(pace.pending).toBe("runsOut");
  });

  test("a slope of 0 or less lasts, however high the %", () => {
    for (const points of [[[-40, 70], [-20, 70], [-1, 70]], [[-40, 79], [-20, 75], [-1, 72]]] as Array<Array<[number, number]>>) {
      const pace = pace5h(points, 30)!;
      expect(pace.state).toBe("lasts");
      expect(pace.basis).toBe("pace");
      expect(pace.runsOutAt).toBeNull();
      expect(pace.projectedPct).toBe(points.at(-1)![1]);
    }
  });

  test("only readings within the lookback count", () => {
    // A fast start 2 h ago, then flat for the last hour: the 5-hour lookback sees only the flat part.
    const points: Array<[number, number]> = [[-120, 0], [-100, 40], [-59, 60], [-40, 60], [-20, 60], [-1, 60]];
    expect(pace5h(points, 60)!.state).toBe("lasts");
    // The weekly lookback (24 h) sees the whole rise.
    const weekly = paceOf(readings(points, 60), at(60), LOOKBACK_MINUTES.weekly)!;
    expect(weekly.projectedPct!).toBeGreaterThan(60);
  });

  test("without a reset time or readings there is no pace, so the app keeps its plain rule", () => {
    expect(paceOf(readings(PACE_ATTENTION, 130), null, 60)).toBeUndefined();
    expect(paceOf([], at(130), 60)).toBeUndefined();
  });
});

describe("AC-G4 early window", () => {
  const cases: Array<[string, Array<[number, number]>]> = [
    ["1 reading", [[-1, 0]]],
    ["2 readings", [[-9, 0], [-1, 0]]],
    ["3 readings within 15 min", [[-14, 0], [-8, 0], [-1, 0]]],
  ];
  for (const [name, shape] of cases) {
    test(`${name}: plain %, 79 lasts and 80 runs out`, () => {
      for (const [pct, state] of [[79, "lasts"], [80, "runsOut"]] as const) {
        const pace = pace5h(shape.map(([m]) => [m, pct]), 290)!;
        expect(pace).toEqual({ state, basis: "early", projectedPct: null, runsOutAt: null, pending: null });
      }
    });
  }

  test("3 readings over 15 min or more is a pace", () => {
    expect(pace5h([[-16, 10], [-8, 12], [-1, 14]], 290)!.basis).toBe("pace");
  });
});

describe("AC-G5 hysteresis", () => {
  test("only the latest reading flips: the state stays and the change is pending", () => {
    const pace = pace5h(HYSTERESIS, 150)!;
    expect(pace.state).toBe("lasts");
    expect(pace.pending).toBe("runsOut");
    // The pending forecast still carries its numbers for the reason line.
    expect(pace.runsOutAt).not.toBeNull();
    expect(pace.projectedPct!).toBeGreaterThan(100);
  });

  test("the next agreeing reading changes the state", () => {
    const pace = pace5h([...HYSTERESIS.map(([m, p]): [number, number] => [m - 10, p]), [-1, 64]], 150)!;
    expect(pace.state).toBe("runsOut");
    expect(pace.pending).toBeNull();
  });

  test("flipping back also needs two readings", () => {
    // Rising fast until -11, then flat: the first flat reading only makes "lasts" pending.
    const fast: Array<[number, number]> = [[-61, 10], [-51, 20], [-41, 30], [-31, 40], [-21, 50], [-11, 60]];
    expect(pace5h(fast, 200)!.state).toBe("runsOut");
    // Flat readings make the slope within the lookback fall; find the reading where it first points to lasts.
    const steps: Array<[number, number]> = [...fast, ...[-1, 9, 19, 29, 39, 49, 59, 69].map((m): [number, number] => [m, 60])];
    let previousRaw = "runsOut";
    let flips = 0;
    for (let n = fast.length + 1; n <= steps.length; n++) {
      const p = paceOf(readings(steps.slice(0, n), 200), at(200), 60)!;
      const raw = p.pending ?? p.state;
      if (raw === "lasts" && previousRaw === "runsOut") {
        // The first reading that points to lasts: still runs out, lasts pending.
        expect(p.state).toBe("runsOut");
        expect(p.pending).toBe("lasts");
        const next = paceOf(readings(steps.slice(0, n + 1), 200), at(200), 60)!;
        expect(next.state).toBe("lasts");
        expect(next.pending).toBeNull();
        flips++;
        break;
      }
      previousRaw = raw;
    }
    expect(flips).toBe(1);
  });

  test("a single dip does not flip a run-out state", () => {
    const pace = pace5h([[-50, 10], [-40, 25], [-30, 40], [-20, 55], [-10, 70], [-1, 70.5]], 100)!;
    expect(pace.state).toBe("runsOut");
  });
});

describe("AC-G6 limit reached", () => {
  test("100% on the first reading is reached at once, with no pending", () => {
    expect(pace5h([[-1, 100]], 65)).toEqual({ state: "reached", basis: "limit", projectedPct: null, runsOutAt: null, pending: null });
  });

  test("reaching 100% after lasting needs no second reading", () => {
    expect(pace5h([[-40, 20], [-30, 22], [-20, 24], [-10, 26], [-1, 100]], 65)!.state).toBe("reached");
  });

  test("a reset clears it: the new cycle starts from its own readings", () => {
    const window = (pct: number, resetIn: number): QuotaWindow =>
      ({ id: "five_hour", label: "5h", windowMinutes: 300, usedPct: pct, resetsAt: new Date(at(resetIn)) });
    const report = (pct: number, resetIn: number, minutes: number): HarnessReport =>
      ({ harness: "claude", name: "Claude Code", short: "CC", status: "ok", windows: [window(pct, resetIn)], dataAsOf: new Date(at(minutes)) });
    let history = recordReadings({}, [report(100, 5, -10)], new Date(at(-10)));
    expect(attachPace([report(100, 5, -10)], history, new Date(at(-10)))[0]!.windows[0]!.pace!.state).toBe("reached");
    // The window reset 5 minutes ago; the new cycle resets in 295 minutes.
    const after = report(2, 295, -1);
    history = recordReadings(history, [after], now);
    const pace = attachPace([after], history, now)[0]!.windows[0]!.pace!;
    expect(pace).toEqual({ state: "lasts", basis: "early", projectedPct: null, runsOutAt: null, pending: null });
  });
});

describe("collector pace", () => {
  const reportAt = (minutes: number, pct: number, windows?: QuotaWindow[]): HarnessReport => ({
    harness: "codex", name: "Codex", short: "CX", status: "ok", dataAsOf: new Date(at(minutes)),
    windows: windows ?? [
      { id: "primary", label: "5h", windowMinutes: 300, usedPct: pct, resetsAt: new Date(at(130)) },
      { id: "secondary", label: "Week", windowMinutes: 10080, usedPct: 20, resetsAt: new Date(at(7000)) },
    ],
  });

  test("each full run adds a reading and the latest one gets the pace", async () => {
    const dir = await mkdtemp(join(tmpdir(), "qp-pace-"));
    try {
      const historyPath = join(dir, "history.json");
      let last: HarnessReport[] = [];
      for (const [m, pct] of PACE_ATTENTION) {
        last = await collectWithPace(new Date(at(m)), { historyPath }, async () => [reportAt(m, pct)]);
      }
      const pace = last[0]!.windows[0]!.pace!;
      expect(pace.state).toBe("runsOut");
      expect(Math.floor(minutesFromNow(pace.runsOutAt))).toBe(77);
      // JSON carries the run-out time as ISO text, as the app decodes it.
      expect(JSON.parse(JSON.stringify(last))[0].windows[0].pace.runsOutAt).toBe(pace.runsOutAt!.toISOString());
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("a weekly-only Codex window uses the 24 h lookback", () => {
    // Readings over 20 h: inside the weekly lookback, far outside the 5-hour one.
    const weeklyOnly = (minutes: number, pct: number) => reportAt(minutes, pct, [
      { id: "primary", label: "Week", windowMinutes: 10080, usedPct: pct, resetsAt: new Date(at(600)) },
    ]);
    let history = {};
    const points: Array<[number, number]> = [[-1200, 20], [-800, 40], [-400, 60], [-1, 80]];
    for (const [m, pct] of points) history = recordReadings(history, [weeklyOnly(m, pct)], new Date(at(m)));
    const pace = attachPace([weeklyOnly(-1, 80)], history, now)[0]!.windows[0]!.pace!;
    // The 60-minute lookback would hold one reading and fall back to early.
    expect(pace.basis).toBe("pace");
    expect(pace.state).toBe("runsOut");
  });

  test("windows of unknown length, credit balances and failed reports get no pace", () => {
    const odd = reportAt(-1, 50, [
      { id: "daily", label: "Day", windowMinutes: 1440, usedPct: 50, resetsAt: new Date(at(60)) },
      { id: "credits", label: "Credits", windowMinutes: 300, usedPct: 50, creditBalance: true, resetsAt: new Date(at(60)) },
    ]);
    const out = attachPace([odd, { ...reportAt(-1, 50), status: "error" }], recordReadings({}, [odd], now), now);
    expect(out[0]!.windows.every((w) => w.pace === undefined)).toBe(true);
    expect(out[1]!.windows.every((w) => w.pace === undefined)).toBe(true);
  });
});
