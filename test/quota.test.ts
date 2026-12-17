import { describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, readdir, rm, utimes, writeFile } from "node:fs/promises";
import { platform, tmpdir } from "node:os";
import { join } from "node:path";
import { snapshotPath } from "../plugins/harness-gauge/hooks/snapshot.ts";
import { Database } from "bun:sqlite";
import { parseAntigravity } from "../src/adapters/antigravity.ts";
import { parseClaude } from "../src/adapters/claude.ts";
import { findLatestSnapshot, parseCodex, windowMinutes } from "../src/adapters/codex.ts";
import { isStale, runAdapter, STALE_AFTER_MINUTES } from "../src/collect.ts";
import { billingFailureMessage, parseCopilot } from "../src/adapters/copilot.ts";
import {
  normalizeAccessToken,
  collectCursor,
  parseCursor,
  readIdeAccessToken,
  sessionCookie,
} from "../src/adapters/cursor.ts";
import { deliverAlerts, evaluateAlerts, loadState, saveState, withAlertLock, type Alert } from "../src/alerts.ts";
import { worstPct, type HarnessId, type HarnessReport } from "../src/types.ts";
import claudeNoUsageCopy from "./fixtures/claude-no-usage-copy.json";

const now = new Date("2026-10-10T03:00:00Z");
const HOUR_MS = 60 * 60 * 1000;

async function collectSnapshot(home: string, harness: HarnessId): Promise<HarnessReport> {
  const child = Bun.spawn([process.execPath, "src/cli.ts", "--only", harness, "--no-alerts"], {
    cwd: join(import.meta.dir, ".."),
    // The plugin snapshot stays under HOME even when alert caching uses XDG_CACHE_HOME.
    env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "elsewhere") },
    stdout: "pipe",
  });
  const output = await new Response(child.stdout).text();
  expect(await child.exited).toBe(0);
  const [report] = JSON.parse(output) as HarnessReport[];
  return report!;
}

describe("source errors", () => {
  const adapter = (collect: () => Promise<never>) => ({ harness: "codex" as const, name: "Codex", short: "CX", collect });

  test("a source that does not answer in time is an error marked as timed out", async () => {
    const report = await runAdapter(adapter(() => new Promise<never>(() => {})), now, {}, 10);
    expect(report).toMatchObject({ status: "error", timedOut: true, windows: [], message: "Query timed out." });
  });

  test("any other source failure is an error without the timeout mark", async () => {
    const report = await runAdapter(adapter(async () => { throw new Error("EACCES: permission denied"); }), now, {}, 1_000);
    expect(report).toMatchObject({ status: "error", windows: [], message: "EACCES: permission denied" });
    expect(report.timedOut).toBeUndefined();
  });
});

describe("freshness", () => {
  test("a reading is old only after more than 30 minutes", () => {
    expect(STALE_AFTER_MINUTES).toBe(30);
    expect(isStale(29 * 60_000)).toBe(false);
    expect(isStale(30 * 60_000)).toBe(false);
    expect(isStale(30 * 60_000 + 1)).toBe(true);
    expect(isStale(30.5 * 60_000)).toBe(true);
    expect(isStale(31 * 60_000)).toBe(true);
  });
});

