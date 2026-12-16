// UI pre-review shots (#48): renders the panel and the menu bar item of this
// checkout to PNG from fictitious fixtures, with a manifest.json, for one PR head.
// Local and on demand only: no LLM or harness call, no loop, no schedule.
// Usage: bun run shots <PR> <SHA> [outDir]
import { mkdtemp, readdir, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";

export const panelStates = ["lasts", "runs-out", "reached", "old-data", "error", "loading", "empty"] as const;
export const barBackgrounds = ["ffffff", "ececec", "d6d6d6", "000000", "1f1f22", "3a3a3a"] as const;

const usage = "Usage: bun run shots <PR> <SHA> [outDir]";

export interface ShotsArgs { pr: number; sha: string; outDir: string }

/** The default folder: ~/.local/share/tecbot/ux-shots/quota-pill/pr-<N>/<sha>/. */
export function defaultOutDir(home: string, pr: number, sha: string): string {
  return join(home, ".local", "share", "tecbot", "ux-shots", "quota-pill", `pr-${pr}`, sha);
}

export function parseShotsArgs(args: string[], home: string): ShotsArgs {
  if (args.length < 2 || args.length > 3) throw new Error(usage);
  const [prArg, sha, outArg] = args as [string, string, string | undefined];
  if (!/^[1-9]\d*$/.test(prArg)) throw new Error(`PR must be a positive number, got "${prArg}". ${usage}`);
  if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error(`SHA must be the full 40-character commit, got "${sha}". ${usage}`);
  const pr = Number(prArg);
  return { pr, sha, outDir: outArg ? resolve(outArg) : defaultOutDir(home, pr, sha) };
}

/** The names listed in a manifest, or undefined if it is not one this command writes. */
export function manifestFiles(manifest: unknown): string[] | undefined {
  const files = (manifest as { files?: unknown } | null)?.files;
  if (!Array.isArray(files)) return undefined;
  const names = files.map((f) => (f as { file?: unknown })?.file);
  return names.every((n): n is string => typeof n === "string") ? names : undefined;
}

/**
 * What is wrong with a shots folder, as the issue's done-check reads it: the
 * 7 panel states in light and dark, an Increase Contrast pass of each, the
 * item on the 6 bar backgrounds, and a manifest listing exactly the PNGs.
 */
export function checkShots(entries: string[], manifest: unknown): string[] {
  const problems: string[] = [];
  const pngs = entries.filter((e) => e.endsWith(".png")).sort();
  for (const state of panelStates) {
    for (const theme of ["light", "dark"]) {
      if (!pngs.includes(`panel-${state}-${theme}.png`)) problems.push(`missing panel-${state}-${theme}.png`);
    }
    if (!pngs.includes(`panel-${state}-increase-contrast.png`)) problems.push(`missing panel-${state}-increase-contrast.png`);
    for (const hex of barBackgrounds) {
      if (!pngs.includes(`menubar-${state}-${hex}.png`)) problems.push(`missing menubar-${state}-${hex}.png`);
    }
  }
  const listed = manifestFiles(manifest);
  if (!listed) {
    problems.push("manifest.json has no files list");
  } else {
    const sorted = [...listed].sort();
    for (const name of sorted.filter((n) => !pngs.includes(n))) problems.push(`manifest lists ${name}, not on disk`);
    for (const name of pngs.filter((n) => !sorted.includes(n))) problems.push(`${name} on disk, not in the manifest`);
    if (new Set(sorted).size !== sorted.length) problems.push("manifest lists a file twice");
  }
  return problems;
}

/**
 * Empties a folder from an earlier run so the manifest stays exact. Only
 * manifest.json and the PNGs it lists are removed; anything else in the
 * folder stops the command instead of being deleted.
 */
export async function clearEarlierRun(dir: string): Promise<void> {
  let entries: string[];
  try {
    entries = await readdir(dir);
  } catch {
    return;
  }
  if (entries.length === 0) return;
  const manifest = entries.includes("manifest.json")
    ? manifestFiles(await Bun.file(join(dir, "manifest.json")).json().catch(() => undefined))
    : undefined;
  const owned = new Set(["manifest.json", ...(manifest ?? [])]);
  const foreign = entries.filter((e) => !owned.has(e));
  if (!manifest || foreign.length > 0) {
    throw new Error(`${dir} holds files this command did not write (${(manifest ? foreign : entries).join(", ")}). Pick an empty folder.`);
  }
  await Promise.all(entries.map((e) => rm(join(dir, e))));
}

async function output(cmd: string[], cwd: string): Promise<string> {
  const proc = Bun.spawn(cmd, { cwd, stdout: "pipe", stderr: "inherit" });
  const text = await new Response(proc.stdout).text();
  if ((await proc.exited) !== 0) throw new Error(`${cmd.join(" ")} failed`);
  return text.trim();
}

/** Renders the shots of this checkout into `outDir` and checks the result. */
export async function shots({ pr, sha, outDir }: ShotsArgs): Promise<string[]> {
  const root = join(import.meta.dir, "..");
  const head = await output(["git", "rev-parse", "HEAD"], root);
  if (head !== sha) throw new Error(`This checkout is at ${head}, not ${sha}. Check out the PR head first.`);
  if (await output(["git", "status", "--porcelain"], root)) {
    console.warn(`Warning: the working tree has uncommitted changes; the shots show them, not only ${sha}.`);
  }

  const build = ["swift", "build", "--package-path", join(root, "app")];
  if ((await Bun.spawn(build, { stdout: "inherit", stderr: "inherit" }).exited) !== 0) throw new Error("swift build failed");
  const binPath = await output([...build, "--show-bin-path"], root);

  const { now, scenarios, notification } = await import("./capture-fixtures.ts");
  const scratch = await mkdtemp(join(tmpdir(), "quota-pill-shots-"));
  try {
    const fixture = join(scratch, "fixture.json");
    await Bun.write(fixture, JSON.stringify({ now, scenarios, notification }));
    await clearEarlierRun(outDir);
    const render = Bun.spawn(
      [join(binPath, "QuotaPill"), "--render-shots", outDir, "--fixture", fixture, "--pr", String(pr), "--sha", sha,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US"],
      // Pinned so nothing in the output follows the Mac's locale or time zone.
      { env: { ...process.env, TZ: "UTC", LANG: "en_US.UTF-8", LC_ALL: "en_US.UTF-8" }, stdout: "inherit", stderr: "inherit" },
    );
    if ((await render.exited) !== 0) throw new Error("rendering the shots failed");
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
  return checkShots(await readdir(outDir), await Bun.file(join(outDir, "manifest.json")).json());
}

if (import.meta.main) {
  try {
    const args = parseShotsArgs(Bun.argv.slice(2), homedir());
    const problems = await shots(args);
    if (problems.length > 0) {
      console.error(`The shots in ${args.outDir} are incomplete:\n${problems.map((p) => `- ${p}`).join("\n")}`);
      process.exit(1);
    }
    console.log(`Shots for PR #${args.pr} at ${args.sha}: ${args.outDir}`);
  } catch (error) {
    console.error((error as Error).message);
    process.exit(2);
  }
}
