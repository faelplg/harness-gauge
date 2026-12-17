import { describe, expect, test } from "bun:test";
import { chmod, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  checkShots, clearEarlierRun, defaultOutDir, earlierRun, inProgressMarker, panelStates, parseShotsArgs, shots, shotFiles,
} from "../scripts/shots.ts";

const sha = "0123456789abcdef0123456789abcdef01234567";

/** Every file name the done-check of #48 requires. */
const complete = [...shotFiles];
const manifestOf = (names: string[]) =>
  ({ pr: 47, sha, fixtureNow: "2026-12-14T12:00:00Z", files: names.map((file) => ({ file })) });

async function scratch(): Promise<string> {
  return mkdtemp(join(tmpdir(), "shots-test-"));
}

describe("shots arguments", () => {
  test("defaults to the per-PR, per-sha folder under ~/.local/share/tecbot/ux-shots", () => {
    expect(parseShotsArgs(["47", sha], "/Users/me")).toEqual({
      pr: 47, sha, outDir: "/Users/me/.local/share/tecbot/ux-shots/harness-gauge/pr-47/" + sha,
    });
    expect(defaultOutDir("/h", 3, sha)).toBe(`/h/.local/share/tecbot/ux-shots/harness-gauge/pr-3/${sha}`);
  });

  test("accepts another output folder", () => {
    expect(parseShotsArgs(["47", sha, "/tmp/out"], "/h").outDir).toBe("/tmp/out");
  });

  test.each([[["47", sha, ""]], [["47", sha, "   "]], [[]], [["47"]], [["x", sha]], [["0", sha]], [["47", "abc123"]], [["47", sha.toUpperCase()]], [["47", sha, "a", "b"]]])(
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

  test("a manifest listing a file twice fails", () => {
    expect(checkShots(complete, manifestOf([...complete, complete[0]!]))).toEqual(["manifest lists a file twice"]);
  });

  test("a manifest without a files list fails", () => {
    expect(checkShots(complete, { pr: 47 })).toEqual(["manifest.json has no files list"]);
  });
});

/** A fresh folder holding `files` (name to content; a null content makes a subfolder). */
async function folder(files: Record<string, string | null>): Promise<string> {
  const dir = await scratch();
  for (const [name, content] of Object.entries(files)) {
    if (content === null) await mkdir(join(dir, name));
    else await writeFile(join(dir, name), content);
  }
  return dir;
}

async function expectRefusedUntouched(dir: string, mention: string) {
  const before = (await readdir(dir)).sort();
  await expect(clearEarlierRun(dir)).rejects.toThrow(mention);
  expect((await readdir(dir)).sort()).toEqual(before);
}

describe("clearing an earlier run", () => {
  const own = JSON.stringify(manifestOf(["panel-lasts-light.png"]));

  test("removes only manifest.json and the PNGs it lists", async () => {
    const dir = await folder({ "panel-lasts-light.png": "x", "manifest.json": own });
    try {
      await clearEarlierRun(dir);
      expect(await readdir(dir)).toEqual([]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("a folder that does not exist, or is empty, has nothing to clear", async () => {
    const dir = await scratch();
    try {
      expect(await earlierRun(join(dir, "missing"))).toEqual([]);
      expect(await earlierRun(dir)).toEqual([]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses a folder holding anything else, and deletes nothing", async () => {
    const dir = await folder({ "notes.txt": "keep", "manifest.json": JSON.stringify(manifestOf([])) });
    try {
      await expectRefusedUntouched(dir, "notes.txt");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses a non-empty folder without a manifest", async () => {
    const dir = await folder({ "photo.png": "keep" });
    try {
      await expectRefusedUntouched(dir, "photo.png");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses another tool's manifest that lists a non-PNG, and deletes nothing it lists", async () => {
    const dir = await folder({
      "notes.txt": "keep",
      "manifest.json": JSON.stringify({ files: [{ file: "notes.txt" }] }),
    });
    try {
      await expectRefusedUntouched(dir, "notes.txt");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses another tool's manifest even when it lists only shot-named PNGs", async () => {
    const dir = await folder({
      "panel-lasts-light.png": "theirs",
      "manifest.json": JSON.stringify({ files: [{ file: "panel-lasts-light.png" }] }),
    });
    try {
      await expectRefusedUntouched(dir, "manifest.json");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test.each([
    ["a non-PNG", "notes.txt"],
    ["a path into a subfolder", "sub/panel-lasts-light.png"],
    ["a path out of the folder", "../panel-lasts-light.png"],
    ["a PNG named like a shot but outside the plan", "panel-notes.png"],
  ])("refuses a shots-shaped manifest that lists %s", async (_, listed) => {
    const dir = await folder({ "notes.txt": "keep", "manifest.json": JSON.stringify(manifestOf([listed])) });
    try {
      await expectRefusedUntouched(dir, "manifest.json");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses a corrupt manifest", async () => {
    const dir = await folder({ "panel-lasts-light.png": "x", "manifest.json": "{ not json" });
    try {
      await expectRefusedUntouched(dir, "manifest.json");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("refuses a subfolder or a link, even under a shot's name", async () => {
    const dir = await folder({ "manifest.json": own, "panel-lasts-light.png": null });
    const outside = await folder({ "keep.txt": "keep" });
    try {
      await expectRefusedUntouched(dir, "panel-lasts-light.png");
      await rm(join(dir, "panel-lasts-light.png"), { recursive: true });
      await symlink(join(outside, "keep.txt"), join(dir, "panel-lasts-light.png"));
      await expectRefusedUntouched(dir, "panel-lasts-light.png");
      expect(await readdir(outside)).toEqual(["keep.txt"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
      await rm(outside, { recursive: true, force: true });
    }
  });

  test("rejects an output path that is a file, instead of treating it as empty", async () => {
    const dir = await folder({ "file.png": "x" });
    try {
      await expect(earlierRun(join(dir, "file.png"))).rejects.toThrow("Cannot use");
      expect(await readdir(dir)).toEqual(["file.png"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("clears what a run that stopped halfway left: the marker and shot PNGs, no manifest", async () => {
    const dir = await folder({ [inProgressMarker]: "47", "panel-lasts-light.png": "x", "menubar-lasts-ffffff.png": "x" });
    try {
      await clearEarlierRun(dir);
      expect(await readdir(dir)).toEqual([]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("a run that stopped halfway still never deletes a foreign file", async () => {
    const dir = await folder({ [inProgressMarker]: "47", "panel-lasts-light.png": "x", "notes.txt": "keep" });
    try {
      await expectRefusedUntouched(dir, "notes.txt");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});

describe("a run that stopped halfway", () => {
  const head = async () => (await new Response(Bun.spawn(["git", "rev-parse", "HEAD"], { stdout: "pipe" }).stdout).text()).trim();

  test("a PNG named like a shot but outside the plan is not ours: refused before the build, left intact", async () => {
    const dir = await folder({ [inProgressMarker]: "47", "panel-lasts-light.png": "x", "panel-notes.png": "keep" });
    let built = false;
    try {
      await expect(shots({ pr: 47, sha: await head(), outDir: dir }, async () => { built = true; return ""; }))
        .rejects.toThrow("panel-notes.png");
      expect(built).toBe(false);
      await expectRefusedUntouched(dir, "panel-notes.png");
      expect(await readFile(join(dir, "panel-notes.png"), "utf8")).toBe("keep");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("with only names of the plan, its files are cleared and the run replaces them", async () => {
    const root = await scratch();
    try {
      const outDir = join(root, "out");
      // What an interrupted run leaves: the marker and some of the plan's PNGs, no manifest.
      await mkdir(outDir);
      await writeFile(join(outDir, inProgressMarker), "47");
      for (const name of complete.slice(0, 20)) await writeFile(join(outDir, name), "old");
      // A stand-in for the app binary: copies a complete set of shots into the output folder.
      const fresh = join(root, "fresh");
      await mkdir(fresh);
      for (const name of complete) await writeFile(join(fresh, name), "new");
      await writeFile(join(fresh, "manifest.json"), JSON.stringify(manifestOf(complete)));
      const binary = join(root, "render.sh");
      await writeFile(binary, `#!/bin/sh\ncp "${fresh}"/* "$2"/\n`);
      await chmod(binary, 0o755);

      expect(await shots({ pr: 47, sha: await head(), outDir }, async () => binary)).toEqual([]);
      const names = (await readdir(outDir)).sort();
      expect(names).toEqual([...complete, "manifest.json"].sort());
      for (const name of complete) expect(await readFile(join(outDir, name), "utf8")).toBe("new");
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });
});

describe("shots refuses before building", () => {
  const head = async () => (await new Response(Bun.spawn(["git", "rev-parse", "HEAD"], { stdout: "pipe" }).stdout).text()).trim();

  test("a SHA that is not the checkout, without touching the output folder", async () => {
    const dir = await folder({ "notes.txt": "keep" });
    let built = false;
    try {
      const other = (await head()) === sha ? "f".repeat(40) : sha;
      await expect(shots({ pr: 47, sha: other, outDir: join(dir, "out") }, async () => { built = true; return ""; }))
        .rejects.toThrow("Check out the PR head first");
      expect(built).toBe(false);
      expect(await readdir(dir)).toEqual(["notes.txt"]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("a folder holding foreign files, before the build", async () => {
    const dir = await folder({ "notes.txt": "keep" });
    let built = false;
    try {
      await expect(shots({ pr: 47, sha: await head(), outDir: dir }, async () => { built = true; return ""; }))
        .rejects.toThrow("notes.txt");
      expect(built).toBe(false);
      expect(await readdir(dir)).toEqual(["notes.txt"]);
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
      // A third run into the first folder, left as a run that stopped halfway
      // leaves it (marker and PNGs, no manifest), replaces its own files.
      await rm(join(first, "manifest.json"));
      await rm(join(first, "panel-empty-light.png"));
      await writeFile(join(first, inProgressMarker), "47");
      expect(await shots({ pr: 47, sha: head, outDir: first })).toEqual([]);

      const names = (await readdir(first)).sort();
      expect(names).not.toContain(inProgressMarker);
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
