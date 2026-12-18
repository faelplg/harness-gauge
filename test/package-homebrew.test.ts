import { expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import {
  appendFile, chmod, lstat, mkdir, mkdtemp, readdir, readFile, readlink, rm, symlink, unlink, writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";

const repo = join(import.meta.dir, "..");
const macTest = process.platform === "darwin" ? test : test.skip;
const agentFile = "homebrew.mxcl.harness-gauge.plist";

// Load the real formula with a minimal DSL stub. Stop as soon as install reaches the build setup.
const formulaProbe = `
class Formula
  def self.desc(*); end
  def self.homepage(*); end
  def self.version(*); end
  def self.license(*); end
  def self.url(*); end
  def self.sha256(*); end
  def self.head(*); end
  def self.depends_on(*); end
  def self.service; end
  def self.test; end

  def buildpath
    puts "build setup reached"
    exit 0
  end

  def odie(message)
    abort message
  end
end

class ErrorDuringExecution < StandardError
end

module Utils
  def self.safe_popen_read(*args)
    raise "unexpected command" unless args == ["swift", "--version"]
    banner = ARGV.fetch(1)
    raise ErrorDuringExecution if banner == "failed Swift probe"
    banner
  end
end

load ARGV.fetch(0)
HarnessGauge.new.install
`;

macTest.each([
  ["Apple Swift version 6.0.3 (swiftlang-6.0.3 clang-1600)", "found Swift 6.0.3"],
  ["Apple Swift version 6.1.2 (swiftlang-6.1.2 clang-1700)", "found Swift 6.1.2"],
  ["swift-driver version: 1.120.5 Apple Swift version 6.2 (swiftlang-6.2 clang-1700)", null],
  ["swift-driver version: 1.148.6 Apple Swift version 6.3.3 (swiftlang-6.3.3 clang-2100)", null],
  ["Apple Swift version 6.10.1", null],
  ["swift-driver version: 1.148.6", "could not detect Swift"],
  ["failed Swift probe", "could not detect Swift"],
])("checks the compiler version before starting the build (%s)", (banner, rejection) => {
  const result = Bun.spawnSync(["/usr/bin/ruby", "-e", formulaProbe, join(repo, "Formula/harness-gauge.rb"), banner]);
  expect(result.exitCode).toBe(rejection ? 1 : 0);
  if (rejection) {
    expect(result.stdout.toString()).toBe("");
    expect(result.stderr.toString()).toContain(`Harness Gauge requires Swift 6.2 or newer (${rejection}).`);
    expect(result.stderr.toString()).toContain("Command Line Tools 26");
  } else {
    expect(result.stdout.toString()).toBe("build setup reached\n");
  }
}, 30_000);

function run(command: string[], options?: { cwd?: string; env?: Record<string, string> }): string {
  const result = Bun.spawnSync(command, options);
  if (result.exitCode !== 0) throw new Error(`${command[0]} exited with ${result.exitCode}\n${result.stderr.toString()}`);
  return result.stdout.toString();
}

async function installPackage(directory: string, opt: string, version: string) {
  const prefix = join(directory, "Cellar", "harness-gauge", version);
  const binary = join(directory, `HarnessGauge-${version}`);
  await writeFile(binary, `#!/bin/sh
printf 'app ${version}\\n'
if [ -n "$HARNESS_GAUGE_ROOT" ]; then
  exec "$HARNESS_GAUGE_ROOT/libexec/bun" "$HARNESS_GAUGE_ROOT/src/cli.ts" --only claude
fi
`, { mode: 0o755 });
  run([process.execPath, join(repo, "scripts/package-homebrew.ts"), prefix, opt, version, binary, process.execPath], {
    cwd: directory,
  });
  return prefix;
}

async function withPackage(check: (paths: { directory: string; prefix: string; opt: string }) => Promise<void>) {
  const directory = await mkdtemp(join(tmpdir(), "harness-gauge-package-"));
  try {
    const opt = join(directory, "opt & tools' paths", "harness-gauge");
    const prefix = await installPackage(directory, opt, "0.1.1");
    await mkdir(dirname(opt));
    await symlink(prefix, opt);
    await check({ directory, prefix, opt });
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

function readPlist(path: string) {
  return JSON.parse(run(["/usr/bin/plutil", "-convert", "json", "-o", "-", path]));
}

function collectorEnv(directory: string) {
  return { HOME: join(directory, "home"), XDG_CACHE_HOME: join(directory, "cache"), CODEX_HOME: join(directory, "codex") };
}

async function writeClaudeSnapshot(home: string) {
  const now = Date.now();
  const cache = join(home, "Library", "Caches", "harness-gauge");
  await mkdir(cache, { recursive: true });
  await writeFile(join(cache, "claude-rate-limits.json"), JSON.stringify({
    capturedAt: new Date(now).toISOString(),
    rateLimits: [{ kind: "five_hour", percentUsed: 42, resetsAt: new Date(now + 60 * 60_000).toISOString() }],
  }));
}

async function writeCodexSnapshot(codexHome: string) {
  const sessions = join(codexHome, "sessions");
  await mkdir(sessions, { recursive: true });
  await writeFile(join(sessions, "codex.jsonl"), JSON.stringify({
    timestamp: new Date().toISOString(),
    payload: { rate_limits: { primary: {
      used_percent: 27, window_minutes: 300, resets_at: Math.floor(Date.now() / 1000) + 3600,
    } } },
  }) + "\n");
}

const cliHelp = `Usage: harness-gauge [--only <harness>] [--no-alerts] [--force]

Reads Claude Code and Codex usage, prints it as JSON, and sends a
notification when a limit crosses 80% or 95%.

  --only <harness>  Read only this tool (claude, codex); can be repeated.
                    A partial read sends no notifications.
  --no-alerts       Send no notifications and leave alert state unchanged.
  --force           Kept for compatibility; has no effect.
  -h, --help        Show this help.

Each full run also saves its readings to a short history (the last hour
for 5-hour limits, the last day for weekly ones) that the pace forecast
uses. A partial read uses that history but doesn't save to it.
`;

test("the packaged command prints exact help and diagnostics and selects v1 tools", async () => {
  await withPackage(async ({ directory, prefix }) => {
    expect(await readdir(join(prefix, "bin"))).toEqual(["harness-gauge"]);
    const bin = join(directory, "bin");
    await mkdir(bin);
    const cli = join(bin, "harness-gauge");
    await symlink(join(prefix, "bin", "harness-gauge"), cli);
    const env = collectorEnv(directory);
    const invoke = (...args: string[]) => {
      const result = Bun.spawnSync([cli, ...args], { cwd: directory, env });
      return { code: result.exitCode, stdout: result.stdout.toString(), stderr: result.stderr.toString() };
    };

    for (const flag of ["--help", "-h"]) {
      expect(invoke(flag)).toEqual({ code: 0, stdout: cliHelp, stderr: "" });
    }
    expect(invoke("--help", "--only", "foo")).toEqual({ code: 0, stdout: cliHelp, stderr: "" });
    expect(invoke("--only", "claude", "--only", "cursor")).toEqual({
      code: 2, stdout: "",
      stderr: "harness-gauge: cursor isn't supported in this version. Use --only claude or --only codex.\n",
    });
    for (const arg of ["--bogus", "--only"]) {
      expect(invoke(arg)).toEqual({ code: 2, stdout: "", stderr: cliHelp });
    }
    for (const tool of ["antigravity", "copilot", "cursor"]) {
      expect(invoke("--only", tool)).toEqual({
        code: 2, stdout: "",
        stderr: `harness-gauge: ${tool} isn't supported in this version. Use --only claude or --only codex.\n`,
      });
    }
    expect(invoke("--only", "foo")).toEqual({
      code: 2, stdout: "",
      stderr: 'harness-gauge: unknown tool "foo". Use --only claude or --only codex.\n',
    });

    await writeClaudeSnapshot(env.HOME);
    await writeCodexSnapshot(env.CODEX_HOME);
    for (const [harness, usedPct] of [["claude", 42], ["codex", 27]] as const) {
      const result = invoke("--only", harness);
      expect(result).toMatchObject({ code: 0, stderr: "" });
      expect(JSON.parse(result.stdout)).toMatchObject([{ harness, status: "ok", windows: [{ usedPct }] }]);
    }
    const both = invoke("--only", "claude", "--only", "codex");
    expect(both).toMatchObject({ code: 0, stderr: "" });
    expect(JSON.parse(both.stdout)).toMatchObject([{ harness: "claude" }, { harness: "codex" }]);
  });
});

macTest("packages the menu bar app and LaunchAgent under the prefix", async () => {
  await withPackage(async ({ prefix, opt }) => {
    const contents = "Harness Gauge.app/Contents";
    expect(readPlist(join(prefix, contents, "Info.plist"))).toMatchObject({
      CFBundleIdentifier: "org.harness-gauge.app",
      CFBundleName: "Harness Gauge",
      CFBundleExecutable: "HarnessGauge",
      CFBundlePackageType: "APPL",
      CFBundleShortVersionString: "0.1.1",
      CFBundleVersion: "0.1.1",
      LSUIElement: true,
    });
    const label = "homebrew.mxcl.harness-gauge";
    const agent = readPlist(join(prefix, agentFile));
    expect(agent).toMatchObject({
      Label: label,
      EnvironmentVariables: { HARNESS_GAUGE_ROOT: opt },
      RunAtLoad: true,
      KeepAlive: { SuccessfulExit: false },
      LimitLoadToSessionType: "Aqua",
      ProcessType: "Interactive",
    });
    expect(agent.ProgramArguments).toEqual([join(opt, contents, "MacOS", "HarnessGauge")]);
    expect(run(agent.ProgramArguments, { env: {} })).toBe("app 0.1.1\n");
    expect(await readlink(join(prefix, "libexec/bun"))).toBe(resolve(process.execPath));
  });
});

macTest("the Swift collector runs the packaged CLI using the LaunchAgent root", async () => {
  await withPackage(async ({ directory, prefix }) => {
    const probe = join(directory, "collector-probe");
    const main = join(directory, "main.swift");
    const sources = join(repo, "app/Sources/HarnessGauge");
    // The probe lives outside the keg, so walking up from the executable cannot find the collector.
    // The app always runs the full collector; the probe checks the Claude Code report.
    await writeFile(main, `let reports = try await Collector.collect()
for report in reports where report.harness == "claude" {
    print(report.harness, report.worstPct ?? -1)
}
`);
    run([
      "swiftc", "-swift-version", "6", "-module-cache-path", join(directory, "module-cache"),
      main, ...["Collector.swift", "Model.swift", "Status.swift", "Theme.swift"].map((file) => join(sources, file)),
      "-o", probe,
    ]);

    const marker = join(directory, "bun-used");
    const sentinel = join(directory, "sentinel-bun");
    await writeFile(sentinel, `#!/bin/sh
printf '%s\\n' "$1" > "$TEST_BUN_MARKER"
exec "$TEST_REAL_BUN" "$@"
`, { mode: 0o755 });
    await unlink(join(prefix, "libexec/bun"));
    await symlink(sentinel, join(prefix, "libexec/bun"));

    const env = collectorEnv(directory);
    await writeClaudeSnapshot(env.HOME);
    const agent = readPlist(join(prefix, agentFile));
    const output = run([probe], {
      cwd: directory,
      env: { ...env, ...agent.EnvironmentVariables, TEST_BUN_MARKER: marker, TEST_REAL_BUN: process.execPath },
    });
    expect(output).toBe("claude 42.0\n");
    expect(await readFile(marker, "utf8")).toBe(join(agent.EnvironmentVariables.HARNESS_GAUGE_ROOT, "src/cli.ts") + "\n");
  });
}, 120_000);

macTest("the bundled full refresh writes history and SQLite locks outside the read-only keg", async () => {
  await withPackage(async ({ directory, prefix, opt }) => {
    const env = collectorEnv(directory);
    await writeClaudeSnapshot(env.HOME);
    await writeCodexSnapshot(env.CODEX_HOME);
    const entries = (await readdir(prefix, { recursive: true })).sort();
    const modes = new Map<string, number>();
    try {
      for (const relative of [...entries, ""]) {
        const path = join(prefix, relative);
        const stat = await lstat(path);
        if (stat.isSymbolicLink()) continue;
        modes.set(path, stat.mode & 0o777);
        await chmod(path, stat.mode & 0o555);
      }

      const command = [join(opt, "libexec/bun"), join(opt, "src/cli.ts")];
      const result = Bun.spawnSync(command, { cwd: prefix, env });
      expect({ code: result.exitCode, stderr: result.stderr.toString() }).toEqual({ code: 0, stderr: "" });
      expect(JSON.parse(result.stdout.toString()).map((report: { harness: string }) => report.harness))
        .toEqual(["claude", "codex"]);
      const cache = join(env.XDG_CACHE_HOME, "harness-gauge");
      expect(await Bun.file(join(cache, "history.json")).json()).toMatchObject({
        "claude:five_hour": { readings: [{ pct: 42 }] },
        "codex:primary": { readings: [{ pct: 27 }] },
      });
      expect(await readdir(cache)).toEqual(expect.arrayContaining([
        "history.json.lock.sqlite", "alerts.lock.sqlite", "alerts.json",
      ]));

      // A competing writer holds the lock, so the bundled refresh skips alert state writes.
      using alertLock = new Database(join(cache, "alerts.lock.sqlite"));
      alertLock.run("BEGIN IMMEDIATE");
      const alertState = join(cache, "alerts.json");
      await unlink(alertState);
      run(command, { cwd: prefix, env });
      expect(await Bun.file(alertState).exists()).toBe(false);
      alertLock.run("ROLLBACK");
      run(command, { cwd: prefix, env });
      expect(await Bun.file(alertState).exists()).toBe(true);

      const cursor = Bun.spawnSync([...command, "--only", "cursor"], { cwd: prefix, env });
      expect(cursor.exitCode).toBe(2);
      expect(cursor.stdout.toString()).toBe("");
      expect(cursor.stderr.toString()).toBe("harness-gauge: cursor isn't supported in this version. Use --only claude or --only codex.\n");
      expect((await readdir(prefix, { recursive: true })).sort()).toEqual(entries);
    } finally {
      for (const [path, mode] of modes) await chmod(path, mode);
    }
  });
});

macTest("the 0.1.1 LaunchAgent uses the 0.1.2 app and collector after an opt upgrade", async () => {
  await withPackage(async ({ directory, prefix, opt }) => {
    const agent = readPlist(join(prefix, agentFile));
    const env = collectorEnv(directory);
    await writeClaudeSnapshot(env.HOME);
    const launch = () => run(agent.ProgramArguments, { cwd: directory, env: { ...env, ...agent.EnvironmentVariables } });
    expect(launch()).toStartWith("app 0.1.1\n");

    const upgraded = await installPackage(directory, opt, "0.1.2");
    await appendFile(join(upgraded, "src/cli.ts"), "\nconsole.log('collector 0.1.2');\n");
    await unlink(opt);
    await symlink(upgraded, opt);

    const [app, ...rest] = launch().trimEnd().split("\n");
    expect(app).toBe("app 0.1.2");
    expect(rest.pop()).toBe("collector 0.1.2");
    expect(JSON.parse(rest.join("\n"))).toMatchObject([{ harness: "claude", windows: [{ usedPct: 42 }] }]);
  });
});
