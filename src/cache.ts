import { mkdir, rename, rm } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

export function cachePath(name: string): string {
  const base = process.env.XDG_CACHE_HOME || join(homedir(), "Library", "Caches");
  return join(base, "harness-gauge", name);
}

export async function readJson<T>(path: string): Promise<T | undefined> {
  try {
    return await Bun.file(path).json();
  } catch {
    return undefined;
  }
}

export async function writeJson(path: string, value: unknown): Promise<void> {
  await mkdir(dirname(path), { recursive: true });
  // Write a sibling temp file and rename it, so readers never see a partial file.
  const temp = `${path}.${process.pid}.${Date.now()}.tmp`;
  try {
    await Bun.write(temp, JSON.stringify(value, null, 2));
    await rename(temp, path);
  } catch (error) {
    // A failed write or rename leaves no temp file behind, however often it repeats.
    await rm(temp, { force: true }).catch(() => {});
    throw error;
  }
}
