import { parseArgs } from "node:util";
import { deliverAlerts, loadState, saveState, withAlertLock } from "./alerts.ts";
import { adapters, collectWithPace } from "./collect.ts";
import type { HarnessId } from "./types.ts";

const HARNESSES = adapters.map((a) => a.harness);
const UNSUPPORTED_HARNESSES = ["antigravity", "copilot", "cursor"];

const HELP = `Usage: harness-gauge [--only <harness>] [--no-alerts] [--force]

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

const USAGE = `Usage: bun src/cli.ts [--only <harness>] [--force] [--no-alerts]

  Prints normalized source reports as JSON and notifies when a quota crosses
  80% or 95%.

  --only <harness>  Queries only this harness (${HARNESSES.join(", ")}); can be repeated.
                    A partial refresh sends no notifications, like --no-alerts
  --force           Accepted for compatibility. Currently has no effect.
  --no-alerts       Sends no notifications and does not change alert state

  Each full run also adds its readings to a short history (the last hour for
  5-hour limits, the last day for weekly ones) that the pace forecast uses.
  A partial refresh reads it but does not write it.`;

async function main(argv: string[]): Promise<number> {
  let values;
  try {
    ({ values } = parseArgs({
      args: argv,
      options: {
        only: { type: "string", multiple: true },
        force: { type: "boolean" },
        "no-alerts": { type: "boolean" },
        help: { type: "boolean", short: "h" },
      },
    }));
  } catch {
    console.error(USAGE);
    return 2;
  }
  if (values.help) {
    process.stdout.write(HELP);
    return 0;
  }
  const invalid = values.only?.find((h) => !HARNESSES.includes(h as HarnessId));
  if (invalid !== undefined) {
    const reason = UNSUPPORTED_HARNESSES.includes(invalid)
      ? `${invalid} isn't supported in this version`
      : `unknown tool ${JSON.stringify(invalid)}`;
    console.error(`harness-gauge: ${reason}. Use --only claude or --only codex.`);
    return 2;
  }

  const only = values.only as HarnessId[] | undefined;
  const now = new Date();
  const reports = await collectWithPace(now, {
    only, force: values.force,
    // The report still prints: the pace then rests on this run's readings alone.
    onHistoryError: (error) => console.error(`harness-gauge: reading history not saved: ${error instanceof Error ? error.message : String(error)}`),
  });

  // Only a full refresh evaluates alerts; a partial one would race it over the state.
  if (!values["no-alerts"] && !only) {
    await withAlertLock(async () => saveState(await deliverAlerts(reports, await loadState(), now)));
  }

  process.stdout.write(JSON.stringify(reports, null, 2) + "\n");
  return 0;
}

process.exitCode = await main(process.argv.slice(2));
