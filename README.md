# Harness Gauge

A macOS menu bar item that shows how much of your Claude Code and Codex quotas you have used.

The item shows each tool's vendor logo, a state glyph and the 5-hour limit in whole %, always Claude Code first, then Codex. A Codex account without a 5-hour limit shows its weekly limit in the same place. The glyph shape carries the state: a circle with a check lasts until reset, a triangle with `!` runs out before reset, and a square with `×` means the limit is reached. The state comes from the pace of recent readings: a least-squares line over the last hour (5-hour limit) or day (weekly limit), projected to the reset. With fewer than 3 readings or under 15 minutes of data it follows the plain % instead (attention from 80%). A change between lasting and running out waits for a second reading that agrees, while 100% shows at once. Each panel row says why, for example "At this pace it runs out in ~1h 17m · resets in 2h 10m", and its meter shows the projection up to the track end, with an end mark when it passes 100%. Data states use a neutral colour: a dashed clock for old data and a diamond with `!` for an error, each with `–` instead of a %; three dots while loading, with no `–`; and a gauge outline with `–` when one tool has no usage. When neither tool has usage, the item is a single gauge outline with no `–`. A limit without a reset time says "reset time unknown" in the panel.

Fresh readings can trigger macOS notifications at 80% and 95% for each 5-hour and weekly limit, once per threshold in each reset cycle. If a reading crosses both thresholds, only the higher one fires. A notification titled `Claude Code: 80% of 5-hour limit used` might say `Already at 82%. Resets in 2h 10m.` The body follows the panel’s reason and includes a future reset when available. A reading that first crosses the 95% threshold at 100% uses the title `Claude Code: 5-hour limit reached` and includes only the reset sentence when available.

Claude Code and Codex readings are old after more than 30 minutes without a new one, checked again as time passes. The item then shows the old-data glyph and `–`, and the panel keeps the last percentages with their age, marked as not current. Old and invalid readings do not trigger alerts.

Click the item, or activate it from the keyboard or VoiceOver, to open the panel: the 5-hour and weekly limits of each tool with a meter, the % used and the time to reset. Esc or a second click closes it. The ↻ in the panel rereads local usage data; new measurements appear after the respective tool records them. Right-click the item for "Refresh Now" and "Quit Harness Gauge". If the menu bar is full, macOS may hide the item; readings and notifications keep working.

You only need the harnesses you actually use. A tool without recorded usage shows the gauge glyph.

## Requirements

