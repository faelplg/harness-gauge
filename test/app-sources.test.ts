import { describe, expect, test } from "bun:test";
import { readdir } from "node:fs/promises";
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
