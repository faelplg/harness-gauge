# Quota Pill

A floating macOS pill that shows how much of your Claude Code and Codex quotas you have used.

The pill has one row per harness, `CC` for Claude Code and `CX` for Codex. Each row shows a state glyph, the fullest window in whole %, and the age of the data, such as `CC ✓ 62% · 3m ago` (`just now` under a minute). `✓` is OK, `▲` is a warning from 80%, `■` is critical from 95%, and `○` is stale or unknown: `○ stale · 3d ago` for a reading older than an hour (checked again as the pill sits on screen), `○ age unknown` for a reading without a timestamp, `○ –` when the source is unavailable, and `○ !` when an error occurred. The glyph on the left is the worst state across the rows. Text sits on an opaque dark backing inside the glass rim, so it stays legible over any wallpaper and with Reduce Transparency. When a threshold is crossed, macOS shows one notification per threshold in each reset cycle, titled with the state glyph and harness (`▲ Claude Code`), with a body such as `Claude Code at 82% · resets in 2h 10m`.

Claude Code and Codex readings become stale at one hour. Their row shows `○ stale` and the age (for example, `○ stale · 2d ago`) instead of a percentage, and the expanded panel keeps the recorded percentages and the time they were measured. Stale readings still trigger alerts because usage can only rise until the window resets.

The pill stays visible over full-screen apps. Hover over it to see usage details. Click a section to open that service's usage page. You can drag the pill, and its position is saved. The ↻ in the footer refreshes all sources, while the ↻ shown when hovering over a section refreshes only that harness. For Codex and Claude Code, this rereads local usage data. New measurements appear after the respective tool records them. Right-click offers "Refresh now" and "Quit".

You only need the harnesses you actually use. A harness without recorded usage shows `○ –`.

## Requirements

