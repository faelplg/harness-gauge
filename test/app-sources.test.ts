import { describe, expect, test } from "bun:test";
import { readdir } from "node:fs/promises";
import { createHash } from "node:crypto";
import { join } from "node:path";

// Checks on the Swift app's sources that run with bun, so they also run on a
// Mac without full Xcode (swift test needs it).
const app = join(import.meta.dir, "..", "app");
const sources = join(app, "Sources", "HarnessGauge");

async function swiftSources(): Promise<{ name: string; text: string }[]> {
  const names = (await readdir(sources)).filter((n) => n.endsWith(".swift"));
  return Promise.all(names.map(async (name) => ({ name, text: await Bun.file(join(sources, name)).text() })));
}

describe("vendor logos (AC-G22)", () => {
  test.each([
    ["claudeSVG", "claude.svg"],
    ["openAISVG", "openai.svg"],
  ])("the embedded %s is a byte-exact copy of app/Logos/%s", async (constant, file) => {
    const swift = await Bun.file(join(sources, "Logos.swift")).text();
    const match = swift.match(new RegExp(`static let ${constant} = ##"([\\s\\S]*?)"##`));
    expect(match).not.toBeNull();
    const svg = await Bun.file(join(app, "Logos", file)).text();
    expect(match![1]).toBe(svg);
  });

  test.each([
    ["claude.svg", "2d6fda79eb18ddccca35b799eeb3cece0dfabc22520ce3b10abd25668df9fa93"],
    ["openai.svg", "2b4a04ddc2395b20d168694d3850ce2050a702c4a0cdeb4d8b31b9a970481a8c"],
  ])("app/Logos/%s is the approved Simple Icons file (sha256 pinned)", async (file, sha256) => {
    const bytes = await Bun.file(join(app, "Logos", file)).bytes();
    expect(createHash("sha256").update(bytes).digest("hex")).toBe(sha256);
  });

  test("the marks carry no colour of their own, so only the template tint shows", async () => {
    for (const file of ["claude.svg", "openai.svg"]) {
      const svg = await Bun.file(join(app, "Logos", file)).text();
      expect(svg).not.toMatch(/fill="#|stroke="#|style=/);
    }
  });
});

describe("type sizes (AC-G19)", () => {
  test("every font comes from Typography in Theme.swift", async () => {
    for (const { name, text } of await swiftSources()) {
      if (name === "Theme.swift") continue;
      expect({ name, fonts: text.match(/\.system\(size:/g) ?? [] }).toEqual({ name, fonts: [] });
    }
  });

  test("every view sets its font through a Typography role", async () => {
    for (const { name, text } of await swiftSources()) {
      const fonts = text.match(/\.font\([^)]*\)/g) ?? [];
      expect({ name, other: fonts.filter((f) => !f.startsWith(".font(Typography.")) }).toEqual({ name, other: [] });
    }
  });

  test("primary text is at least 13 pt and secondary text at least 11 pt", async () => {
    const theme = await Bun.file(join(sources, "Theme.swift")).text();
    const size = (name: string) => Number(theme.match(new RegExp(`static let ${name}: CGFloat = (\\d+(?:\\.\\d+)?)`))?.[1]);
    expect(size("primarySize")).toBeGreaterThanOrEqual(13);
    expect(size("titleSize")).toBeGreaterThanOrEqual(13);
    expect(size("secondarySize")).toBeGreaterThanOrEqual(11);
  });

  // AC-G19: each role's font is built from its size, so a call site using the
  // right role gets the right minimum.
  test("each typography role uses the size of its tier", async () => {
    const theme = await Bun.file(join(sources, "Theme.swift")).text();
    const roleSize = (role: string) => theme.match(new RegExp(`static let ${role} = Font\\.system\\(size: (\\w+)`))?.[1];
    expect(roleSize("title")).toBe("titleSize");
    for (const role of ["primary", "primaryRegular", "bar"]) expect({ role, size: roleSize(role) }).toEqual({ role, size: "primarySize" });
    for (const role of ["secondary", "secondaryStrong"]) expect({ role, size: roleSize(role) }).toEqual({ role, size: "secondarySize" });
  });

  // Primary: title, tool names, row labels, % (>= 13 pt). Secondary: reason and
  // reset lines, "Checked …", legend, data age and other notes (>= 11 pt).
  test.each([
    ["PanelView.swift", 'Text("Harness Gauge")', "title"],
    ["PanelView.swift", "Text(status.tool.name)", "primary"],
    ["PanelView.swift", "Text(row.kind.title)", "primary"],
    ["PanelView.swift", "Text(row.pctText)", "primary"],
    ["PanelView.swift", "Text(PanelText.emptyTitle)", "primary"],
    ["BarView.swift", "Text(text)", "bar"],
    ["PanelView.swift", "Text(row.reason)", "secondary"],
    ["PanelView.swift", "Text(checked)", "secondary"],
    ["PanelView.swift", "Text(age)", "secondary"],
    ["PanelView.swift", "Text(cause)", "secondary"],
    ["PanelView.swift", "Text(PanelText.weeklyOnlyLine(", "secondary"],
    ["PanelView.swift", "Text(PanelText.emptyBody)", "secondary"],
    ["PanelView.swift", 'Text("Reading usage…")', "secondary"],
    ["PanelView.swift", "Text(note)", "secondary"],
    ["PanelView.swift", "Text(hint)", "secondary"],
  ])("%s %s uses Typography.%s", async (file, call, role) => {
    const text = await Bun.file(join(sources, file)).text();
    const start = text.indexOf(call);
    expect(start).toBeGreaterThan(-1);
    expect(text.indexOf(call, start + 1)).toBe(-1);
    const next = text.indexOf("Text(", start + call.length);
    const modifiers = text.slice(start, next === -1 ? undefined : next);
    expect(modifiers.match(/\.font\(Typography\.(\w+)\)/)?.[1]).toBe(role);
  });

  test("the legend's text inherits Typography.secondary from its grid", async () => {
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    const legend = panel.slice(panel.indexOf("private var legend: some View"), panel.indexOf("static func legendText"));
    expect(legend).toContain("Text(Self.legendText(kind))");
    expect(legend.match(/\.font\(Typography\.(\w+)\)/g)).toEqual([".font(Typography.secondary)"]);
  });
});

describe("r2 surface", () => {
  test("the old floating window, Liquid Glass and doctor hint are gone", async () => {
    for (const { name, text } of await swiftSources()) {
      for (const banned of ["glassEffect", "NSVisualEffectView", "harness-gauge doctor", "\"CC\"", "\"CX\""]) {
        expect({ name, banned, found: text.includes(banned) }).toEqual({ name, banned, found: false });
      }
    }
  });

  test("the stale threshold matches the collector's 30 minutes", async () => {
    const swift = await Bun.file(join(sources, "Status.swift")).text();
    const collector = await Bun.file(join(import.meta.dir, "..", "src", "collect.ts")).text();
    expect(swift).toContain("static let staleAfter: TimeInterval = 30 * 60");
    expect(collector).toContain("export const STALE_AFTER_MINUTES = 30;");
  });
});

/** The body of `struct <name>` in a Swift file, up to the next top-level declaration. */
function structBody(text: string, name: string): string {
  const start = text.search(new RegExp(`struct ${name}\\b`));
  expect(start).toBeGreaterThan(-1);
  const rest = text.slice(start + 1);
  const end = rest.search(/\n(?:private |fileprivate )?(?:struct|enum|final class|class|extension) /);
  return end === -1 ? rest : rest.slice(0, end);
}

// SwiftUI only builds its accessibility tree for a connected assistive app, so a
// headless test cannot read it without Accessibility permission. These checks
// fail if the modifiers that make each element are removed.
describe("accessibility wiring (AC-G15)", () => {
  test("each panel row is one element with the row's label and value; glyph and meter are hidden", async () => {
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    const row = structBody(panel, "LimitRow");
    expect(row).toContain(".accessibilityElement(children: .ignore)");
    expect(row).toContain(".accessibilityLabel(row.accessibilityLabel)");
    expect(row).toContain(".accessibilityValue(row.accessibilityValue)");
    expect(structBody(panel, "Meter")).toContain(".accessibilityHidden(true)");
    const glyphs = await Bun.file(join(sources, "Glyphs.swift")).text();
    expect(structBody(glyphs, "GlyphView")).toContain(".accessibilityHidden(true)");
    const logos = await Bun.file(join(sources, "Logos.swift")).text();
    expect(structBody(logos, "LogoView")).toContain(".accessibilityHidden(true)");
  });

  test("the live item is as tall as the real menu bar and exactly as wide as its image (AC-G14, AC-G17)", async () => {
    const item = await Bun.file(join(sources, "StatusItem.swift")).text();
    expect(item).toContain("height: NSStatusBar.system.thickness");
    expect(item).toContain("item.length = image.map { ceil($0.size.width) }");
    expect(item).toContain("button.imageScaling = .scaleNone");
    const bar = await Bun.file(join(sources, "BarView.swift")).text();
    expect(bar).toContain("static let fixtureHeight: CGFloat = 22");
    expect(bar).not.toContain("CGFloat = 24");
  });

  test("the menu bar item carries the fixed label and the per-tool value", async () => {
    const item = await Bun.file(join(sources, "StatusItem.swift")).text();
    expect(item).toContain("button.setAccessibilityLabel(Bar.accessibilityLabel)");
    expect(item).toContain("button.setAccessibilityValue(Bar.accessibilityValue(tools, now: now))");
  });
});

describe("VoiceOver bindings (AC-G15, CDO: attention never without its reason)", () => {
  // SwiftUI builds no accessibility tree without an assistive client, so a
  // headless test cannot read the row's element; these pin the bindings in the
  // source instead. The values themselves are checked in PaceTests.swift, and
  // the status item's through StatusItemController.apply.
  const body = (text: string, start: string) => {
    const from = text.indexOf(start);
    expect(from).toBeGreaterThanOrEqual(0);
    const next = text.indexOf("\nprivate struct ", from + start.length);
    return text.slice(from, next === -1 ? undefined : next);
  };

  test("each panel row is one element with the row model's label and value", async () => {
    const row = body(await Bun.file(join(sources, "PanelView.swift")).text(), "private struct LimitRow: View");
    expect(row).toContain(".accessibilityElement(children: .ignore)");
    expect(row).toContain(".accessibilityLabel(row.accessibilityLabel)");
    expect(row).toContain(".accessibilityValue(row.accessibilityValue)");
    // The reason line is drawn too, not only spoken.
    expect(row).toMatch(/Text\(row\.reason\)/);
  });

  test("the live status item puts its statuses on the button through apply, which sets the VoiceOver value", async () => {
    const text = await Bun.file(join(sources, "StatusItem.swift")).text();
    const show = body(text, "func show(_ tools: [ToolStatus], now: Date)");
    expect(show.slice(0, show.indexOf("static func apply"))).toMatch(/Self\.apply\(\s*tools, now: now,[\s\S]*?to: button\s*\)/);
    const apply = body(text, "static func apply(");
    expect(apply).toContain("button.setAccessibilityValue(Bar.accessibilityValue(tools, now: now))");
  });
});

describe("freshness wiring (#34 slice 1, design §4.7)", () => {
  // The texts are checked in FreshnessTests.swift through Status and
  // PanelText; these pin that the live views pass them what they need.
  test("the live panel and the menu bar item get each tool's last reading time from the store", async () => {
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    const live = structBody(panel, "PanelView");
    expect(live).toMatch(/Status\.tools\([\s\S]*?lastReadings: store\.lastReadings[\s\S]*?\)/);
    // PanelContent's own argument, after Status.tools(...), which passes lastAttempt too.
    expect(live).toMatch(/PanelContent\(\s*tools: Status\.tools\([^)]*\),\s*lastAttempt: store\.lastAttempt,/);
    const item = await Bun.file(join(sources, "StatusItem.swift")).text();
    const render = item.slice(item.indexOf("func render()"), item.indexOf("func show("));
    expect(render).toMatch(/Status\.tools\([\s\S]*?lastReadings: store\.lastReadings[\s\S]*?\)/);
  });

  test("the live panel tells the header when the whole check failed", async () => {
    const live = structBody(await Bun.file(join(sources, "PanelView.swift")).text(), "PanelView");
    expect(live).toMatch(/lastAttempt: store\.lastAttempt,\s*checkFailed: store\.failure != nil,/);
    // "Couldn't check usage. Try Refresh." does not fit beside the title: it wraps, never truncates.
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    const header = panel.slice(panel.indexOf("private var header: some View"), panel.indexOf("private var divider"));
    expect(header).toMatch(/Text\(checked\)[^\n]*\n(?:\s+(?:\.|\/\/)[^\n]*\n)*?\s+\.fixedSize\(horizontal: false, vertical: true\)/);
  });

  test("\"No usage found yet\" is only the shared empty state, and old rows have no separate banner", async () => {
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    expect(panel.split("PanelText.emptyTitle").length - 1).toBe(1);
    const empty = panel.slice(panel.indexOf("private var emptyState: some View"), panel.indexOf("private var legend"));
    expect(empty).toContain("Text(PanelText.emptyTitle)");
    for (const { name, text } of await swiftSources()) {
      expect({ name, banner: text.includes("No new reading for") || text.includes("oldNotice") }).toEqual({ name, banner: false });
    }
  });

  test("a hint under a tool header drops the tool name; the fully empty panel keeps it", async () => {
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    const section = structBody(panel, "ToolSection");
    expect(section).toMatch(/case \.notFound:\s*(?:\/\/[^\n]*\s*)*if let note = PanelText\.sectionHint\(status\)/);
    expect(section).not.toContain("notFoundLine");
    const empty = panel.slice(panel.indexOf("private var emptyState: some View"), panel.indexOf("private var legend"));
    expect(empty).toContain("if let hint = PanelText.notFoundLine(status)");
    expect(empty).not.toContain("sectionHint");
  });

  test("VoiceOver hears the header and the data-age line with the durations spelled out", async () => {
    const panel = await Bun.file(join(sources, "PanelView.swift")).text();
    const header = panel.slice(panel.indexOf("private var header: some View"), panel.indexOf("private var divider"));
    expect(header).toMatch(/Text\(checked\)[\s\S]*?\.accessibilityLabel\(\s*PanelText\.checked\([^)]*spoken: true\s*\)/);
    const section = structBody(panel, "ToolSection");
    expect(section).toMatch(/\.accessibilityLabel\(\s*\[status\.tool\.name, PanelText\.dataAge\(status, now: now, spoken: true\)\]/);
  });
});
