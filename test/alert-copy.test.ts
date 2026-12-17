import { expect, test } from "bun:test";
import { evaluateAlerts } from "../src/alerts.ts";
import type { HarnessId, HarnessReport, Pace } from "../src/types.ts";
import fixture from "./fixtures/alert-copy.json";

const now = new Date(fixture.now);
const dateOrNull = (value: string | null) => value === null ? null : new Date(value);

for (const { name, report, notification } of fixture.cases) {
  test(`alert copy matches the shared panel fixture: ${name}`, () => {
    const current: HarnessReport = {
      ...report,
      harness: report.harness as HarnessId,
      status: "ok",
      dataAsOf: new Date(report.dataAsOf),
      windows: report.windows.map(({ resetsAt, pace, ...window }) => ({
        ...window,
        resetsAt: resetsAt ? new Date(resetsAt) : undefined,
        pace: pace ? {
          ...pace,
          state: pace.state as Pace["state"],
          basis: pace.basis as Pace["basis"],
          pending: pace.pending as Pace["pending"],
          runsOutAt: dateOrNull(pace.runsOutAt),
          confirmedRunsOutAt: dateOrNull(pace.confirmedRunsOutAt),
        } : undefined,
      })),
    };

    expect(evaluateAlerts([current], {}, now).alerts).toEqual([notification]);
  });
}