- macOS 15 or later.
- [Bun](https://bun.sh).
- Xcode 26 or its Command Line Tools (`xcode-select --install`), for Swift 6.2. Xcode 26 needs macOS 15.6 or later.

## Installation

### Homebrew

There is no stable version yet: until the next release tag, the formula installs only the latest `main` with `--HEAD`.

If you already run Harness Gauge from a checkout, run `bun run uninstall-gauge` there before switching to Homebrew.

```sh
brew tap faelplg/harness-gauge https://github.com/faelplg/harness-gauge
brew install --HEAD faelplg/harness-gauge/harness-gauge
brew services start harness-gauge
```

Homebrew installs Bun and builds the app from source on your Mac, so the app bundle carries no download quarantine flag. Leave macOS Gatekeeper enabled. Start the service as your logged-in user so the item appears in your menu bar and starts at login.

To upgrade to the latest `main`, then restart the running app:

```sh
brew update
brew upgrade --fetch-HEAD harness-gauge
brew services restart harness-gauge
```

To uninstall, stop the service first. This unloads the LaunchAgent and removes its login registration before Homebrew removes the app and collector.

```sh
brew services stop harness-gauge &&
  brew uninstall harness-gauge
```

### From a checkout

```sh
git clone https://github.com/faelplg/harness-gauge.git
cd harness-gauge
bun install
bun run install-gauge
```

`install-gauge` builds the app and registers a LaunchAgent (`~/Library/LaunchAgents/org.harness-gauge.agent.plist`) that starts it at login and restarts it after a crash, but respects "Quit". Installation and uninstallation also remove older Harness Gauge agents pointing to the same checkout.

The app runs from the checkout, so keep the folder where it is. If you move it, run `bun run install-gauge` again. To update, pull and reinstall:

```sh
git pull
bun install
bun run install-gauge
```

To remove it:

```sh
bun run uninstall-gauge
```

### Claude Code plugin

Claude Code reports your plan usage only to code running inside it, so the Claude Code numbers come from a small plugin in this repository. Install it once:

```sh
claude plugin marketplace add faelplg/harness-gauge
claude plugin install harness-gauge@harness-gauge
```

Inside a session, `/plugin marketplace add faelplg/harness-gauge` and `/plugin install harness-gauge@harness-gauge` do the same. Claude Code keeps a copy of the installed version, so update it when the plugin changes:

```sh
claude plugin marketplace update harness-gauge
claude plugin update harness-gauge@harness-gauge
```

If your Claude Code settings are managed declaratively (for example with Nix), load the plugin straight from your checkout instead. It then updates with `git pull`:

```json
{
  "env": { "CLAUDE_CODE_PLUGIN_DIRS": "/path/to/harness-gauge/plugins/harness-gauge" }
}
```

The plugin is a [mod](https://code.claude.com/docs/en/plugins/mods/overview) with one hook. After each turn, and whenever a plan window moves, it writes the windows Claude Code measured to `~/Library/Caches/harness-gauge/claude-rate-limits.json`. It needs no credentials and makes no network requests. Tested end to end with Claude Code 2.1.286, and CI checks it against 2.1.296. To remove it, run `claude plugin uninstall harness-gauge@harness-gauge`.

## Sources

Harness Gauge v1 supports only Claude Code and Codex.

Claude Code mods are a documented interface. Codex usage comes from a local format that may change. Each adapter fails independently and shows what happened in the app.

| Harness | Source | Setup |
| --- | --- | --- |
| Codex | Latest `rate_limits` event in `~/.codex/sessions` (or `$CODEX_HOME`) | None. Updates only when you use Codex. Readings are old after 30 minutes. Windows whose reset has passed are shown as zero. |
| Claude Code | Plan windows recorded by the [Claude Code plugin](#claude-code-plugin) | Install the plugin. Updates only when you use Claude Code, on a Pro or Max plan. Readings are old after 30 minutes. Windows whose reset has passed are shown as zero. |

The Copilot, Antigravity and Cursor adapters stay in `src/adapters/` but are not collected or shown in this version. They are planned to return in v1.1.

## Privacy

Harness Gauge has no server or telemetry. Its sources use the following local data and connections.

- Codex and Claude Code usage is read from local files. The collector makes no network requests and reads no credentials.
- Alert state, the short reading history behind the pace (`history.json`, written only by full refreshes) and other caches are kept in `~/Library/Caches/harness-gauge/` (or `$XDG_CACHE_HOME/harness-gauge/`). The Claude Code snapshot always stays in `~/Library/Caches/harness-gauge/`, because Claude Code and the app's LaunchAgent do not share environment variables.

## Troubleshooting

- **Claude Code shows "No Claude Code usage recorded yet".** Check that `claude plugin list` shows `harness-gauge@harness-gauge` as enabled (or that `CLAUDE_CODE_PLUGIN_DIRS` points to the plugin), then send a message in Claude Code. On an API key instead of a Pro or Max plan there are no plan windows to show. Organizations that allow only managed mods block the plugin.
- **"bun not found".** The app looks for Bun in `~/.bun/bin`, Homebrew, `/usr/local/bin`, and Nix profiles. Install it in one of those places.
- **"Cannot locate the collector".** The Homebrew service sets `HARNESS_GAUGE_ROOT` to its installation prefix. From a checkout the app finds `src/cli.ts` by walking up from its executable. If you run a copy outside the checkout, set `HARNESS_GAUGE_ROOT` to the project root.
- **To see raw data**, run `bun start` in the checkout. It prints the same JSON the app reads. A Homebrew install also provides `harness-gauge --help` to list the available command options.

## Development

```sh
bun start           # JSON report without alerts (accepts --only <harness>)
bun run captures /tmp/hg-captures   # renders the menu bar item and panel from fixtures to PNG, with contrast, shape and width tables
bun run shots <PR> <SHA> [outDir]   # UI pre-review shots of a PR head, see below
bun run gauge       # builds and runs the app once in the foreground
bun test
bun run typecheck
swift test --package-path app   # app tests; needs Xcode (Command Line Tools alone do not find Swift Testing)
```

`src/adapters/` contains one file per harness, and all adapters return the same shape (`HarnessReport` in `src/types.ts`). `src/cli.ts` combines everything into JSON and triggers alerts, while `src/alerts.ts` stores notification state in the cache folder. `src/history.ts` keeps the recent readings per window and `src/pace.ts` turns them into each window's `pace`.

The Claude Code plugin lives in `plugins/harness-gauge/`, and the repository root is its marketplace. Its tests run with Claude Code's own test kit:

```sh
claude plugin validate .
cd plugins/harness-gauge && claude plugin test
```

To try a change in a session without installing it, run `claude --plugin-dir plugins/harness-gauge`.

The menu bar app is in `app/` (an AppKit status item with a SwiftUI panel). It runs `bun src/cli.ts` every two minutes and when the Mac wakes. After changing Swift code, run `bun run install-gauge` again to rebuild and restart it.

The locally generated LaunchAgent contains absolute paths to your checkout. Do not commit it, local caches, credentials, or build artifacts.

### UI pre-review shots

```sh
bun run shots <PR> <SHA> [outDir]
```

For a pull request that changes the UI, check out its head commit and run this on the Mac. It renders the panel and the menu bar item, the same SwiftUI views the app draws, straight to PNG from fictitious fixture data, and writes them with a `manifest.json` to `~/.local/share/tecbot/ux-shots/harness-gauge/pr-<PR>/<SHA>/`, or to `outDir` if given. `SHA` is the full head commit and must match the checkout. Tecbot copies that folder to the bots' box at `/workspace/ux-shots/harness-gauge/pr-<PR>/<SHA>/` for the UI pre-review.

- `panel-<state>-light.png` and `panel-<state>-dark.png` for the 7 states (`lasts`, `runs-out`, `reached`, `old-data`, `error`, `loading`, `empty`), and `panel-<state>-increase-contrast.png`, one Increase Contrast pass of every state (light).
- `menubar-<state>-<hex>.png`: the item in each state on the 6 menu bar backgrounds of AC-G11 (`ffffff`, `ececec`, `d6d6d6`, `000000`, `1f1f22`, `3a3a3a`).
- `manifest.json`: the PR, the sha, and every PNG with its state, theme and sha256.

Two runs on the same commit write the same bytes on the same Mac: the clock is the fixture's, and the scale, locale and time zone are fixed. Another macOS version can draw the system font differently. The renderer behind SwiftUI's `ImageRenderer` keeps a private cache that moves text edges by 1-4/255 after 2-3 renders of the same content, so the command draws every shot once and discards it, draws and writes each shot once, then draws everything again and fails without a manifest if any shot changed. The command runs only when someone asks for it: no LLM or harness call, no loop, no schedule, nothing in CI. It refuses a folder that holds files it did not write.

Known limitation: the images show no real menu bar (a flat colour stands in for it) and no panel shadow.

## Contributing

Issues and pull requests are welcome. Run `bun test` and `bun run typecheck` before opening a PR, and `claude plugin test` if you changed the plugin. CI also builds the app on macOS 15 and macOS 26. A new harness is a new file in `src/adapters/` plus its tests in `test/`.

## Disclaimer

Harness Gauge is an independent project and is not affiliated with or endorsed by GitHub, OpenAI, Anthropic, Google, or Cursor. Product names belong to their owners. The Claude and OpenAI marks in `app/Logos/` come from [Simple Icons](https://simpleicons.org) (Claude from 16.41.0, OpenAI from 15.22.0) under CC0-1.0, and only identify the service whose usage is shown.

## License

[MIT](LICENSE)
