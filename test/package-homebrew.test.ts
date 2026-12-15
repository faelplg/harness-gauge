import { expect, test } from "bun:test";
import { mkdir, mkdtemp, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const repo = join(import.meta.dir, "..");
const macTest = process.platform === "darwin" ? test : test.skip;

function run(command: string[], options?: { cwd?: string; env?: Record<string, string> }): string {
  const result = Bun.spawnSync(command, options);
  if (result.exitCode !== 0) throw new Error(`${command[0]} exited with ${result.exitCode}\n${result.stderr.toString()}`);
  return result.stdout.toString();
}

async function withPackage(check: (paths: { directory: string; prefix: string; opt: string }) => Promise<void>) {
  const directory = await mkdtemp(join(tmpdir(), "quota-pill-package-"));
  try {
    const prefix = join(directory, "Cellar", "harness-gauge", "0.1.1");
    const opt = join(directory, "opt & tools", "harness-gauge");
    const binary = join(directory, "QuotaPill");
    await writeFile(binary, "#!/bin/sh\nprintf 'packaged app\\n'\n", { mode: 0o755 });
    run([process.execPath, join(repo, "scripts/package-homebrew.ts"), prefix, opt, "0.1.1", binary, process.execPath], {
      cwd: directory,
    });
    await mkdir(join(opt, ".."));
    await symlink(prefix, opt);
    await check({ directory, prefix, opt });
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

function readPlist(path: string) {
  return JSON.parse(run(["/usr/bin/plutil", "-convert", "json", "-o", "-", path]));
}

macTest("packages the menu bar app and LaunchAgent under the prefix", async () => {
  await withPackage(async ({ prefix, opt }) => {
    const contents = "Harness Gauge.app/Contents";
    expect(readPlist(join(prefix, contents, "Info.plist"))).toMatchObject({
      CFBundleIdentifier: "org.quota-pill.app",
      CFBundleName: "Harness Gauge",
      CFBundleExecutable: "QuotaPill",
      CFBundlePackageType: "APPL",
      CFBundleShortVersionString: "0.1.1",
      CFBundleVersion: "0.1.1",
      LSUIElement: true,
    });
    const label = "homebrew.mxcl.harness-gauge";
    const agent = readPlist(join(prefix, `${label}.plist`));
    expect(agent).toMatchObject({
      Label: label,
      EnvironmentVariables: { QUOTA_PILL_ROOT: opt },
      RunAtLoad: true,
      KeepAlive: { SuccessfulExit: false },
      LimitLoadToSessionType: "Aqua",
      ProcessType: "Interactive",
    });
    expect(agent.ProgramArguments).toEqual([join(opt, contents, "MacOS", "QuotaPill")]);
    expect(run(agent.ProgramArguments)).toBe("packaged app\n");
  });
});

macTest("the Swift collector runs the packaged CLI using the LaunchAgent root", async () => {
  await withPackage(async ({ directory, prefix }) => {
    const probe = join(directory, "collector-probe");
    const main = join(directory, "main.swift");
    const sources = join(repo, "app/Sources/QuotaPill");
    // The probe lives outside the keg, so walking up from the executable cannot find the collector.
    await writeFile(main, `let reports = try await Collector.collect(only: "claude")
for report in reports {
    print(report.harness, report.worstPct ?? -1)
}
`);
    run([
      "swiftc", "-swift-version", "6", "-module-cache-path", join(directory, "module-cache"),
      main, ...["Collector.swift", "Model.swift", "Status.swift", "Theme.swift"].map((file) => join(sources, file)),
      "-o", probe,
    ]);

    const cache = join(directory, "home", "Library", "Caches", "quota-pill");
    await mkdir(cache, { recursive: true });
    await writeFile(join(cache, "claude-rate-limits.json"), JSON.stringify({
      capturedAt: new Date().toISOString(),
      rateLimits: [{ kind: "five_hour", percentUsed: 42 }],
    }));
    const agent = readPlist(join(prefix, "homebrew.mxcl.harness-gauge.plist"));
    const output = run([probe], {
      cwd: directory,
      env: { ...agent.EnvironmentVariables, HOME: join(directory, "home"), XDG_CACHE_HOME: join(directory, "cache") },
    });
    expect(output).toBe("claude 42.0\n");
  });
}, 120_000);
