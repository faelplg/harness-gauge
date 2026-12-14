import { parseArgs } from "node:util";
import { evaluateAlerts, loadState, notify, saveState } from "./alerts.ts";
import { adapters, collectAll } from "./collect.ts";
import { colorEnabled, formatText } from "./state.ts";
import type { HarnessId } from "./types.ts";

const HARNESSES = adapters.map((a) => a.harness);

const USAGE = `Usage: bun src/cli.ts [--only <harness>] [--text] [--force] [--no-alerts]

  Prints normalized source reports as JSON and notifies when a quota crosses
  80% or 95%.

  --text            Prints one readable line per harness instead of JSON:
                    ✓ ok, ▲ warn (80%), ■ critical (95%), ○ stale or unknown.
                    Colour only on a terminal, and never with NO_COLOR set
  --only <harness>  Queries only this harness (${HARNESSES.join(", ")}); can be repeated
  --force           Accepted for compatibility. Currently has no effect.
  --no-alerts       Sends no notifications and does not change alert state`;

async function main(argv: string[]): Promise<number> {
  let values;
  try {
    ({ values } = parseArgs({
      args: argv,
      options: {
        only: { type: "string", multiple: true },
        text: { type: "boolean" },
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
  const reports = await collectAll(now, { only, force: values.force });

  if (!values["no-alerts"]) {
    const { alerts, next } = evaluateAlerts(reports, await loadState(), now);
    await Promise.all(alerts.map(notify));
    await saveState(next);
  }

  process.stdout.write(values.text
    ? formatText(reports, now, colorEnabled(process.env, process.stdout.isTTY === true))
    : JSON.stringify(reports, null, 2) + "\n");
  return 0;
}

process.exitCode = await main(process.argv.slice(2));
