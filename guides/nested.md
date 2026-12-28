---
title: Nested sessions
description: Run programs in a headless sway, send them input, and take screenshots.
tags: [sway, headless, input, screenshots]
---

# Nested sessions

`Poltergeist::Nested` runs a headless sway with a virtual keyboard and
pointer. Programs opened in it get input as from a person and can be
screenshotted.

```crystal
require "poltergeist"

Poltergeist::Nested.open(1280, 800) do |session|
  session.export # windows opened from here on appear in the session

  window = MyApp::Window.new
  session.pointer.move_to(100, 50)
  session.pointer.click
  session.keyboard.type("hello\n")
  session.keyboard.tap(:s, :control)
end
```

Each call returns once the compositor handled the input; the program
still has to read its events.

In specs:

```crystal
SESSION = Poltergeist::Nested.available? ? Poltergeist::Nested.new(800, 600).tap(&.export) : nil
Spec.after_suite { SESSION.try &.close }
```

## Session

`Nested.new(output_width = 1280, output_height = 800, layout: "us",
variant: "", sway: "sway", timeout: 5.seconds, cursor: true)` starts sway
on one headless output; `close` stops it. `Nested.open` wraps a block.
`Nested.available?` tells whether sway is installed. `cursor: false`
hides the pointer from screenshots.

| Method                       | Effect                                                             |
|------------------------------|--------------------------------------------------------------------|
| `display`, `env`             | `WAYLAND_DISPLAY`, and the environment a child process needs       |
| `export`                     | sets that environment in this process                              |
| `width`, `height`            | output in logical pixels (`output_width`, `output_height`: buffer) |
| `scale = 2.0`                | output scale                                                       |
| `command("floating enable")` | runs a sway command                                                |
| `layout("de", "nodeadkeys")` | switches the keyboard's xkb layout                                 |

The newest window has keyboard focus. Sway tiles windows to fill the
output unless they float.

## Keyboard

| Method                                     | Effect                                      |
|--------------------------------------------|---------------------------------------------|
| `press(key)`, `release(key)`, `held?(key)` | one key                                     |
| `tap(key, mods = None)`                    | press and release, holding *mods* around it |
| `hold(mods) { }`                           | holds modifiers while the block runs        |
| `type(text)`                               | types with the session's layout (no AltGr)  |
| `release_all`                              | releases everything still down              |

Keys are `Poltergeist::Key`, named by US position (`:a`, `:digit1`,
`:enter`, `:left_shift`, `:f12`). Modifiers are `Poltergeist::Mods`:
`Shift`, `Control`, `Alt`, `Super`.

## Pointer

| Method                                              | Effect                                    |
|-----------------------------------------------------|-------------------------------------------|
| `move_to(x, y)`, `move_by(dx, dy)`                  | absolute (logical pixels) or relative     |
| `press(button)`, `release(button)`, `held?(button)` | one button                                |
| `click(button = Left, count = 1)`                   | clicks in a row                           |
| `wheel(dy:, dx:)`                                   | wheel notches; positive is down, right    |
| `scroll(dy:, dx:)`, `scroll_end`                    | touchpad pixels, then lifting the fingers |
| `release_all`                                       | releases every button                     |

Buttons: `Left`, `Right`, `Middle`, `Back`, `Forward`.

## Clipboard

`clipboard` and `primary_selection`:

| Method                        | Effect                                |
|-------------------------------|---------------------------------------|
| `text = "..."`                | offers text                           |
| `set({"image/png" => bytes})` | offers bytes under chosen MIME types  |
| `clear`                       | empties it                            |
| `mimes`, `read(mime)`, `text` | contents; nil when empty or timed out |

When the program under test owns the selection, pass a block that pumps
its events:

```crystal
session.clipboard.text { window.wait_events(10.milliseconds) } # => "copied"
```

## Drag and drop

`drag(x, y, text:, paths:, data:, actions:)` presses the left button and
starts dragging; *paths* become `text/uri-list`.

```crystal
drag = session.drag(10, 10, paths: ["/tmp/report.pdf"])
drag.move_to(200, 150)
drag.drop                                      # or drag.cancel
drag.wait { window.wait_events(10.milliseconds) }
drag.finished? # => true when the program took the drop
drag.action    # => Poltergeist::Drag::Actions::Copy
```

Also `target` (accepted MIME type), `dropped?`, `cancelled?`.

## Input method

| Method                                                     | Effect                          |
|------------------------------------------------------------|---------------------------------|
| `active?`                                                  | a text field takes input        |
| `surrounding_text`, `cursor`, `anchor`, `purpose`, `hints` | what the field reports          |
| `preedit(text, cursor_begin, cursor_end)`                  | composing text; `""` clears it  |
| `commit(text)`                                             | inserts text                    |
| `delete_surrounding(before:, after:)`                      | deletes bytes around the cursor |

State the program reports changes only after it took its events.

## Screenshots

`screenshot` returns a `Poltergeist::Screenshot` in buffer pixels:
`width`, `height`, `pixels` (RGBA), `[x, y]` → `{r, g, b, a}`,
`save(path)`, `to_png(io)`.

## Errors

- `Poltergeist::Error`: sway missing, failing or refusing a command, a
  drag that cannot start, `/dev/uinput` not writable, a broken connection.
- `Poltergeist::Stopped` (an `Error`): input after a live session's stop key.
- `ArgumentError`: bad size, unknown layout, text the layout cannot type,
  a finger not down, a pen button pressed away from the screen.
