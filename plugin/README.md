# poltergeist plugin

Lets Claude Code and Pi run, see and drive Linux GUI programs, through the MCP server of the [poltergeist](../README.md) shard.

- **Nested sessions**: a headless sway compositor with its own keyboard, pointer, clipboard and D-Bus session bus. Your desktop stays yours.
- **Live sessions**: your running KDE Plasma desktop, only after you confirm. Press Escape to stop.

## Install

Claude Code:

```sh
claude plugin marketplace add asekii-org/poltergeist
claude plugin install poltergeist@poltergeist
```

Pi:

```sh
pi install git:github.com/asekii-org/poltergeist
```

Both take the path of a checkout instead. Then run `/poltergeist:setup`, which builds the server; in Claude Code reconnect it with `/mcp`. Run setup again after updating; both hosts tell when the server and the plugin are of different versions.

`/poltergeist:setup live` also lets the server take screenshots of your desktop: it writes `~/.local/share/applications/poltergeist-mcp.desktop`, which names the server to KWin. Delete that file to take it back.

## Use

Ask the agent to start, look at or test a program.

- **Live view**: a headless session shows while the agent works, with its windows and programs: in a pane beside the chat in Claude Code, above the editor in Pi. It opens by itself, in Claude Code from 144 terminal columns; `/poltergeist:view` opens it anywhere, and hides it in Pi. Pictures need kitty, Ghostty or Claude's desktop app.
- **Your desktop**: the agent asks before every live session, and the status line says while one is open.
- **Input sharing**: with [sshbridge](https://github.com/shpeckman/sshbridge), switch your keyboard and mouse to another machine and the agent has this desktop to itself. To stop it, switch back and press Escape. Switching back alone does not stop it.
- **Macros**: `/poltergeist:record NAME TASK` has the agent do a task and save it; `/poltergeist:replay NAME [VALUE=TEXT]...` repeats it without a model, `/poltergeist:macros` lists what there is. `--visible` shows the session in a window, `--live` lets a macro of your own desktop take it over.
- **Closing**: the button in Claude's pane, `/poltergeist:close` in Pi.
- **Options**: control of your own desktop (`ask`, `allow`, `off`), live view (`auto`, `manual`), size, keyboard layout and controls by name (`on`, `off`) of headless sessions. In Claude Code `/plugin`, then Configure; in Pi `/poltergeist:settings`.

In Pi, `images.blockImages` must be false, or the model gets no screenshots.

## Requirements

Crystal, `wayland-client`, `xkbcommon`, `sway` and `dbus-daemon`; live sessions need KDE Plasma 6 on Wayland and write access to `/dev/uinput` (usually the `input` group).

The server is built from `POLTERGEIST_SOURCE`, else the checkout the plugin is in, else `~/.asekii-org/poltergeist`, else a clone, into `~/.local/share/poltergeist/bin/`. Without that build, the plugin uses `poltergeist-mcp` on the `PATH`, such as one installed from a release's `.run` or `tar.gz`.
