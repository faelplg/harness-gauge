import { parseArgs } from "node:util";
import { deliverAlerts, loadState, saveState, withAlertLock } from "./alerts.ts";
import { adapters, collectWithPace } from "./collect.ts";
import type { HarnessId } from "./types.ts";

const HARNESSES = adapters.map((a) => a.harness);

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
      },
    }));
  } catch {
    console.error(USAGE);
    return 2;
  }
  const only = values.only as HarnessId[] | undefined;
  if (only?.some((h) => !HARNESSES.includes(h))) {
    console.error(USAGE);
    return 2;
  }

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
