import { describe, expect, test } from "bun:test";
import { mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  barBackgrounds, checkShots, clearEarlierRun, defaultOutDir, panelStates, parseShotsArgs, shots,
} from "../scripts/shots.ts";

const sha = "0123456789abcdef0123456789abcdef01234567";

/** Every file name the done-check of #48 requires. */
const complete = panelStates.flatMap((s) => [
  `panel-${s}-light.png`, `panel-${s}-dark.png`, `panel-${s}-increase-contrast.png`,
  ...barBackgrounds.map((hex) => `menubar-${s}-${hex}.png`),
]);
const manifestOf = (names: string[]) => ({ pr: 47, sha, files: names.map((file) => ({ file })) });

async function scratch(): Promise<string> {
  return mkdtemp(join(tmpdir(), "shots-test-"));
}

describe("shots arguments", () => {
  test("defaults to the per-PR, per-sha folder under ~/.local/share/tecbot/ux-shots", () => {
    expect(parseShotsArgs(["47", sha], "/Users/me")).toEqual({
      pr: 47, sha, outDir: "/Users/me/.local/share/tecbot/ux-shots/quota-pill/pr-47/" + sha,
    });
    expect(defaultOutDir("/h", 3, sha)).toBe(`/h/.local/share/tecbot/ux-shots/quota-pill/pr-3/${sha}`);
  });

  test("accepts another output folder", () => {
    expect(parseShotsArgs(["47", sha, "/tmp/out"], "/h").outDir).toBe("/tmp/out");
  });

  test.each([[[]], [["47"]], [["x", sha]], [["0", sha]], [["47", "abc123"]], [["47", sha.toUpperCase()]], [["47", sha, "a", "b"]]])(
    "rejects %j", (args) => {
      expect(() => parseShotsArgs(args as string[], "/h")).toThrow();
    },
  );
});

describe("shots coverage check (the done-check of #48)", () => {
  test("a complete folder with an exact manifest passes", () => {
    expect(complete).toHaveLength(63);
    expect(checkShots([...complete, "manifest.json"], manifestOf(complete))).toEqual([]);
  });

  test("a missing panel, Increase Contrast or menu bar file fails", () => {
    for (const name of ["panel-old-data-dark.png", "panel-loading-increase-contrast.png", "menubar-empty-3a3a3a.png"]) {
      const files = complete.filter((f) => f !== name);
      expect(checkShots(files, manifestOf(files))).toEqual([`missing ${name}`]);
    }
  });

  test("a PNG left out of the manifest fails", () => {
    expect(checkShots(complete, manifestOf(complete.slice(1)))).toEqual([`${complete[0]} on disk, not in the manifest`]);
  });

  test("a manifest entry with no file fails", () => {
    expect(checkShots(complete, manifestOf([...complete, "panel-extra.png"]))).toEqual(["manifest lists panel-extra.png, not on disk"]);
  });

  test("a manifest without a files list fails", () => {
    expect(checkShots(complete, { pr: 47 })).toEqual(["manifest.json has no files list"]);
  });
});

describe("clearing an earlier run", () => {
  test("removes only manifest.json and the PNGs it lists", async () => {
    const dir = await scratch();
    try {
      await writeFile(join(dir, "panel-lasts-light.png"), "x");
      await writeFile(join(dir, "manifest.json"), JSON.stringify(manifestOf(["panel-lasts-light.png"])));
      await clearEarlierRun(dir);
      expect(await readdir(dir)).toEqual([]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses a folder holding anything else, and deletes nothing", async () => {
    const dir = await scratch();
    try {
      await writeFile(join(dir, "notes.txt"), "keep");
      await writeFile(join(dir, "manifest.json"), JSON.stringify(manifestOf([])));
      await expect(clearEarlierRun(dir)).rejects.toThrow("notes.txt");
      expect((await readdir(dir)).sort()).toEqual(["manifest.json", "notes.txt"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses a non-empty folder without a manifest", async () => {
    const dir = await scratch();
    try {
      await writeFile(join(dir, "photo.png"), "keep");
      await expect(clearEarlierRun(dir)).rejects.toThrow("photo.png");
      expect(await readdir(dir)).toEqual(["photo.png"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});

// The real command end to end: swift build, render, check. macOS with Swift only.
const hasSwift = process.platform === "darwin" && Bun.which("swift") !== null;

describe.skipIf(!hasSwift)("bun run shots, end to end", () => {
  test("two runs on the same sha write byte-identical PNGs and manifest, covering every required file", async () => {
    const head = (await new Response(Bun.spawn(["git", "rev-parse", "HEAD"], { stdout: "pipe" }).stdout).text()).trim();
    const root = await scratch();
    try {
      const [first, second] = [join(root, "run1"), join(root, "run2")];
      expect(await shots({ pr: 47, sha: head, outDir: first })).toEqual([]);
      expect(await shots({ pr: 47, sha: head, outDir: second })).toEqual([]);
      // A third run into the first folder replaces its own files.
      expect(await shots({ pr: 47, sha: head, outDir: first })).toEqual([]);

      const names = (await readdir(first)).sort();
      expect(names).toEqual((await readdir(second)).sort());
      expect(names.filter((n) => n.endsWith(".png"))).toEqual([...complete].sort());
      const differing: string[] = [];
      for (const name of names) {
        const a = Buffer.from(await Bun.file(join(first, name)).arrayBuffer());
        const b = Buffer.from(await Bun.file(join(second, name)).arrayBuffer());
        if (!a.equals(b)) differing.push(name);
      }
      expect(differing).toEqual([]);

      const manifest = await Bun.file(join(first, "manifest.json")).json();
      expect(manifest.pr).toBe(47);
      expect(manifest.sha).toBe(head);
      for (const entry of manifest.files) {
        const digest = new Bun.CryptoHasher("sha256").update(await Bun.file(join(first, entry.file)).arrayBuffer()).digest("hex");
        expect(digest).toBe(entry.sha256);
      }
      // AC8: the Increase Contrast pass is not a copy of the normal light panel.
      for (const state of panelStates) {
        const hashOf = (f: string) => manifest.files.find((e: { file: string }) => e.file === f).sha256;
        expect(hashOf(`panel-${state}-increase-contrast.png`)).not.toBe(hashOf(`panel-${state}-light.png`));
      }
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  }, 600_000);
});