describe("claude", () => {
  test("marks a three-day-old snapshot stale even before the window resets", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      const capturedAt = new Date(time - 72 * HOUR_MS).toISOString();
      const resetsAt = new Date(time + 24 * HOUR_MS).toISOString();
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt,
        rateLimits: [{ kind: "seven_day", percentUsed: 91, resetsAt }],
      }));
      expect(await collectSnapshot(home, "claude")).toMatchObject({
        status: "stale",
        staleAge: "3d",
        message: "Updates when you use Claude Code.",
        dataAsOf: capturedAt,
        windows: [{ id: "seven_day", usedPct: 91, resetsAt }],
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([
    [29, "ok", undefined],
    [31, "stale", "31m"],
  ] as const)("reports a %i-minute-old snapshot as %s (old after more than 30 minutes)", async (ageMinutes, status, staleAge) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt: new Date(time - ageMinutes * 60_000),
        rateLimits: [{ kind: "seven_day", percentUsed: 91, resetsAt: new Date(time + 24 * HOUR_MS) }],
      }));
      const report = await collectSnapshot(home, "claude");
      expect(report.status).toBe(status);
      expect(report.staleAge).toBe(staleAge);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([
    ["a string", { percentUsed: "91" }],
    ["missing", {}],
  ])("reports an invalid reading when the usage percentage is %s", async (_, usage) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt: new Date(time - 72 * HOUR_MS),
        rateLimits: [{ kind: "seven_day", resetsAt: new Date(time + 24 * HOUR_MS), ...usage }],
      }));
      expect(await collectSnapshot(home, "claude")).toMatchObject({
        status: "invalid",
        windows: [],
        message: "The last reading couldn't be understood.",
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([-1, -0.5])("reports an invalid reading for a negative usage percentage (%p), never 0%", async (percentUsed) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt: new Date(time - 60_000),
        rateLimits: [
          { kind: "five_hour", percentUsed, resetsAt: new Date(time + HOUR_MS) },
          { kind: "seven_day", percentUsed: 40, resetsAt: new Date(time + 24 * HOUR_MS) },
        ],
      }));
      expect(await collectSnapshot(home, "claude")).toMatchObject({
        status: "invalid",
        windows: [],
        message: "The last reading couldn't be understood.",
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([
    ["missing", {}],
    ["empty", { kind: "" }],
    ["only whitespace", { kind: "   " }],
    ["not a string", { kind: 5 }],
  ])("reports an invalid reading when a limit's kind is %s, instead of dropping that limit", async (_, kind) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      const resetsAt = new Date(time + HOUR_MS);
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt: new Date(time - 60_000),
        rateLimits: [{ percentUsed: 40, resetsAt, ...kind }, { kind: "seven_day", percentUsed: 55, resetsAt }],
      }));
      expect(await collectSnapshot(home, "claude")).toMatchObject({
        status: "invalid",
        windows: [],
        message: "The last limit saved doesn't say if it's 5-hour or weekly. Use Claude Code once to refresh it.",
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test("reports an invalid reading when the snapshot time cannot be read", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt: "not a time",
        rateLimits: [{ kind: "five_hour", percentUsed: 40 }],
      }));
      expect(await collectSnapshot(home, "claude")).toMatchObject({
        status: "invalid",
        windows: [],
        message: "The last reading couldn't be understood.",
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test("resets windows whose recorded reset time has passed", () => {
    const { windows, dataAsOf } = parseClaude(
      {
        capturedAt: "2026-10-10T01:00:00.000Z",
        rateLimits: [
          { kind: "seven_day", percentUsed: 17, resetsAt: "2026-10-16T14:00:00Z" },
          { kind: "five_hour", percentUsed: 77, resetsAt: "2026-10-10T02:30:00Z" },
        ],
      },
      now,
    );
    expect(windows.map((w) => [w.id, w.label, w.usedPct, w.resetsAt !== undefined, w.windowMinutes])).toEqual([
      ["five_hour", "5h", 0, false, 300],
      ["seven_day", "Week", 17, true, 10080],
    ]);
    expect(dataAsOf).toEqual(new Date("2026-10-10T01:00:00Z"));
  });

  test("clamps an exceeded spend limit and keeps unknown windows last", () => {
    const { windows } = parseClaude(
      {
        capturedAt: "2026-10-10T02:59:00.000Z",
        rateLimits: [
          { kind: "future_window", percentUsed: 5 },
          { kind: "spend_limit", percentUsed: 112.5, resetsAt: "2026-11-01T00:00:00Z" },
        ],
      },
      now,
    );
    expect(windows.map((w) => [w.label, w.usedPct, w.windowMinutes])).toEqual([
      ["Spend limit", 100, undefined],
      ["future_window", 5, undefined],
    ]);
  });

  test("the collector reads the snapshot under HOME and explains an empty one", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    const collect = () => collectSnapshot(home, "claude");
    const write = (rateLimits: unknown[]) =>
      Bun.write(snapshotPath(home), JSON.stringify({ capturedAt: new Date().toISOString(), rateLimits }));
    try {
      expect(await collect()).toMatchObject({ status: "unavailable", message: claudeNoUsageCopy.adapter });
      await write([]);
      expect((await collect()).message).toContain("only on Pro and Max plans");
      await write([{ kind: "five_hour", percentUsed: 12 }]);
      const fresh = await collect();
      expect(fresh.status).toBe("ok");
      expect(fresh.windows.map((w) => w.usedPct)).toEqual([12]);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

});

describe("antigravity", () => {
  test("treats an omitted remainingFraction as exhausted", () => {
    const { windows } = parseAntigravity({
      userStatus: {
        cascadeModelConfigData: {
          clientModelConfigs: [
            { label: "Claude Opus 5.5 (High)", quotaInfo: { resetTime: "2026-10-10T07:00:00Z" } },
            { label: "Gemini 3.1 Pro (Low)", quotaInfo: { remainingFraction: 0.75 } },
          ],
        },
      },
    });
    expect(windows.map((w) => [w.label, w.usedPct])).toEqual([
      ["Claude Opus 5.5 (High)", 100],
      ["Gemini 3.1 Pro (Low)", 25],
    ]);
  });

  test("keeps variants with identical quota readings separate", () => {
    const quotaInfo = { remainingFraction: 0.5, resetTime: "2026-10-10T07:00:00Z" };
    const { windows } = parseAntigravity({
      userStatus: {
        cascadeModelConfigData: {
          clientModelConfigs: [
            { label: "Gemini 3.8 Flash (Low)", modelId: "gemini-3.8-flash-low", quotaInfo },
            { label: "Gemini 3.8 Flash (XHigh)", modelId: "gemini-3.8-flash-xhigh", quotaInfo },
            { label: "Claude Opus 5.5 (Low)", quotaInfo },
          ],
        },
      },
    });
    expect(windows.map(({ id, label, usedPct }) => [id, label, usedPct])).toEqual([
      ["Claude Opus 5.5 (Low)", "Claude Opus 5.5 (Low)", 50],
      ["gemini-3.8-flash-low", "Gemini 3.8 Flash (Low)", 50],
      ["gemini-3.8-flash-xhigh", "Gemini 3.8 Flash (XHigh)", 50],
    ]);
  });

  test("preserves independent resets and skips disabled models", () => {
    const { windows } = parseAntigravity({
      userStatus: {
        cascadeModelConfigData: {
          clientModelConfigs: [
            { label: "Gemini 4 Carbon", disabled: true, quotaInfo: {} },
            { label: "Gemini 4 Hydrogen (Low)", quotaInfo: { remainingFraction: 0.25, resetTime: "2026-10-10T07:00:00Z" } },
            { label: "Gemini 4 Hydrogen (XHigh)", quotaInfo: { remainingFraction: 0.25, resetTime: "2026-10-17T07:00:00Z" } },
            { label: "Gemini 4 Argon", quotaInfo: { remainingFraction: 0.75 } },
          ],
        },
      },
    });
    expect(windows.map(({ label, usedPct, resetsAt }) => [label, usedPct, resetsAt?.toISOString()])).toEqual([
      ["Gemini 4 Hydrogen (Low)", 75, "2026-10-10T07:00:00.000Z"],
      ["Gemini 4 Hydrogen (XHigh)", 75, "2026-10-17T07:00:00.000Z"],
      ["Gemini 4 Argon", 25, undefined],
    ]);
  });
});

describe("copilot", () => {
  const user = (premium: Record<string, unknown>) => ({
    quota_reset_date_utc: "2026-11-01T00:00:00.000Z",
    quota_snapshots: {
      chat: { unlimited: true, percent_remaining: 100 },
      premium_interactions: {
        unlimited: false,
        percent_remaining: 0,
        entitlement: 7000,
        remaining: -336,
        ...premium,
      },
    },
  });
  const overage = { overage_permitted: true, overage_count: 335, overage_entitlement: 500 };
  const summary = {
    usageItems: [
      { product: "Actions", sku: "actions_linux", netAmount: 0, pricePerUnit: 0.006 },
      { product: "Copilot", sku: "coding_agent_ai_unit", netAmount: 0, pricePerUnit: 0.01 },
      { product: "Copilot", sku: "copilot_ai_unit", netAmount: 3.355698134, pricePerUnit: 0.01 },
    ],
  };

  for (const [model, tokenBasedBilling, endpoint] of [
    ["AI credits", true, "ai_credit/usage"],
    ["legacy requests", false, "usage/summary"],
  ] as const) {
    test(`requests the current UTC billing month for ${model}`, async () => {
      const directory = await mkdtemp(join(tmpdir(), "harness-gauge-copilot-"));
      const calls = join(directory, "gh-calls");
      const quota = {
        ...user({ ...overage, token_based_billing: tokenBasedBilling }),
        login: "example-user",
        quota_reset_date_utc: "2027-02-01T00:00:00Z",
      };
      const billing = { usageItems: [{
        product: "Copilot",
        unitType: tokenBasedBilling ? "ai-credits" : "requests",
        pricePerUnit: tokenBasedBilling ? 0.01 : 0.04,
        netAmount: 2.25,
      }] };
      try {
        await writeFile(join(directory, "gh"), String.raw`#!/bin/sh
printf '%s\n' "$@" >> "$HARNESS_GAUGE_GH_CALLS"
if [ "$2" = /copilot_internal/user ]; then
  printf '%s\n' '${JSON.stringify(quota)}'
else
  printf '%s\n' '${JSON.stringify(billing)}'
fi
`, { mode: 0o755 });
        const child = Bun.spawn([process.execPath, "--eval", `
          import { copilot } from "./src/adapters/copilot.ts";
          console.log(JSON.stringify(await copilot.collect(new Date("2027-01-01T00:15:00Z"), {})));
        `], {
          cwd: join(import.meta.dir, ".."),
          env: { PATH: directory, HARNESS_GAUGE_GH_CALLS: calls, TZ: "America/Los_Angeles" },
          stdout: "pipe",
          stderr: "pipe",
        });
        const [stdout, stderr, code] = await Promise.all([child.stdout.text(), child.stderr.text(), child.exited]);
        expect({ code, stderr }).toEqual({ code: 0, stderr: "" });
        expect((await Bun.file(calls).text()).trimEnd().split("\n")).toEqual([
          "api", "/copilot_internal/user",
          "api", `/users/example-user/settings/billing/${endpoint}?year=2027&month=1`,
        ]);
        const report = JSON.parse(stdout) as Pick<HarnessReport, "windows">;
        expect(report.windows.find((window) => window.id === "extra")?.detail)
          .toBe(tokenBasedBilling ? "$2.25/$5.00" : "$2.25/$20.00");
      } finally {
        await rm(directory, { recursive: true, force: true });
      }
    });
  }

  test("labels the current credit allowance and recognizes the Pro+ subscription SKU", () => {
    const current = {
      ...user({ token_based_billing: true, percent_remaining: 72.4, entitlement: 5000, remaining: 3620 }),
      copilot_plan: "individual_pro",
      access_type_sku: "plus_monthly_subscriber_quota",
    };
    const { plan, windows } = parseCopilot(current);
    expect(plan).toBe("Pro+");
    expect(windows).toEqual([{
      id: "premium_interactions",
      label: "AI credits (month)",
      usedPct: 100 - 72.4,
      resetsAt: new Date("2026-11-01T00:00:00.000Z"),
      detail: "1380/5000",
    }]);
  });

  test("calculates AI credit budget progress from paid usage in the billing report", () => {
    const current = { ...user(overage), token_based_billing: true };
    const { windows } = parseCopilot(current, {
      usageItems: [
        { product: "Copilot", unitType: "ai-credits", netAmount: 2 },
        { product: "Copilot AI Credits", unitType: "credits", netAmount: 0.25 },
        { product: "Copilot", unitType: "requests", netAmount: 8 },
        { product: "GitHub Secret Protection", unitType: "ai-credits", netAmount: 10 },
      ],
    });
    expect(windows.find((w) => w.id === "premium_interactions"))
      .toMatchObject({ usedPct: 100, detail: "7000/7000" });
    expect(windows.find((w) => w.id === "extra")).toMatchObject({ usedPct: 45, detail: "$2.25/$5.00" });
  });

  test("uses reported credits when paid usage has not reached the billing report", () => {
    const current = { ...user(overage), token_based_billing: true };
    const pending = { usageItems: [{ product: "Copilot", unitType: "ai-credits", netAmount: 0 }] };
    for (const report of [undefined, pending]) {
      expect(parseCopilot(current, report).windows.find((w) => w.id === "extra"))
        .toMatchObject({ usedPct: 67, detail: "335/500 AI credits" });
    }
    const noOverage = { ...user({ ...overage, overage_count: 0 }), token_based_billing: true };
    expect(parseCopilot(noOverage, pending).windows.find((w) => w.id === "extra"))
      .toMatchObject({ usedPct: 0, detail: "$0.00/$5.00" });
  });

  test("shows the extra budget in dollars from the billing summary", () => {
    const { windows } = parseCopilot(user(overage), summary);
    expect(windows.find((w) => w.id === "extra")).toEqual({
      id: "extra",
      label: "Extra (month)",
      usedPct: 67,
      resetsAt: new Date("2026-11-01T00:00:00.000Z"),
      detail: "$3.36/$5.00",
    });
  });

  test("falls back to units when the billing summary is unavailable", () => {
    const { windows } = parseCopilot(user(overage));
    expect(windows.find((w) => w.id === "extra")?.detail).toBe("335/500");
  });

  test("omits the extra window when overage is not permitted", () => {
    const { windows } = parseCopilot(user({ ...overage, overage_permitted: false }), summary);
    expect(windows.map((w) => [w.id, w.label])).toEqual([["premium_interactions", "Premium (month)"]]);
  });

  test("suggests a scope refresh only when the user scope is missing", () => {
    const missingScope = [
      "gh: Not Found (HTTP 404)",
      'gh: This API operation needs the "user" scope. To request it, run:  gh auth refresh -h github.com -s user',
    ].join("\n");
    expect(billingFailureMessage(missingScope, 1)).toBe(
      "Run `gh auth refresh -h github.com -s user` to see extra spend in dollars.",
    );
    expect(billingFailureMessage("gh: Server Error (HTTP 502)\n", 1)).toBe(
      "Extra spend shown in units. Billing request failed: gh: Server Error (HTTP 502)",
    );
    expect(billingFailureMessage("", 143)).toBe(
      "Extra spend shown in units. Billing request failed: gh exited with code 143",
    );
  });
});

describe("codex", () => {
  const event = (ts: string, rateLimits: unknown) =>
    JSON.stringify({ timestamp: ts, type: "event_msg", payload: { type: "token_count", rate_limits: rateLimits } });

  test("marks a two-day-old session snapshot stale even before the window resets", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      const timestamp = new Date(time - 48 * HOUR_MS);
      const day = timestamp.toISOString().slice(0, 10).split("-");
      const path = join(home, ".codex", "sessions", ...day, "session.jsonl");
      const resetsAt = Math.floor((time + 24 * HOUR_MS) / 1000);
      await Bun.write(path, event(timestamp.toISOString(), {
        primary: { used_percent: 84, window_minutes: 10080, resets_at: resetsAt },
      }) + "\n");
      await utimes(path, timestamp, timestamp);
      expect(await collectSnapshot(home, "codex")).toMatchObject({
        status: "stale",
        staleAge: "2d",
        message: "Updates when you use Codex.",
        dataAsOf: timestamp.toISOString(),
        windows: [{ id: "primary", usedPct: 84, resetsAt: new Date(resetsAt * 1000).toISOString() }],
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([
    ["a string", "84"],
    ["null", null],
    ["missing", undefined],
  ])("reports an invalid reading when the usage percentage is %s", async (_, usedPercent) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const path = join(home, ".codex", "sessions", "session.jsonl");
      await Bun.write(path, event(new Date().toISOString(), {
        primary: { used_percent: usedPercent, window_minutes: 300 },
      }) + "\n");
      expect(await collectSnapshot(home, "codex")).toMatchObject({ status: "invalid", windows: [], message: "The last reading couldn't be understood." });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([-1, -0.5])("reports an invalid reading for a negative usage percentage (%p), never 0%", async (usedPercent) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const path = join(home, ".codex", "sessions", "session.jsonl");
      await Bun.write(path, event(new Date().toISOString(), {
        primary: { used_percent: usedPercent, window_minutes: 300 },
        secondary: { used_percent: 20, window_minutes: 10080 },
      }) + "\n");
      expect(await collectSnapshot(home, "codex")).toMatchObject({
        status: "invalid",
        windows: [],
        message: "The last reading couldn't be understood.",
      });
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test("rejects a non-finite usage percentage", () => {
    expect(() => parseCodex({
      timestamp: now,
      rateLimits: { primary: { used_percent: Infinity } },
    }, now)).toThrow("The last reading couldn't be understood.");
  });

  test("uses the last complete event with rate limits", () => {
    const jsonl = [
      event("2026-10-09T10:00:00Z", { primary: { used_percent: 10, window_minutes: 300 } }),
      event("2026-10-09T11:00:00Z", { primary: { used_percent: 20, window_minutes: 300 } }),
      event("2026-10-09T12:00:00Z", null),
      '{"timestamp":"2026-10-09T13:00:00Z","payload":{"rate_limits":{"primary"',
    ].join("\n");
    const snapshot = findLatestSnapshot(jsonl);
    expect(snapshot?.timestamp.toISOString()).toBe("2026-10-09T11:00:00.000Z");
    expect(snapshot?.rateLimits.primary?.used_percent).toBe(20);
  });

  test("reports a window whose reset already passed as empty", () => {
    const past = Math.floor(now.getTime() / 1000) - 60;
    const future = past + 3600;
    const { windows } = parseCodex(
      {
        timestamp: new Date("2026-10-09T12:00:00Z"),
        rateLimits: {
          primary: { used_percent: 90, window_minutes: 300, resets_at: past },
          secondary: { used_percent: 40, window_minutes: 10080, resets_at: future },
        },
      },
      now,
    );
    expect(windows.map((w) => [w.label, w.usedPct, w.windowMinutes])).toEqual([["5h", 0, 300], ["Week", 40, 10080]]);
  });

  test("reports each window's length, so a weekly-only account is told apart by duration, not position", () => {
    const { windows } = parseCodex(
      {
        timestamp: now,
        rateLimits: { primary: { used_percent: 22, window_minutes: 10080 }, secondary: null },
      },
      now,
    );
    expect(windows.map((w) => [w.id, w.windowMinutes])).toEqual([["primary", 10080]]);
    const unknown = parseCodex({ timestamp: now, rateLimits: { primary: { used_percent: 5 } } }, now);
    expect(unknown.windows[0]?.windowMinutes).toBeUndefined();
  });

  test.each([
    [300, 300], [10080, 10080], [300.5, undefined], [0, undefined], [-300, undefined],
    [Number.NaN, undefined], [Infinity, undefined], ["300", undefined], [null, undefined], [undefined, undefined],
  ] as const)("keeps window_minutes %p only as a positive whole number", (raw) => {
    expect(windowMinutes(raw)).toBe(typeof raw === "number" && Number.isInteger(raw) && raw > 0 ? raw : undefined);
  });

  test.each([[300, 300], [10080, 10080], [null, undefined], [undefined, undefined]] as const)(
    "reads a window_minutes of %p as a length or as an unknown window",
    (raw, expected) => {
      const { windows } = parseCodex({ timestamp: now, rateLimits: { primary: { used_percent: 5, window_minutes: raw as never } } }, now);
      expect(windows[0]?.windowMinutes).toBe(expected);
    },
  );

  test.each([[300.5], [0], [-300], [Number.NaN], [Infinity], ["300"]] as const)(
    "reports an invalid reading for a malformed window_minutes %p, never an unknown window",
    (raw) => {
      // With a valid weekly window beside it, accepting it as unknown would show Codex as weekly-only.
      expect(() => parseCodex({ timestamp: now, rateLimits: {
        primary: { used_percent: 5, window_minutes: raw as never },
        secondary: { used_percent: 20, window_minutes: 10080 },
      } }, now)).toThrow("The last reading couldn't be understood.");
    },
  );

  test("a malformed Codex window length makes Codex invalid and leaves the Claude Code reading intact in the JSON", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      await Bun.write(snapshotPath(home), JSON.stringify({
        capturedAt: new Date(time - 60_000),
        rateLimits: [{ kind: "five_hour", percentUsed: 45, resetsAt: new Date(time + 2 * HOUR_MS) }],
      }));
      await Bun.write(join(home, ".codex", "sessions", "session.jsonl"), event(new Date(time - 60_000).toISOString(), {
        primary: { used_percent: 12, window_minutes: 300.5, resets_at: Math.floor((time + HOUR_MS) / 1000) },
        secondary: { used_percent: 20, window_minutes: 10080 },
      }) + "\n");
      const child = Bun.spawn([process.execPath, "src/cli.ts", "--no-alerts"], {
        cwd: join(import.meta.dir, ".."),
        env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: join(home, "cache") },
        stdout: "pipe",
      });
      const reports = JSON.parse(await new Response(child.stdout).text()) as HarnessReport[];
      expect(await child.exited).toBe(0);
      expect(reports.map((r) => [r.harness, r.status, r.windows.map((w) => [w.usedPct, w.windowMinutes ?? null])])).toEqual([
        ["claude", "ok", [[45, 300]]],
        ["codex", "invalid", []],
      ]);
      expect(reports[1]?.message).toBe("The last reading couldn't be understood.");
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test.each([
    [29, "ok", undefined],
    [31, "stale", "31m"],
  ] as const)("reports a %i-minute-old session as %s (old after more than 30 minutes)", async (ageMinutes, status, staleAge) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const time = Date.now();
      const timestamp = new Date(time - ageMinutes * 60_000);
      const path = join(home, ".codex", "sessions", "session.jsonl");
      await Bun.write(path, event(timestamp.toISOString(), {
        primary: { used_percent: 12, window_minutes: 300, resets_at: Math.floor((time + HOUR_MS) / 1000) },
      }) + "\n");
      const report = await collectSnapshot(home, "codex");
      expect(report.status).toBe(status);
      expect(report.staleAge).toBe(staleAge);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });
});

describe("cursor", () => {
  const jwtFor = (sub: string) => {
    const header = Buffer.from(JSON.stringify({ alg: "none", typ: "JWT" })).toString("base64url");
    const payload = Buffer.from(JSON.stringify({ sub, aud: "https://cursor.com", type: "session" })).toString(
      "base64url",
    );
    return `${header}.${payload}.sig`;
  };

  test("reads the plan from the current period, which may be weekly", () => {
    const { windows, plan } = parseCursor({
      summary: {
        billingCycleEnd: "2026-11-01T00:00:00.000Z",
        membershipType: "premium",
        individualUsage: {
          // Calendar-month snapshot that lags behind the weekly included usage.
          plan: { enabled: true, used: 0, limit: 4615, remaining: 4615, totalPercentUsed: 0 },
          onDemand: { enabled: false, used: 0, limit: null, remaining: null },
        },
      },
      period: {
        billingCycleStart: "1792264450278",
        billingCycleEnd: "1792869250278",
        enabled: true,
        planUsage: { autoPercentUsed: 15.9, apiPercentUsed: 0, totalPercentUsed: 15.9 },
      },
    });
    expect(plan).toBe("Premium");
    expect(windows).toEqual([
      {
        id: "plan",
        label: "Week",
        usedPct: 15.9,
        resetsAt: new Date("2026-10-24T19:14:10.278Z"),
      },
    ]);
  });

  test("labels a monthly current period as Plan and keeps on-demand remaining", () => {
    const { windows, plan } = parseCursor({
      summary: {
        billingCycleEnd: "2026-11-01T00:00:00.000Z",
        membershipType: "pro",
        individualUsage: {
          plan: { enabled: true, used: 600, limit: 2000, remaining: 1400, totalPercentUsed: 30 },
          onDemand: { enabled: true, used: 2309, limit: 5000, remaining: 2691 },
        },
      },
      period: {
        billingCycleStart: String(Date.parse("2026-10-01T00:00:00.000Z")),
        billingCycleEnd: String(Date.parse("2026-11-01T00:00:00.000Z")),
        enabled: true,
        planUsage: { totalPercentUsed: 30 },
      },
    });
    expect(plan).toBe("Pro");
    expect(windows).toHaveLength(2);
    expect(windows[0]).toEqual({
      id: "plan",
      label: "Plan",
      usedPct: 30,
      resetsAt: new Date("2026-11-01T00:00:00.000Z"),
    });
    expect(windows[1]).toMatchObject({
      id: "extra",
      label: "Extra",
      resetsAt: new Date("2026-11-01T00:00:00.000Z"),
      detail: "$26.91/$50.00",
    });
    expect(windows[1]!.usedPct).toBeCloseTo(46.18, 2);
  });

  test("falls back to the summary plan, in dollars, when the period has no usage", () => {
    const { windows } = parseCursor({
      summary: {
        billingCycleEnd: "2026-11-01T00:00:00.000Z",
        individualUsage: {
          plan: { enabled: true, used: 600, limit: 2000, remaining: 1400, totalPercentUsed: 30 },
        },
      },
      period: { enabled: false },
    });
    expect(windows).toEqual([
      {
        id: "plan",
        label: "Plan",
        usedPct: 30,
        resetsAt: new Date("2026-11-01T00:00:00.000Z"),
        detail: "$14.00/$20.00",
      },
    ]);
  });

  test("shows individual unlimited spend instead of the pooled budget", () => {
    const { windows } = parseCursor({
      summary: {
        membershipType: "enterprise",
        individualUsage: {
          plan: { enabled: true, used: 100, limit: 100, remaining: 0, totalPercentUsed: 100 },
          onDemand: { enabled: true, used: 10, limit: null, remaining: null },
        },
        teamUsage: {
          onDemand: { enabled: true, used: 1000, limit: 4000, remaining: 3000 },
        },
      },
      period: {},
    });
    expect(windows.map((w) => [w.id, w.detail, w.usedPct === null ? null : Math.round(w.usedPct)])).toEqual([
      ["plan", "$0.00/$1.00", 100],
      ["extra", "$0.10 spent - no limit", null],
    ]);
  });

  test("uses individual period budget before pooled summary and period values", () => {
    const report = parseCursor({
      summary: { teamUsage: { onDemand: { enabled: true, limit: 10000, used: 100 } } },
      period: { spendLimitUsage: {
        individualLimit: 5000, individualUsed: 2000, individualRemaining: 3000,
        pooledLimit: 10000, pooledUsed: 100, pooledRemaining: 9900, limitType: "individual",
      } },
    });
    expect(report.windows).toEqual([
      { id: "extra", label: "Extra", usedPct: 40,
        detail: "$30.00/$50.00", resetsAt: undefined },
    ]);
  });

  test("keeps usable summary values and falls back for malformed buckets", () => {
    const period = { spendLimitUsage: { individualLimit: 5000, individualRemaining: 3000 } };
    expect(parseCursor({ summary: { individualUsage: {
      onDemand: { enabled: true, limit: 1000, used: 100 },
    } }, period }).windows[0]?.detail).toBe("$9.00/$10.00");
    for (const limit of [undefined, -1, NaN, Infinity]) {
      expect(parseCursor({ summary: { individualUsage: {
        onDemand: { enabled: true, limit, used: 100 },
      } }, period }).windows[0]?.detail).toBe("$30.00/$50.00");
    }
  });

  test("supports unlimited period spend, zero caps and pooled fallback", () => {
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      individualLimit: null, individualUsed: 750, limit: 10000, used: 5000,
    } } }).windows[0]).toMatchObject({ usedPct: null, detail: "$7.50 spent - no limit" });
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      individualLimit: 0, individualUsed: 0, individualRemaining: 0,
      limit: 10000, used: 5000,
    } } }).windows).toEqual([]);
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      pooledLimit: 10000, pooledUsed: 2500, pooledRemaining: 7500,
    } } }).windows[0]).toMatchObject({ usedPct: 25, detail: "$75.00/$100.00" });
  });

  test("never resurrects explicitly disabled or zero-cap summary budgets", () => {
    for (const bucket of [
      { enabled: false, limit: null, used: 0 },
      { enabled: false, limit: 5000, used: 0 },
      { enabled: true, limit: 0, used: 0 },
    ]) {
      for (const individualLimit of [null, 5000]) {
        expect(parseCursor({ summary: { individualUsage: { onDemand: bucket } },
          period: { spendLimitUsage: { individualLimit, individualUsed: 0 } },
        }).windows).toEqual([]);
      }
    }
    expect(parseCursor({ summary: { teamUsage: { onDemand: { enabled: false } } },
      period: { spendLimitUsage: { limitType: "team", pooledLimit: 5000, pooledUsed: 1000 } },
    }).windows).toEqual([]);
  });

  test("selects pooled period budgets using limitType instead of individual placeholders", () => {
    for (const limitType of ["team", "pooled"]) {
      for (const individualLimit of [0, null]) {
        expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
          limitType, individualLimit, individualUsed: 0,
          pooledLimit: 5000, pooledUsed: 1000, pooledRemaining: 4000,
        } } }).windows[0]).toMatchObject({ usedPct: 20, detail: "$40.00/$50.00" });
      }
    }
  });

  test("restores team summary fallback when individual on-demand is unavailable", () => {
    const report = parseCursor({ summary: {
      individualUsage: { onDemand: { enabled: false, limit: null, used: 0 } },
      teamUsage: { onDemand: { enabled: true, limit: 4000, used: 1000 } },
    }, period: { spendLimitUsage: { individualLimit: 5000, individualUsed: 0 } } });
    expect(report.windows[0]).toMatchObject({ usedPct: 25, detail: "$30.00/$40.00" });
  });

  test("keeps period namespaces coherent and routes generic fields by limitType", () => {
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      pooledLimit: null, limit: 5000, used: 1000, remaining: 4000,
    } } }).windows[0]).toMatchObject({ usedPct: 20, detail: "$40.00/$50.00" });
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      pooledLimit: 10000, pooledUsed: 2000, remaining: 3000,
    } } }).windows[0]).toMatchObject({ usedPct: 20, detail: "$80.00/$100.00" });
    const summary = { teamUsage: { onDemand: { enabled: true, limit: 10000, used: 100 } } };
    expect(parseCursor({ summary, period: { spendLimitUsage: {
      limitType: "individual", limit: 5000, used: 1000,
    } } }).windows[0]).toMatchObject({ usedPct: 20, detail: "$40.00/$50.00" });
    expect(parseCursor({ summary, period: { spendLimitUsage: {
      limitType: "team", limit: 5000, used: 1000,
    } } }).windows[0]).toMatchObject({ usedPct: 1, detail: "$99.00/$100.00" });
  });

  test("does not infer unlimited period spend from a remaining field alone", () => {
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      individualLimit: null, individualRemaining: 0,
    } } }).windows).toEqual([]);
    expect(parseCursor({ summary: {}, period: { spendLimitUsage: {
      limitType: "unknown", limit: 5000, used: 1000,
    } } }).windows[0]).toMatchObject({ usedPct: 20, detail: "$40.00/$50.00" });
  });

  test("defaults omitted summary spend to zero but requires period usage evidence", () => {
    for (const limit of [null, 5000]) {
      const report = parseCursor({ summary: { individualUsage: {
        onDemand: { enabled: true, limit },
      } }, period: {} });
      expect(report.windows[0]).toMatchObject(limit === null
        ? { usedPct: null, detail: "$0.00 spent - no limit" }
        : { usedPct: 0, detail: "$50.00/$50.00" });
      expect(parseCursor({ summary: {}, period: { spendLimitUsage: { individualLimit: limit } } })
        .windows).toEqual([]);
      for (const used of [NaN, Infinity, -1]) {
        expect(parseCursor({ summary: { individualUsage: { onDemand: { enabled: true, limit, used } } },
          period: {},
        }).windows).toEqual([]);
      }
    }
  });

  const grant = { totalCents: "1000", remainingCents: "250", expiresAtMs: "1893456000000", displayName: "Promo" };

  test("aggregates active grants and drops invalid siblings individually", () => {
    const report = parseCursor({ summary: {}, period: {}, now, grants: { grants: [
      grant, { ...grant, totalCents: 2000, remainingCents: 1000 },
      null, {}, { ...grant, expiresAtMs: now.getTime() },
      { ...grant, totalCents: "NaN" }, { ...grant, remainingCents: -1 },
      { ...grant, remainingCents: 1001 }, { ...grant, totalCents: true },
      { ...grant, expiresAtMs: "" }, { ...grant, totalCents: "9007199254740993" },
    ] } });
    expect(report.windows).toEqual([
      { id: "credits", label: "Credits", usedPct: (1 - 1250 / 3000) * 100,
        creditBalance: true, detail: "$12.50/$30.00" },
    ]);
  });

  test("includes non-expiring grants and defaults omitted proto3 remainingCents to zero", () => {
    const report = parseCursor({ summary: {}, period: {}, now, grants: { grants: [
      { totalCents: "1000", remainingCents: "250" },
      { totalCents: 1000, remainingCents: 500, expiresAtMs: null },
      { totalCents: 1000, expiresAtMs: grant.expiresAtMs },
    ] } });
    expect(report.windows[0]).toMatchObject({ usedPct: 75, detail: "$7.50/$30.00" });
    for (const expiresAtMs of ["", "NaN", -1, 0, now.getTime(), 8.64e15 + 1]) {
      expect(parseCursor({ summary: {}, period: {}, now,
        grants: { grants: [{ ...grant, expiresAtMs }] },
      }).windows).toEqual([]);
    }
    expect(parseCursor({ summary: {}, period: {}, now,
      grants: { grants: [{ ...grant, remainingCents: null }] },
    }).windows).toEqual([]);
  });

  test("omits missing and malformed grants while preserving usage", () => {
    for (const grants of [undefined, null, [], {}, { grants: null }, { grants: {} }, { grants: [null] }]) {
      const report = parseCursor({ summary: { individualUsage: {
        plan: { enabled: true, totalPercentUsed: 30 },
      } }, period: {}, grants, now });
      expect(report.status).toBe("ok");
      expect(report.windows.map(w => w.id)).toEqual(["plan"]);
    }
  });

  test("keeps capped Extra in the headline and excludes Credits", () => {
    const parsed = parseCursor({ summary: { individualUsage: {
      plan: { enabled: true, totalPercentUsed: 30 },
      onDemand: { enabled: true, limit: 1000, used: 990 },
    } }, period: {}, grants: { grants: [{ ...grant, remainingCents: 0 }] }, now });
    const report: HarnessReport = { ...parsed, harness: "cursor", name: "Cursor", short: "CU" };
    expect(worstPct(report)).toBe(99);
    const onlyExtra = { ...report, windows: report.windows.filter(w => w.id !== "plan") };
    expect(worstPct(onlyExtra)).toBe(99);
    const onlyCredits = { ...report, windows: report.windows.filter(w => w.id === "credits") };
    expect(worstPct(onlyCredits)).toBeUndefined();
  });

  test("capped Cursor Extra stays out of v1 alert state", () => {
    const report = (used: number): HarnessReport => ({
      ...parseCursor({ summary: { individualUsage: {
        onDemand: { enabled: true, limit: 1000, used },
      } }, period: {} }), harness: "cursor", name: "Cursor", short: "CU",
    });
    expect(worstPct(report(800))).toBe(80);
    for (const used of [800, 900, 950]) {
      expect(evaluateAlerts([report(used)], {})).toEqual({ alerts: [], next: {} });
    }
    expect(worstPct({ ...report(0), windows: [{ id: "extra", label: "Extra", usedPct: null }] })).toBeUndefined();
  });

  test("fetches grants with bearer authentication and fails softly", async () => {
    const realFetch = globalThis.fetch;
    try {
      for (const result of ["ok", "http", "redirect", "network", "json", "malformed"]) {
        const requests: { url: string; init?: RequestInit }[] = [];
        globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
          const url = String(input);
          const headers = new Headers(init?.headers);
          if (url.startsWith("https://cursor.com/")) {
            expect(headers.get("Authorization")).toBeNull();
            return Response.json(url.endsWith("usage-summary")
              ? { individualUsage: { plan: { enabled: true, totalPercentUsed: 30 } } } : {});
          }
          if (url.endsWith("/GetUserPrepaidBilling")) return Response.json({});
          requests.push({ url, init });
          if (result === "network") throw new Error("offline");
          if (result === "http") return new Response(null, { status: 403 });
          if (result === "redirect") return new Response(null, { status: 302, headers: { Location: "https://example.com" } });
          if (result === "json") return new Response("not json");
          return Response.json(result === "ok" ? { grants: [grant] } : { grants: "invalid" });
        }) as typeof fetch;
        const report = await collectCursor("fixture-cookie", "fixture-token", now);
        expect(requests).toHaveLength(1);
        const { url, init } = requests[0]!;
        const headers = new Headers(init?.headers);
        expect(url).toBe("https://api2.cursor.sh/aiserver.v1.DashboardService/GetCreditGrantsBalance");
        expect(headers.get("Authorization")).toBe("Bearer fixture-token");
        expect(headers.get("Cookie")).toBeNull();
        expect(headers.get("Content-Type")).toBe("application/json");
        expect(headers.get("Connect-Protocol-Version")).toBe("1");
        expect(init?.method).toBe("POST");
        expect(init?.body).toBe("{}");
        expect(init?.redirect).toBe("manual");
        expect(report.status).toBe("ok");
        expect(report.windows.map(w => w.id)).toEqual(result === "ok" ? ["plan", "credits"] : ["plan"]);
        if (result === "ok") {
          const expired = await collectCursor("fixture-cookie", "fixture-token", new Date("2031-01-01"));
          expect(expired.windows.map(w => w.id)).toEqual(["plan"]);
        }
      }
    } finally {
      globalThis.fetch = realFetch;
    }
  });

  test("prefers included spend over the weighted model percentage", () => {
    const { windows } = parseCursor({
      summary: {},
      period: {
        billingCycleEnd: "1792869250278",
        enabled: true,
        planUsage: { includedSpend: 1516, limit: 2000, remaining: 484, totalPercentUsed: 3.06 },
      },
    });
    expect(windows).toEqual([
      {
        id: "plan",
        label: "Plan",
        usedPct: 75.8,
        resetsAt: new Date("2026-10-24T19:14:10.278Z"),
        detail: "$4.84/$20.00",
      },
    ]);
  });

  test("keeps the summary when the current-period request fails", async () => {
    const realFetch = globalThis.fetch;
    globalThis.fetch = (async (input: string | URL | Request) => {
      const url = String(input instanceof Request ? input.url : input);
      if (url.endsWith("/api/usage-summary")) {
        return Response.json({
          membershipType: "pro",
          individualUsage: {
            plan: { enabled: true, used: 600, limit: 2000, remaining: 1400, totalPercentUsed: 30 },
          },
        });
      }
      return new Response("bad request", { status: 400 });
    }) as typeof fetch;
    try {
      const report = await collectCursor("WorkosCursorSessionToken=x", "fixture-token", now);
      expect(report.windows.map((w) => [w.id, w.usedPct, w.detail])).toEqual([["plan", 30, "$14.00/$20.00"]]);
    } finally {
      globalThis.fetch = realFetch;
    }
  });

  test("omits windows when the plan is unlimited", () => {
    const report = parseCursor({ summary: { isUnlimited: true, membershipType: "ultra" }, period: {} });
    expect(report).toMatchObject({ plan: "Ultra", windows: [], message: "Unlimited plan." });
  });

  test("keeps credit grants on unlimited plans", () => {
    const report = parseCursor({ summary: { isUnlimited: true }, period: {}, grants: { grants: [grant] }, now });
    expect(report.windows.map(w => w.id)).toEqual(["credits"]);
    expect(report.message).toBe("Unlimited plan.");
  });

  test("builds the WorkosCursorSessionToken cookie from the JWT sub", () => {
    const prefixed = jwtFor("auth0|user_01ABC");
    expect(sessionCookie(prefixed)).toBe(
      `WorkosCursorSessionToken=${encodeURIComponent(`user_01ABC::${prefixed}`)}`,
    );
    const bare = jwtFor("user_01DEF");
    expect(sessionCookie(bare)).toBe(
      `WorkosCursorSessionToken=${encodeURIComponent(`user_01DEF::${bare}`)}`,
    );
    const nested = jwtFor("github|auth0|user_01GHI");
    expect(sessionCookie(nested)).toBe(
      `WorkosCursorSessionToken=${encodeURIComponent(`user_01GHI::${nested}`)}`,
    );
  });

  test("normalizes a UTF-16LE access token blob", () => {
    const token = jwtFor("user_01XYZ");
    const utf16 = Buffer.from(token, "utf16le");
    expect(normalizeAccessToken(utf16)).toBe(token);
    expect(normalizeAccessToken(Buffer.from(token, "utf8").toString("utf8"))).toBe(token);
  });

  test("reads the IDE access token from state.vscdb", async () => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-cursor-home-"));
    const token = jwtFor("github|user_01TEST");
    // CI often sets XDG_CONFIG_HOME; an overridden home must still win on Linux.
    const prevXdg = process.env.XDG_CONFIG_HOME;
    process.env.XDG_CONFIG_HOME = join(tmpdir(), "harness-gauge-xdg-elsewhere");
    try {
      // Match ideStatePaths: Darwin → Application Support; else → home/.config
      // (XDG_CONFIG_HOME is ignored when `home` is overridden).
      const dir =
        platform() === "darwin"
          ? join(home, "Library", "Application Support", "Cursor", "User", "globalStorage")
          : join(home, ".config", "Cursor", "User", "globalStorage");
      await mkdir(dir, { recursive: true });
      const dbPath = join(dir, "state.vscdb");
      {
        using db = new Database(dbPath);
        db.run("CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value BLOB)");
        db.run("INSERT INTO ItemTable (key, value) VALUES (?, ?)", ["cursorAuth/accessToken", token]);
      }

      expect(await readIdeAccessToken(home)).toBe(token);
    } finally {
      if (prevXdg === undefined) delete process.env.XDG_CONFIG_HOME;
      else process.env.XDG_CONFIG_HOME = prevXdg;
      await rm(home, { recursive: true, force: true });
    }
  });

  test("the v1 collector does not offer Cursor", async () => {
    const cli = join(import.meta.dir, "..", "src", "cli.ts");
    const child = Bun.spawn([process.execPath, cli, "--only", "cursor", "--no-alerts"], {
      stdout: "pipe",
      stderr: "pipe",
    });
    expect(await child.exited).toBe(2);
    expect(await new Response(child.stdout).text()).toBe("");
    expect(await new Response(child.stderr).text()).toBe(
      "harness-gauge: cursor isn't supported in this version. Use --only claude or --only codex.\n",
    );
  });
});

