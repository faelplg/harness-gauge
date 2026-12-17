import { chmod, copyFile, mkdir, symlink, writeFile } from "node:fs/promises";
import { join, resolve } from "node:path";

const [prefix, optPrefix, version, binary, bun] = process.argv.slice(2);
if (!prefix || !optPrefix || !version || !binary || !bun) {
  throw new Error("Usage: bun scripts/package-homebrew.ts <prefix> <opt-prefix> <version> <HarnessGauge binary> <Bun executable>");
}

const app = "Harness Gauge.app";
const executable = "HarnessGauge";
const executablePath = join(app, "Contents", "MacOS", executable);
const label = "homebrew.mxcl.harness-gauge";
const root = resolve(optPrefix);

const collector = await Bun.build({
  entrypoints: [join(import.meta.dir, "../src/cli.ts")],
  target: "bun",
  outdir: join(prefix, "src"),
  naming: "cli.ts",
});
if (!collector.success) throw new AggregateError(collector.logs, "Could not bundle the collector");

const macos = join(prefix, app, "Contents", "MacOS");
const libexec = join(prefix, "libexec");
const bin = join(prefix, "bin");
await mkdir(macos, { recursive: true });
await mkdir(libexec, { recursive: true });
await mkdir(bin, { recursive: true });
await copyFile(binary, join(prefix, executablePath));
await chmod(join(prefix, executablePath), 0o755);
await symlink(resolve(bun), join(libexec, "bun"));

function shellQuote(value: string): string {
  return `'${value.replaceAll("'", "'\"'\"'")}'`;
}

await writeFile(join(bin, "harness-gauge"), `#!/bin/sh
exec ${shellQuote(join(root, "libexec", "bun"))} ${shellQuote(join(root, "src", "cli.ts"))} "$@"
`, { mode: 0o755 });

function xml(value: string): string {
  return value.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

function plist(contents: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
${contents}
</dict>
</plist>
`;
}

await writeFile(join(prefix, app, "Contents", "Info.plist"), plist(`  <key>CFBundleIdentifier</key>
  <string>org.harness-gauge.app</string>
  <key>CFBundleName</key>
  <string>Harness Gauge</string>
  <key>CFBundleExecutable</key>
  <string>${executable}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${xml(version)}</string>
  <key>CFBundleVersion</key>
  <string>${xml(version)}</string>
  <key>LSUIElement</key>
  <true/>`));

await writeFile(join(prefix, `${label}.plist`), plist(`  <key>Label</key>
  <string>${label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${xml(join(root, executablePath))}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HARNESS_GAUGE_ROOT</key>
    <string>${xml(root)}</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Interactive</string>`));
