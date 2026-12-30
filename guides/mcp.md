---
title: MCP server
description: Let AI agents run, see and drive GUI programs over MCP.
tags: [mcp, agents]
---

# MCP server

`poltergeist-mcp` serves nested sessions and the running KDE Plasma
desktop to AI agents over the Model Context Protocol (stdio). Install it
as in [Installation](installation.md#mcp-server); the
[plugin](../plugin/README.md) sets it up in Claude Code and Pi.

```
poltergeist-mcp                         # serve on stdio
poltergeist-mcp check                   # what works on this machine
poltergeist-mcp setup                   # let this executable take live screenshots
poltergeist-mcp watch SOCKET [SESSION]  # stream what a server's sessions show
poltergeist-mcp close SOCKET [SESSION]  # close one of them
```

| Variable                                  | Effect                                                                                                          |
|-------------------------------------------|-----------------------------------------------------------------------------------------------------------------|
| `POLTERGEIST_WIDTH`, `POLTERGEIST_HEIGHT` | nested session size                                                                                             |
| `POLTERGEIST_LAYOUT`                      | nested session keyboard layout                                                                                  |
| `POLTERGEIST_ACCESSIBILITY=off`           | programs in nested sessions do not report their controls, unless `session_open` asks with `accessibility: true` |
| `POLTERGEIST_LIVE=off`                    | refuses live sessions                                                                                           |

## Tools

| Tool                                      | Does                                                                        |
|-------------------------------------------|-----------------------------------------------------------------------------|
| `session_open`, `session_close`, `status` | opens a `nested` (default) or `live` session, closes it, lists them         |
| `configure`                               | a nested session's layout or scale; runs a sway command                     |
| `launch`, `program_log`, `program_stop`   | starts a program and waits for its window, shows its output, ends it        |
| `windows`, `window`                       | lists windows; focuses, places, closes one or changes its state             |
| `controls`                                | lists the buttons, fields, menus and texts a window reports                 |
| `screenshot`                              | the desktop, a window or a region, once it holds still                      |
| `input`                                   | steps: text, keys, clicks, drags, wheel, touchpad, touch, pen, input method |
| `drop`                                    | drags files or text into a window (nested)                                  |
| `clipboard_read`, `clipboard_write`       | clipboard or primary selection, as text                                     |
| `wait`                                    | a window opens, closes or gets focus; a program prints a text or ends       |

Positions are logical desktop pixels, or pixels of the screenshot whose
number is passed as `shot`. A nested session has its own D-Bus session
bus, so single-instance programs open there instead of on the desktop.

## Controls

Programs report their controls over AT-SPI, the interface screen readers
use. `controls` lists them with role, name, place and state, and the
pointer steps of `input` take a name instead of a position:

```json
{"action": "click", "on": "Save"}
{"action": "click", "on": "menu item Save"}
```

A step waits up to 2 seconds for the control to appear, so one call can
open a menu and choose from it. The name must match whole, except for case
and the dots of `Open…`; a part of a name, or a name that fits several
controls, fails with the list of them. A program has 3 seconds to tell its
controls.

| Program            | Support                                                                      |
|--------------------|------------------------------------------------------------------------------|
| Qt 6, Firefox      | everything                                                                   |
| Chromium, Electron | everything when started with `--force-renderer-accessibility`                |
| GTK 4              | places are approximate; `on` clicks buttons through the program's own action |
| terminals, games   | usually nothing                                                              |

Needs `at-spi2-core` installed. A nested session has an accessibility bus
of its own, which can change how a program behaves or slow it down; open
the session with `accessibility: false` to test it without. A live session reads what the user's programs report already
and turns nothing on.

## Live sessions

Keys go only to the window the agent names and its dialogs; a button is
pressed only once the pointer is where it was sent, and not when another
window covers the named one there. Nothing is sent
while the screen is locked. A real Escape press stops the session;
another opens only when the agent says the user agreed.

## Viewer

The hidden tool `viewer` returns a socket path (set it with
`POLTERGEIST_SOCKET`) for a client's own interface. `watch` prints a JSON
line from it on every change: `sessions`, the pictured `session`, its
picture's `revision` and the `png` in base64.

## Embedding

`require "poltergeist/mcp"` and `Poltergeist::MCP.serve(input, output)`
serve the same tools from another program.

## Building releases

`packager build .` builds the static `.run` and `tar.gz` archives
(`make stage-static` in an Alpine container, podman by default;
`CONTAINER=docker` otherwise).
