# poltergeist plugin: notes for agents

The Claude Code and Pi plugin around the MCP server of this shard (`../src/poltergeist/mcp/`). Change tools there, then run `tools/setup`; this folder holds no tool code.

- Install: Claude `claude plugin marketplace add asekii-org/poltergeist` (or a checkout's path), `claude plugin install poltergeist@poltergeist`. Pi: `pi install git:github.com/asekii-org/poltergeist` (or a checkout's path). The marketplace is `../.claude-plugin/marketplace.json`, the Pi package `../package.json`.
- Versions: one with the shard; `/project:ship` bumps `shard.yml`, `package.json` and `plugin/.claude-plugin/plugin.json` (`../.project.json`).
- Shared by both hosts: `skills/poltergeist/SKILL.md`, `shared/summary.ts` (texts of the tool rows), `tools/`, and the type `Overview` in `claude/types/index.d.ts`.
  - `tools/serve` starts the server, or runs it with the arguments given; exits 1 with `run /poltergeist:setup` when it is not built.
  - `tools/outdated` prints a line when the server and the plugin are of different versions.
  - `claude/commands/record.md` is the prompt of `/poltergeist:record` on both hosts; `shared/replay.ts` parses `/poltergeist:replay`, which runs the server's command line, not the model.
  - `tools/setup [live]` builds it from `POLTERGEIST_SOURCE`, else the checkout the plugin is in, else `~/.asekii-org/poltergeist`, else a clone; `live` registers it with KWin for screenshots.

|                            | Claude Code (2.1.352+)                               | Pi                                                                                              |
|----------------------------|------------------------------------------------------|-------------------------------------------------------------------------------------------------|
| Server                     | `.claude-plugin/plugin.json`                         | `pi/extensions/index.ts`, `registerMcpServer`                                                   |
| Tool names                 | `mcp__plugin_poltergeist_poltergeist__<tool>`        | `mcp__poltergeist__<tool>`, from codemode scripts                                               |
| Asks before a live session | `tools/guard`, a PreToolUse hook                     | `tool_call` handler; blocks where nobody can be asked                                           |
| Live view                  | pane, `claude/hooks/register.tsx`                    | widget above the editor, `pi/extensions/view.ts`                                                |
| Closes a session           | button in the pane                                   | `/poltergeist:close [ID]`                                                                       |
| Options                    | `userConfig` in the manifest                         | `/poltergeist:settings`, `poltergeist.json` in Pi's agent folder, `POLTERGEIST_*` variables win |
| Commands                   | `setup [live]`, `view`, `record`, `replay`, `macros` | the same, `view [ID]`, plus `close` and `settings`                                              |

- Both views follow `tools/serve watch SOCKET [SESSION]`. Claude asks the app-only tool `viewer` for the socket; Pi names it in `POLTERGEIST_SOCKET`. Do not poll an MCP tool instead: every call runs the user's own tool hooks.
- `live: off` is enforced by the server on both hosts. An invalid value counts as `ask`.
- `claude/commands/*.md` are what runs where mods do not (`claude -p`).
- Test: `bun run test` in the repository's root (Pi, then the Claude mod); `claude plugin eval plugin --mocks off --allow-real-servers --allow-tools ToolSearch 'mcp__plugin_poltergeist_poltergeist__*'` (paid model calls, opens headless sessions).
- Gotchas:
  - The server is built into `~/.local/share/poltergeist/bin/`, not the plugin: KWin allows screenshots per executable path, and the plugin's path changes with every version. `tools/paths` falls back to `poltergeist-mcp` on the `PATH` (a packaged install).
  - Do not name a folder `bin/`: Claude Code puts it on the shell's `PATH`.
  - Claude opens a pane unasked only from 144 terminal columns; below that the mod hints at `/poltergeist:view` once. Pictures need kitty, Ghostty or (Claude) the desktop app.
  - Claude draws a row before the call's input has arrived: `summary` must not guess from a missing field.
  - Pi lists the calls of a codemode script itself; the one-line rows are for direct calls.
  - Pi overlays cannot hold pictures, hence the widget.
  - Pi sends no screenshots to the model while `images.blockImages` is true in its settings; the extension warns once.
  - Claude Code kills a server half a second after its first signal: shutdown must not wait for programs (`Sessions#abandon`).