describe("alerts", () => {
  const report = (usedPct: number, resetsAt = new Date("2026-10-10T05:30:00.112Z")): HarnessReport => ({
    harness: "claude",
    name: "Claude Code",
    short: "CC",
    status: "ok",
    windows: [{ id: "five_hour", label: "5h", windowMinutes: 300, usedPct, resetsAt }],
  });

  const at = new Date("2026-10-10T03:20:00Z");
  const codexPrimary = (usedPct: number, minutes: number, resetsAt?: Date): HarnessReport => ({
    harness: "codex", name: "Codex", short: "CX",
    ...parseCodex({ timestamp: at, rateLimits: { primary: {
      used_percent: usedPct, window_minutes: minutes, resets_at: resetsAt && resetsAt.getTime() / 1000,
    } } }, at),
  });

  test("notifies once per threshold per window and re-arms on a new window", () => {
    const first = evaluateAlerts([report(82)], {}, at);
    expect(first.alerts).toEqual([{ title: "Claude Code: 80% of 5-hour limit used", body: "Already at 82%. Resets in 2h 10m." }]);

    // The next evaluation of the same window repeats nothing, even with reset jitter.
    expect(evaluateAlerts([report(82)], first.next, at).alerts).toEqual([]);
    const jittered = evaluateAlerts([report(85, new Date("2026-10-10T05:30:00.301Z"))], first.next, at);
    expect(jittered.alerts).toEqual([]);

    const critical = evaluateAlerts([report(96)], jittered.next, at);
    expect(critical.alerts).toEqual([{ title: "Claude Code: 95% of 5-hour limit used", body: "Already at 96%. Resets in 2h 10m." }]);
    expect(evaluateAlerts([report(99)], critical.next, at).alerts).toEqual([]);

    const nextWindow = evaluateAlerts([report(81, new Date("2026-10-10T10:30:00Z"))], critical.next, at);
    expect(nextWindow.alerts.map((a) => a.title)).toEqual(["Claude Code: 80% of 5-hour limit used"]);
  });

  test("leaves the reset out when the source has no reset time", () => {
    const noReset: HarnessReport = { ...report(80), windows: [{ id: "five_hour", label: "5h", windowMinutes: 300, usedPct: 80 }] };
    expect(evaluateAlerts([noReset], {}, at).alerts).toEqual([{ title: "Claude Code: 80% of 5-hour limit used", body: "Already at 80%." }]);
  });

  test("alerts at 80 and 95 but not at 79", () => {
    const titles = (pct: number) => evaluateAlerts([report(pct)], {}, at).alerts.map((a) => a.title);
    expect(titles(79)).toEqual([]);
    expect(titles(79.9)).toEqual([]);
    expect(titles(80)).toEqual(["Claude Code: 80% of 5-hour limit used"]);
    expect(titles(94.9)).toEqual(["Claude Code: 80% of 5-hour limit used"]);
    expect(titles(95)).toEqual(["Claude Code: 95% of 5-hour limit used"]);
  });

  test.each(["stale", "invalid"] as const)("%s readings preserve sent state and leave fresh crossings due", async (status) => {
    const first = evaluateAlerts([report(82)], {}, at);
    const sent: Alert[] = [];
    const send = async (alert: Alert) => { sent.push(alert); return true; };
    const saved = await deliverAlerts([{ ...report(96), status }], first.next, at, send);
    expect(sent).toEqual([]);
    expect(saved).toEqual(first.next);

    await deliverAlerts([report(96)], saved, at, send);
    expect(sent.map((alert) => alert.title)).toEqual(["Claude Code: 95% of 5-hour limit used"]);
  });

  test("a stale 96% reading whose window already reset sends no alert", () => {
    const captured = new Date(at.getTime() - 3 * 24 * HOUR_MS);
    const resetPast = new Date(at.getTime() - 24 * HOUR_MS);
    const claudeReport: HarnessReport = {
      ...parseClaude({ capturedAt: captured.toISOString(), rateLimits: [
        { kind: "seven_day", percentUsed: 96, resetsAt: resetPast.toISOString() },
      ] } as Parameters<typeof parseClaude>[0], at),
      harness: "claude", name: "Claude Code", short: "CC", status: "stale", staleAge: "3d",
    };
    const codexReport: HarnessReport = {
      ...parseCodex({ timestamp: captured, rateLimits: {
        primary: { used_percent: 96, window_minutes: 300, resets_at: resetPast.getTime() / 1000 },
      } } as Parameters<typeof parseCodex>[0], at),
      harness: "codex", name: "Codex", short: "CX", status: "stale", staleAge: "3d",
    };
    expect(claudeReport.windows[0]).toMatchObject({ usedPct: 0, resetsAt: undefined });
    expect(codexReport.windows[0]).toMatchObject({ usedPct: 0, resetsAt: undefined });
    expect(evaluateAlerts([claudeReport, codexReport], {}, at).alerts).toEqual([]);
  });

  test("reset jitter across a bucket boundary does not re-alert", () => {
    const first = evaluateAlerts([report(82, new Date("2026-10-10T05:34:59.999Z"))], {}, at);
    expect(first.alerts).toHaveLength(1);
    const jittered = evaluateAlerts([report(83, new Date("2026-10-10T05:35:00.001Z"))], first.next, at);
    expect(jittered.alerts).toEqual([]);
    const back = evaluateAlerts([report(84, new Date("2026-10-10T05:34:59.998Z"))], jittered.next, at);
    expect(back.alerts).toEqual([]);
  });

  test("a window resetting ten minutes after the last one alerts again", () => {
    const first = evaluateAlerts([report(82, new Date("2026-10-10T05:30:00Z"))], {}, at);
    expect(first.alerts).toHaveLength(1);
    expect(Object.keys(first.next)).toEqual([`claude:five_hour:fiveHour:t${Date.parse("2026-10-10T05:30:00Z")}`]);
    const adjacent = evaluateAlerts([report(82, new Date("2026-10-10T05:40:00Z"))], first.next, at);
    expect(adjacent.alerts.map((a) => a.title)).toEqual(["Claude Code: 80% of 5-hour limit used"]);
    // Jitter within two minutes is still the same window.
    const jittered = evaluateAlerts([report(83, new Date("2026-10-10T05:41:59Z"))], adjacent.next, at);
    expect(jittered.alerts).toEqual([]);
  });

  test.each([
    ["without a reset", undefined],
    ["with the same reset", new Date("2026-10-10T05:30:00Z")],
  ] as const)("Codex primary keeps its 5-hour and weekly crossings separate %s", (_label, reset) => {
    const fiveHour = codexPrimary(82, 300, reset);
    const weekly = codexPrimary(82, 10080, reset);
    const first = evaluateAlerts([fiveHour], {}, at);
    expect(first.alerts.map(({ title }) => title)).toEqual(["Codex: 80% of 5-hour limit used"]);
    const second = evaluateAlerts([weekly], first.next, at);
    expect(second.alerts.map(({ title }) => title)).toEqual(["Codex: 80% of weekly limit used"]);
    const resetKey = reset ? `t${reset.getTime()}` : "none";
    expect(second.next).toEqual({
      [`codex:primary:fiveHour:${resetKey}`]: 80,
      [`codex:primary:weekly:${resetKey}`]: 80,
    });
    const back = evaluateAlerts([fiveHour], second.next, at);
    expect(back.alerts).toEqual([]);
    expect(evaluateAlerts([weekly], back.next, at).alerts).toEqual([]);
  });

  const sharedReset = new Date("2026-10-10T05:30:00Z");
  test.each([
    ["none", undefined],
    [`t${sharedReset.getTime()}`, sharedReset],
    [String(Math.round(sharedReset.getTime() / 600_000)), sharedReset],
  ] as const)("Codex migrates old primary key %s before switching from 5-hour to weekly", (oldReset, reset) => {
    const old = { [`codex:primary:${oldReset}`]: 80 };
    const first = evaluateAlerts([codexPrimary(85, 300, reset)], old, at);
    expect(first.alerts).toEqual([]);
    const weekly = codexPrimary(85, 10080, reset);
    const second = evaluateAlerts([weekly], first.next, at);
    expect(second.alerts.map(({ title }) => title)).toEqual(["Codex: 80% of weekly limit used"]);
    const resetKey = reset ? `t${reset.getTime()}` : "none";
    expect(first.next).toEqual({ [`codex:primary:fiveHour:${resetKey}`]: 80 });
    expect(evaluateAlerts([weekly], second.next, at).alerts).toEqual([]);
  });

  test("Codex carries an ambiguous old no-reset crossing into the first observed kind", () => {
    const old = { "codex:primary:none": 80 };
    const weekly = evaluateAlerts([codexPrimary(82, 10080)], old, at);
    expect(weekly.alerts).toEqual([]);
    expect(weekly.next).toEqual({ "codex:primary:weekly:none": 80 });
    expect(evaluateAlerts([codexPrimary(95, 10080)], weekly.next, at).alerts.map(({ title }) => title))
      .toEqual(["Codex: 95% of weekly limit used"]);
  });

  test("Codex merges old and kind-aware keys for the same slot and reset", () => {
    const reset = sharedReset.getTime();
    const previous = {
      [`codex:primary:t${reset}`]: 95,
      [`codex:primary:fiveHour:t${reset + 60_000}`]: 80,
    };
    const result = evaluateAlerts([codexPrimary(96, 300, sharedReset)], previous, at);
    expect(result.alerts).toEqual([]);
    expect(result.next).toEqual({ [`codex:primary:fiveHour:t${reset}`]: 95 });
  });

  test("loads old alerts.json and only delivers thresholds still due after upgrade", async () => {
    const dir = await mkdtemp(join(tmpdir(), "harness-gauge-alerts-upgrade-"));
    try {
      const path = join(dir, "alerts.json");
      // A legacy rounded reset key, plus the later timestamp and no-reset formats.
      await writeFile(path, JSON.stringify({
        "claude:five_hour:2986017": 80,
        "claude:seven_day:t1792166400000": 95,
        "claude:spend_limit:none": 95,
        "codex:primary:none": 80,
      }));
      const previous = await loadState(path);
      const weekly = {
        id: "seven_day", label: "Week", windowMinutes: 10080,
        usedPct: 100, resetsAt: new Date(1792166400000),
      };
      const spend = { id: "spend_limit", label: "Spend limit", usedPct: 100 };
      const reports = (pct: number): HarnessReport[] => [
        { ...report(pct), windows: [...report(pct).windows, weekly, spend] },
        codexPrimary(pct, 300),
      ];
      const sent: Alert[] = [];
      const send = async (alert: Alert) => { sent.push(alert); return true; };
      const same = await deliverAlerts(reports(85), previous, at, send);
      expect(sent).toEqual([]);
      const updated = await deliverAlerts(reports(96), same, at, send);
      expect(sent.map((alert) => alert.title)).toEqual([
        "Claude Code: 95% of 5-hour limit used",
        "Codex: 95% of 5-hour limit used",
      ]);
      await saveState(updated, path);
      await deliverAlerts(reports(96), await loadState(path), at, send);
      expect(sent).toHaveLength(2);
      expect(evaluateAlerts([report(85, new Date("2026-10-10T05:40:00.112Z"))], previous, at).alerts)
        .toHaveLength(1);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("a window missing from a good report keeps its history until it resets", () => {
    const week = { id: "seven_day", label: "Week", windowMinutes: 10080, usedPct: 10, resetsAt: new Date("2026-10-16T14:00:00Z") };
    const both: HarnessReport = { ...report(82), windows: [...report(82).windows, week] };
    const first = evaluateAlerts([both], {}, at);
    expect(first.alerts).toHaveLength(1);
    const withoutFiveHour = evaluateAlerts([{ ...both, windows: [week] }], first.next, at);
    expect(withoutFiveHour.alerts).toEqual([]);
    expect(evaluateAlerts([both], withoutFiveHour.next, at).alerts).toEqual([]);
    // Once that window has reset, its history is dropped.
    const later = new Date("2026-10-10T06:00:00Z");
    expect(Object.keys(evaluateAlerts([{ ...both, windows: [week] }], first.next, later).next))
      .toEqual([`claude:seven_day:weekly:t${Date.parse("2026-10-16T14:00:00Z")}`]);
  });

  test("a jump from 79 to 96 sends one critical notification", () => {
    const quiet = evaluateAlerts([report(79)], {}, at);
    expect(quiet.alerts).toEqual([]);
    const jump = evaluateAlerts([report(96)], quiet.next, at);
    expect(jump.alerts).toEqual([{ title: "Claude Code: 95% of 5-hour limit used", body: "Already at 96%. Resets in 2h 10m." }]);
    expect(evaluateAlerts([report(97)], jump.next, at).alerts).toEqual([]);
    expect(evaluateAlerts([report(82)], jump.next, at).alerts).toEqual([]);
  });

  test("a jump from 90 to 100 uses the 95% slot", async () => {
    const initial = evaluateAlerts([report(90)], {}, at);
    const sent: Alert[] = [];
    const send = async (alert: Alert) => { sent.push(alert); return true; };
    const next = await deliverAlerts([report(100)], initial.next, at, send);
    expect(sent).toEqual([{ title: "Claude Code: 5-hour limit reached", body: "Resets in 2h 10m." }]);

    const corrected = await deliverAlerts([report(96)], next, at, send);
    await deliverAlerts([report(100)], corrected, at, send);
    expect(sent).toHaveLength(1);
  });

  test.each([82, 96, 100])("unsupported windows at %i percent do not send or consume a crossing", async (pct) => {
    const claudeReport: HarnessReport = {
      ...report(pct),
      ...parseClaude({ capturedAt: at.toISOString(), rateLimits: [
        { kind: "spend_limit", percentUsed: pct },
      ] } as Parameters<typeof parseClaude>[0], at),
    };
    const codexReport: HarnessReport = {
      harness: "codex", name: "Codex", short: "CX",
      ...parseCodex({ timestamp: at, rateLimits: {
        primary: { used_percent: pct, window_minutes: 60 },
        secondary: { used_percent: pct },
      } }, at),
    };
    const sent: Alert[] = [];
    const send = async (alert: Alert) => { sent.push(alert); return true; };
    const state = await deliverAlerts([claudeReport, codexReport], {}, at, send);
    expect(sent).toEqual([]);
    expect(state).toEqual({});

    // The same slot now has a known, supported length and can cross normally.
    const known: HarnessReport = { ...codexReport, windows: [
      { ...codexReport.windows[1]!, windowMinutes: 10080 },
    ] };
    await deliverAlerts([known], state, at, send);
    expect(sent).toHaveLength(1);
  });

  test("excludes credits and windows without usage even at a supported duration", () => {
    const current = report(96);
    const window = current.windows[0]!;
    const windows = [
      { ...window, id: "credits", creditBalance: true },
      { ...window, usedPct: null },
    ];
    expect(evaluateAlerts([{ ...current, windows }], {}, at)).toEqual({ alerts: [], next: {} });
  });

  test.each([
    ["claude", "Claude Code"],
    ["codex", "Codex"],
  ] as const)("%s ignores clamped out-of-range readings and keeps valid crossings due", async (harness, name) => {
    const resetsAt = new Date(at.getTime() + HOUR_MS);
    const read = (pct: number): HarnessReport => {
      const parsed = harness === "claude"
        ? parseClaude({
          capturedAt: at.toISOString(),
          rateLimits: [{ kind: "five_hour", percentUsed: pct, resetsAt: resetsAt.toISOString() }],
        }, at)
        : parseCodex({
          timestamp: at,
          rateLimits: { primary: { used_percent: pct, window_minutes: 300, resets_at: resetsAt.getTime() / 1000 } },
        }, at);
      return { ...parsed, harness, name, short: harness === "claude" ? "CC" : "CX" };
    };
    const outOfRange = read(150);
    expect(outOfRange.status).toBe("ok");
    expect(outOfRange.windows[0]).toMatchObject({ usedPct: 100, pctOutOfRange: true });

    const sent: Alert[] = [];
    const send = async (alert: Alert) => { sent.push(alert); return true; };
    const empty = await deliverAlerts([outOfRange], {}, at, send);
    expect(sent).toEqual([]);
    expect(empty).toEqual({});

    const warned = await deliverAlerts([read(80)], empty, at, send);
    expect(sent.map(({ title }) => title)).toEqual([`${name}: 80% of 5-hour limit used`]);
    sent.length = 0;
    const kept = await deliverAlerts([outOfRange], warned, at, send);
    expect(sent).toEqual([]);
    expect(kept).toEqual(warned);

    await deliverAlerts([read(95)], kept, at, send);
    expect(sent.map(({ title }) => title)).toEqual([`${name}: 95% of 5-hour limit used`]);
  });

  test("Codex primary 5-hour and secondary weekly each alert once", () => {
    const codex: HarnessReport = {
      harness: "codex", name: "Codex", short: "CX",
      ...parseCodex({ timestamp: at, rateLimits: {
        primary: { used_percent: 81, window_minutes: 300, resets_at: at.getTime() / 1000 + 25 * 60 },
        secondary: { used_percent: 96, window_minutes: 10080 },
      } }, at),
    };
    const first = evaluateAlerts([codex], {}, at);
    expect(first.alerts).toEqual([
      { title: "Codex: 80% of 5-hour limit used", body: "Already at 81%. Resets in 25m." },
      { title: "Codex: 95% of weekly limit used", body: "Already at 96%." },
    ]);
    expect(evaluateAlerts([codex], first.next, at).alerts).toEqual([]);
  });

  test("Codex weekly-only primary uses the weekly limit title", () => {
    const codex: HarnessReport = {
      harness: "codex", name: "Codex", short: "CX",
      ...parseCodex({ timestamp: at, rateLimits: {
        primary: { used_percent: 82, window_minutes: 10080 },
      } }, at),
    };
    expect(evaluateAlerts([codex], {}, at).alerts).toEqual([
      { title: "Codex: 80% of weekly limit used", body: "Already at 82%." },
    ]);
  });

  test("a threshold counts as notified only when the notification was delivered", async () => {
    const sent: Alert[] = [];
    const failing = async () => false;
    const failed = await deliverAlerts([report(82)], {}, at, failing);
    expect(failed).toEqual({});
    const thrown = await deliverAlerts([report(82)], {}, at, async () => { throw new Error("osascript missing"); });
    expect(thrown).toEqual({});

    const ok = await deliverAlerts([report(82)], failed, at, async (a) => (sent.push(a), true));
    expect(sent.map((a) => a.title)).toEqual(["Claude Code: 80% of 5-hour limit used"]);
    // A failed critical keeps the earlier warn record, so only the critical is retried.
    const failedCritical = await deliverAlerts([report(96)], ok, at, failing);
    expect(failedCritical).toEqual(ok);
    await deliverAlerts([report(96)], failedCritical, at, async (a) => (sent.push(a), true));
    expect(sent.map((a) => a.title)).toEqual(["Claude Code: 80% of 5-hour limit used", "Claude Code: 95% of 5-hour limit used"]);
  });

  test("saves alert state atomically, leaving no temp files", async () => {
    const dir = await mkdtemp(join(tmpdir(), "harness-gauge-alerts-"));
    try {
      const path = join(dir, "alerts.json");
      await saveState({ "claude:five_hour:1": 80 }, path);
      await saveState({ "claude:five_hour:1": 95 }, path);
      expect(await loadState(path)).toEqual({ "claude:five_hour:1": 95 });
      expect(await readdir(dir)).toEqual(["alerts.json"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test.each(["--only", "--no-alerts"])("%s skips the alert database and state", async (option) => {
    const home = await mkdtemp(join(tmpdir(), "harness-gauge-home-"));
    try {
      const cache = join(home, "cache");
      const args = option === "--only" ? [option, "codex"] : [option];
      const child = Bun.spawn([process.execPath, "src/cli.ts", ...args], {
        cwd: join(import.meta.dir, ".."),
        env: { ...Bun.env, HOME: home, CODEX_HOME: join(home, ".codex"), XDG_CACHE_HOME: cache },
        stdout: "pipe",
      });
      await new Response(child.stdout).text();
      expect(await child.exited).toBe(0);
      expect(await readdir(join(cache, "harness-gauge")).catch(() => [])).toEqual([]);
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });

  test("a run skips its alerts while another run holds the lock", async () => {
    const dir = await mkdtemp(join(tmpdir(), "harness-gauge-alerts-"));
    try {
      const lock = join(dir, "alerts.lock.sqlite");
      const sent: Alert[] = [];
      const send = async (a: Alert) => (sent.push(a), true);
      const pass = () => deliverAlerts([report(82)], {}, at, send);
      const inner = await withAlertLock(async () => {
        const second = await withAlertLock(pass, lock);
        expect(second).toBeUndefined();
        expect(sent).toEqual([]);
        return "held";
      }, lock);
      expect(inner).toBe("held");
      // Once released, the next run takes the lock and sends.
      await withAlertLock(pass, lock);
      expect(sent.map((a) => a.title)).toEqual(["Claude Code: 80% of 5-hour limit used"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("releases the alert lock when delivery throws", async () => {
    const dir = await mkdtemp(join(tmpdir(), "harness-gauge-alerts-error-"));
    try {
      const lock = join(dir, "alerts.lock.sqlite");
      await expect(withAlertLock(async () => { throw new Error("delivery failed"); }, lock))
        .rejects.toThrow("delivery failed");
      expect(await withAlertLock(async () => "recovered", lock)).toBe("recovered");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("releases the alert lock when its owner is killed during delivery", async () => {
    const dir = await mkdtemp(join(tmpdir(), "harness-gauge-alerts-exit-"));
    try {
      const lock = join(dir, "alerts.lock.sqlite");
      const child = Bun.spawn([process.execPath, "--eval", `
        import { withAlertLock } from "../src/alerts.ts";
        await withAlertLock(async () => process.kill(process.pid, "SIGKILL"), process.argv[1]);
        process.exit(1);
      `, lock], { cwd: import.meta.dir, stderr: "pipe" });
      expect(await new Response(child.stderr).text()).toBe("");
      await child.exited;
      expect(child.signalCode).toBe("SIGKILL");
      expect(await withAlertLock(async () => "recovered", lock)).toBe("recovered");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test.each([1, 2, 3])("only one contender sends with a stale alert marker (round %i)", async () => {
    const dir = await mkdtemp(join(tmpdir(), "harness-gauge-alerts-race-"));
    try {
      const cache = join(dir, "harness-gauge");
      await mkdir(cache);
      const marker = join(cache, "alerts.json.lock");
      await writeFile(marker, "dead");
      const old = new Date(Date.now() - 2 * 60_000);
      await utimes(marker, old, old);
      const snapshot = { ...report(82), windows: [{ id: "five_hour", label: "5h", windowMinutes: 300, usedPct: 82 }] };

      const worker = `
        import { mock } from "bun:test";
        import * as fs from "node:fs/promises";
        import { join } from "node:path";
        const [dir, role] = process.argv.slice(1);
        const marker = join(dir, "harness-gauge", "alerts.json.lock");
        const signal = (name) => Bun.write(join(dir, name), "");
        async function waitFor(...names) {
          const deadline = Date.now() + 15000;
          while (Date.now() < deadline) {
            if ((await Promise.all(names.map((name) => Bun.file(join(dir, name)).exists()))).some(Boolean)) return;
            await Bun.sleep(2);
          }
          throw new Error("Timed out waiting for " + names.join(" or "));
        }

        // The old implementation pauses after observing the stale marker.
        // SQLite skips that read, so the first worker starts on callback entry.
        const stat = fs.stat;
        mock.module("node:fs/promises", () => ({
          ...fs,
          stat: async (path, ...args) => {
            const info = await stat(path, ...args);
            if (role === "second" && path === marker && Date.now() - Number(info.mtimeMs) >= 60_000) {
              await signal("second-observed");
              await waitFor("first-entered", "first-done");
            }
            return info;
          },
        }));

        const { deliverAlerts, loadState, saveState, withAlertLock } = await import("../src/alerts.ts");
        const snapshot = ${JSON.stringify(snapshot)};
        if (role === "first") await waitFor("second-observed", "second-entered");
        const entered = await withAlertLock(async () => {
          const sent = [];
          const state = await deliverAlerts([snapshot], await loadState(), new Date(), async (alert) => {
            sent.push(alert.title);
            return true;
          });
          await signal(role + "-entered");
          if (role === "first") await waitFor("second-done");
          else await waitFor("first-entered", "first-done");
          await saveState(state);
          return { sent };
        });
        await signal(role + "-done");
        console.log(JSON.stringify(entered ?? null));
      `;
      const results = await Promise.all(["first", "second"].map(async (role) => {
        const child = Bun.spawn([process.execPath, "--eval", worker, dir, role], {
          cwd: import.meta.dir, env: { ...Bun.env, XDG_CACHE_HOME: dir }, stdout: "pipe", stderr: "pipe",
        });
        const [code, output, errors] = await Promise.all([
          child.exited, new Response(child.stdout).text(), new Response(child.stderr).text(),
        ]);
        return { code, output, errors };
      }));
      expect(results.map(({ code, errors }) => ({ code, errors }))).toEqual([
        { code: 0, errors: "" }, { code: 0, errors: "" },
      ]);
      expect(results.map(({ output }) => JSON.parse(output)).filter(Boolean)).toEqual([
        { sent: ["Claude Code: 80% of 5-hour limit used"] },
      ]);
      expect(await loadState(join(cache, "alerts.json"))).toEqual({ "claude:five_hour:fiveHour:none": 80 });
      expect(await Bun.file(marker).text()).toBe("dead");
      expect(await Bun.file(join(cache, "alerts.lock.sqlite")).exists()).toBe(true);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  }, 35_000);

  test("keeps state for sources left out of a partial refresh", () => {
    const { next } = evaluateAlerts([report(90)], {});
    const partial = evaluateAlerts([{ ...report(10), harness: "codex" }], next);
    expect(evaluateAlerts([report(90)], partial.next).alerts).toEqual([]);
  });

  test("keeps state while a source is unreachable", () => {
    const { next } = evaluateAlerts([report(90)], {});
    const offline = evaluateAlerts([{ ...report(0), status: "error", windows: [] }], next);
    expect(evaluateAlerts([report(90)], offline.next).alerts).toEqual([]);
  });
});
