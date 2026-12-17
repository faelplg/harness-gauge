// UI pre-review shots (#48): renders the panel and the menu bar item of this
// checkout to PNG from fictitious fixtures, with a manifest.json, for one PR head.
// Local and on demand only: no LLM or harness call, no loop, no schedule.
// Usage: bun run shots <PR> <SHA> [outDir]
import { mkdir, mkdtemp, readdir, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";

export const panelStates = ["lasts", "runs-out", "reached", "old-data", "error", "loading", "empty"] as const;
export const barBackgrounds = ["ffffff", "ececec", "d6d6d6", "000000", "1f1f22", "3a3a3a"] as const;

/**
 * Every PNG the command writes: each panel state in light, dark and Increase
 * Contrast, and the item in each state on each bar background. The end to end
 * test checks this list against the PNGs the Swift renderer writes.
 */
export const shotFiles: readonly string[] = panelStates.flatMap((state) => [
  `panel-${state}-light.png`, `panel-${state}-dark.png`, `panel-${state}-increase-contrast.png`,
  ...barBackgrounds.map((hex) => `menubar-${state}-${hex}.png`),
]);

const usage = "Usage: bun run shots <PR> <SHA> [outDir]";

export interface ShotsArgs { pr: number; sha: string; outDir: string }

/** The default folder: ~/.local/share/tecbot/ux-shots/harness-gauge/pr-<N>/<sha>/. */
export function defaultOutDir(home: string, pr: number, sha: string): string {
  return join(home, ".local", "share", "tecbot", "ux-shots", "harness-gauge", `pr-${pr}`, sha);
}

export function parseShotsArgs(args: string[], home: string): ShotsArgs {
  if (args.length < 2 || args.length > 3) throw new Error(usage);
  const [prArg, sha, outArg] = args as [string, string, string | undefined];
  if (outArg !== undefined && outArg.trim() === "") throw new Error(`outDir must not be empty. ${usage}`);
  if (!/^[1-9]\d*$/.test(prArg)) throw new Error(`PR must be a positive number, got "${prArg}". ${usage}`);
  if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error(`SHA must be the full 40-character commit, got "${sha}". ${usage}`);
  const pr = Number(prArg);
  return { pr, sha, outDir: outArg !== undefined ? resolve(outArg) : defaultOutDir(home, pr, sha) };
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
  for (const name of shotFiles.filter((n) => !pngs.includes(n))) problems.push(`missing ${name}`);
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

/** Written before rendering and removed once the folder is complete, so a run that stopped halfway is known as ours. */
export const inProgressMarker = ".shots-in-progress";

/** The PNG names the command writes; no other name is ever ours. */
const isShotFile = (name: string) => shotFiles.includes(name);

/** The PNGs a manifest of this command lists, or undefined if it is not one (another tool's, or corrupt). */
export function ownManifestFiles(manifest: unknown): string[] | undefined {
  const m = manifest as { pr?: unknown; sha?: unknown; fixtureNow?: unknown } | null;
  if (typeof m?.pr !== "number" || typeof m.sha !== "string" || typeof m.fixtureNow !== "string") return undefined;
  const files = manifestFiles(manifest);
  return files?.every(isShotFile) ? files : undefined;
}

/**
 * The files of an earlier run in `dir`, to remove before rendering again;
 * read-only. A folder that does not exist or is empty has none. Ours are a
 * manifest.json of this command and the PNGs it lists, or, after a run that
 * stopped halfway, the in-progress marker and PNGs of the plan (`shotFiles`).
 * Any other name, even a PNG that looks like a shot, or
 * anything that is not a regular file, stops the command: it never deletes
 * what it did not write.
 */
export async function earlierRun(dir: string): Promise<string[]> {
  let entries;
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw new Error(`Cannot use ${dir} as the output folder: ${(error as Error).message}`);
  }
  if (entries.length === 0) return [];
  const names = entries.map((e) => e.name);
  const manifest = names.includes("manifest.json")
    ? ownManifestFiles(await Bun.file(join(dir, "manifest.json")).json().catch(() => undefined))
    : undefined;
  const interrupted = names.includes(inProgressMarker);
  const owned = (name: string) =>
    (manifest !== undefined && (name === "manifest.json" || manifest.includes(name)))
    || (interrupted && (name === inProgressMarker || isShotFile(name)));
  const foreign = entries.filter((e) => !e.isFile() || !owned(e.name)).map((e) => e.name);
  if (foreign.length > 0) {
    throw new Error(`${dir} holds files this command did not write (${foreign.sort().join(", ")}). Pick an empty folder.`);
  }
  return names;
}

/** Removes the files of an earlier run (see `earlierRun`), or throws without removing anything. */
export async function clearEarlierRun(dir: string): Promise<void> {
  const names = await earlierRun(dir);
  await Promise.all(names.map((n) => rm(join(dir, n))));
}

async function output(cmd: string[], cwd: string): Promise<string> {
  const proc = Bun.spawn(cmd, { cwd, stdout: "pipe", stderr: "inherit" });
  const text = await new Response(proc.stdout).text();
  if ((await proc.exited) !== 0) throw new Error(`${cmd.join(" ")} failed`);
  return text.trim();
}

/** Builds the debug app and returns the path of its binary. */
async function buildBinary(root: string): Promise<string> {
  const build = ["swift", "build", "--package-path", join(root, "app")];
  if ((await Bun.spawn(build, { stdout: "inherit", stderr: "inherit" }).exited) !== 0) throw new Error("swift build failed");
  return join(await output([...build, "--show-bin-path"], root), "HarnessGauge");
}

/** Renders the shots of this checkout into `outDir` and checks the result. */
export async function shots({ pr, sha, outDir }: ShotsArgs, build = buildBinary): Promise<string[]> {
  const root = join(import.meta.dir, "..");
  const head = await output(["git", "rev-parse", "HEAD"], root);
  if (head !== sha) throw new Error(`This checkout is at ${head}, not ${sha}. Check out the PR head first.`);
  if (await output(["git", "status", "--porcelain"], root)) {
    console.warn(`Warning: the working tree has uncommitted changes; the shots show them, not only ${sha}.`);
  }
  // Refuse a folder that is not ours before the build, so nobody waits for it.
  await earlierRun(outDir);
  const binary = await build(root);

  const { now, scenarios, notification } = await import("./capture-fixtures.ts");
  const scratch = await mkdtemp(join(tmpdir(), "harness-gauge-shots-"));
  try {
    const fixture = join(scratch, "fixture.json");
    await Bun.write(fixture, JSON.stringify({ now, scenarios, notification }));
    await clearEarlierRun(outDir);
    await mkdir(outDir, { recursive: true });
    // If the render stops halfway, the marker tells the next run that the PNGs left here are ours.
    await Bun.write(join(outDir, inProgressMarker), `${pr} ${sha}\n`);
    const render = Bun.spawn(
      [binary, "--render-shots", outDir, "--fixture", fixture, "--pr", String(pr), "--sha", sha,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US"],
      // Pinned so nothing in the output follows the Mac's locale or time zone.
      { env: { ...process.env, TZ: "UTC", LANG: "en_US.UTF-8", LC_ALL: "en_US.UTF-8" }, stdout: "inherit", stderr: "inherit" },
    );
    if ((await render.exited) !== 0) throw new Error(`rendering the shots failed; run the command again to replace ${outDir}`);
    await rm(join(outDir, inProgressMarker));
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