- macOS 15 or later. On macOS 26 the pill uses Liquid Glass; earlier versions get a blurred background.
- [Bun](https://bun.sh).
- Xcode 26 or its Command Line Tools (`xcode-select --install`), for Swift 6.2. Xcode 26 needs macOS 15.6 or later.

## Installation

```sh
git clone https://github.com/faelplg/quota-pill.git
cd quota-pill
bun install
bun run install-pill
```

`install-pill` builds the app and registers a LaunchAgent (`~/Library/LaunchAgents/org.quota-pill.agent.plist`) that starts it at login and restarts it after a crash, but respects "Quit". Installation and uninstallation also remove older Quota Pill agents pointing to the same checkout.

The pill runs from the checkout, so keep the folder where it is. If you move it, run `bun run install-pill` again. To update, pull and reinstall:

```sh
git pull
bun install
bun run install-pill
```

To remove it:

```sh
bun run uninstall-pill
```

### Claude Code plugin

Claude Code reports your plan usage only to code running inside it, so the Claude Code numbers come from a small plugin in this repository. Install it once:

```sh
claude plugin marketplace add faelplg/quota-pill
claude plugin install quota-pill@quota-pill
```

Inside a session, `/plugin marketplace add faelplg/quota-pill` and `/plugin install quota-pill@quota-pill` do the same. Claude Code keeps a copy of the installed version, so update it when the plugin changes:

```sh
claude plugin marketplace update quota-pill
claude plugin update quota-pill@quota-pill
```

If your Claude Code settings are managed declaratively (for example with Nix), load the plugin straight from your checkout instead. It then updates with `git pull`:

```json
{
  "env": { "CLAUDE_CODE_PLUGIN_DIRS": "/path/to/quota-pill/plugins/quota-pill" }
}
```

The plugin is a [mod](https://code.claude.com/docs/en/plugins/mods/overview) with one hook. After each turn, and whenever a plan window moves, it writes the windows Claude Code measured to `~/Library/Caches/quota-pill/claude-rate-limits.json`. It needs no credentials and makes no network requests. Tested end to end with Claude Code 2.1.286, and CI checks it against 2.1.296. To remove it, run `claude plugin uninstall quota-pill@quota-pill`.

## Sources

Claude Code mods are a documented interface. Codex usage comes from a local format that may change. Each adapter fails independently and shows what happened in the pill.

| Harness | Source | Setup |
| --- | --- | --- |
| Codex | Latest `rate_limits` event in `~/.codex/sessions` (or `$CODEX_HOME`) | None. Updates only when you use Codex. Readings are stale after 1 hour. Windows whose reset has passed are shown as zero. |
| Claude Code | Plan windows recorded by the [Claude Code plugin](#claude-code-plugin) | Install the plugin. Updates only when you use Claude Code, on a Pro or Max plan. Readings are stale after 1 hour. Windows whose reset has passed are shown as zero. |

The Copilot, Antigravity and Cursor adapters stay in `src/adapters/` but are not collected or shown in this version. They are planned to return in v1.1.

## Privacy

Quota Pill has no server or telemetry. Its sources use the following local data and connections.

- Codex and Claude Code usage is read from local files. The collector makes no network requests and reads no credentials.
- Alert state and other caches are kept in `~/Library/Caches/quota-pill/` (or `$XDG_CACHE_HOME/quota-pill/`). The Claude Code snapshot always stays in `~/Library/Caches/quota-pill/`, because Claude Code and the pill's LaunchAgent do not share environment variables.

## Troubleshooting

- **Claude Code shows "No Claude Code usage recorded yet".** Check that `claude plugin list` shows `quota-pill@quota-pill` as enabled (or that `CLAUDE_CODE_PLUGIN_DIRS` points to the plugin), then send a message in Claude Code. On an API key instead of a Pro or Max plan there are no plan windows to show. Organizations that allow only managed mods block the plugin.
- **"bun not found".** The pill looks for Bun in `~/.bun/bin`, Homebrew, `/usr/local/bin`, and Nix profiles. Install it in one of those places.
- **"Cannot locate the collector".** The app finds `src/cli.ts` by walking up from its executable. If you run a copy outside the checkout, set `QUOTA_PILL_ROOT` to the project root.
- **To see raw data**, run `bun start` in the checkout. It prints the same JSON the pill reads.

## Development

```sh
bun start           # JSON report without alerts (accepts --only <harness>)
bun run captures /tmp/qp-captures   # renders the pill in each state from fixtures to PNG, with contrast numbers
bun run pill        # builds and runs the pill once in the foreground
bun test
bun run typecheck
swift test --package-path app   # pill tests; needs Xcode (Command Line Tools alone do not find Swift Testing)
```

`src/adapters/` contains one file per harness, and all adapters return the same shape (`HarnessReport` in `src/types.ts`). `src/cli.ts` combines everything into JSON and triggers alerts, while `src/alerts.ts` stores notification state in the cache folder.

The Claude Code plugin lives in `plugins/quota-pill/`, and the repository root is its marketplace. Its tests run with Claude Code's own test kit:

```sh
claude plugin validate .
cd plugins/quota-pill && claude plugin test
```

To try a change in a session without installing it, run `claude --plugin-dir plugins/quota-pill`.

The pill is a SwiftUI app in `app/`. It runs `bun src/cli.ts` every two minutes and when the Mac wakes. After changing Swift code, run `bun run install-pill` again to rebuild and restart it.

The locally generated LaunchAgent contains absolute paths to your checkout. Do not commit it, local caches, credentials, or build artifacts.

## Contributing

Issues and pull requests are welcome. Run `bun test` and `bun run typecheck` before opening a PR, and `claude plugin test` if you changed the plugin. CI also builds the pill on macOS 15 and macOS 26. A new harness is a new file in `src/adapters/` plus its tests in `test/`.

## Disclaimer

Quota Pill is an independent project and is not affiliated with or endorsed by GitHub, OpenAI, Anthropic, Google, or Cursor. Product names belong to their owners.

## License

[MIT](LICENSE)
