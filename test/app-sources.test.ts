import { describe, expect, test } from "bun:test";
import { readdir } from "node:fs/promises";
import { createHash } from "node:crypto";
import { join } from "node:path";

// Checks on the Swift app's sources that run with bun, so they also run on a
// Mac without full Xcode (swift test needs it).
const app = join(import.meta.dir, "..", "app");
const sources = join(app, "Sources", "QuotaPill");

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

  test("the menu bar item carries the fixed label and the per-tool value", async () => {
    const item = await Bun.file(join(sources, "StatusItem.swift")).text();
    expect(item).toContain("button.setAccessibilityLabel(Bar.accessibilityLabel)");
    expect(item).toContain("button.setAccessibilityValue(Bar.accessibilityValue(tools, now: now))");
  });
});
