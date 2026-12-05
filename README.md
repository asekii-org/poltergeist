# poltergeist

Drives keyboards, pointers, the clipboard, drag-and-drop and input methods
for testing Wayland programs. Poltergeist starts a headless
[sway](https://swaywm.org) session with a virtual keyboard and pointer;
the program under test opens its windows there and receives input as if a
person were typing and clicking, and the session can take screenshots.

Linux only. Needs `sway` on the `PATH` and the system libraries
`wayland-client` and `xkbcommon`.

## Installation

```yaml
development_dependencies:
  poltergeist:
    github: asekii-org/poltergeist
```

## Usage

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

Each method returns once the compositor has handled the input; the program
still has to read its events before it sees them.

### Sessions

`Poltergeist::Nested.new(output_width, output_height, layout:, variant:,
sway:, timeout:)` starts sway on one headless output and returns the
session; `close` stops it. `Nested.open` does both around a block.
`Nested.available?` tells whether sway is installed.

- `display`, `env`: the `WAYLAND_DISPLAY` name, and the environment a
  child process needs (`WAYLAND_DISPLAY`, `SWAYSOCK`).
- `export`: sets that environment in the current process.
- `width`, `height`: the output in logical pixels; `output_width`,
  `output_height` in buffer pixels.
- `scale = 2.0`: changes the output scale.
- `command("floating enable")`: runs a sway command.

The window that last opened has keyboard focus.

### Keyboard

| Method | Effect |
|---|---|
| `press(key)`, `release(key)`, `held?(key)` | one key |
| `tap(key, mods = None)` | press and release, holding *mods* around it |
| `hold(mods) { }` | hold modifiers while the block runs |
| `type(text)` | type text with the session's layout (no AltGr levels) |
| `release_all` | release everything still down |

Keys are `Poltergeist::Key` values named after their position on a US
keyboard (`:a`, `:digit1`, `:enter`, `:left_shift`, `:f12`, `:keypad_add`);
modifiers are `Poltergeist::Mods` (`Shift`, `Control`, `Alt`, `Super`).

### Pointer

| Method | Effect |
|---|---|
| `move_to(x, y)` | absolute position in logical pixels |
| `move_by(dx, dy)` | relative motion, as a mouse sends |
| `press(button)`, `release(button)`, `held?(button)` | one button |
| `click(button = Left, count = 1)` | clicks in a row (double click: `count: 2`) |
| `wheel(dy:, dx:)` | wheel notches, positive is down and right |
| `scroll(dy:, dx:)`, `scroll_end` | touchpad scrolling in pixels, then lifting the fingers |
| `release_all` | release every button |

Buttons are `Poltergeist::Button`: `Left`, `Right`, `Middle`, `Back`,
`Forward`.

### Clipboard

`session.clipboard` and `session.primary_selection` (pasted with the
middle button) are `Poltergeist::Clipboard`s:

| Method | Effect |
|---|---|
| `text = "..."` | offers text under the usual text MIME types |
| `set({"image/png" => bytes})` | offers bytes under MIME types of your choice |
| `clear` | empties it |
| `mimes`, `read(mime)`, `text` | what it holds; nil when nothing or after the timeout |

While the program under test holds the clipboard, it must take its events
for the read to finish; pass a block that does, and the read runs it while
it waits:

```crystal
window.clipboard = "copied"
session.clipboard.text { window.wait_events(10.milliseconds) } # => "copied"
```

### Drag and drop

`session.drag(x, y, text:, paths:, data:, actions:)` presses the left
button at (*x*, *y*) and starts dragging the data, the way a file manager
does; *paths* become `text/uri-list`.

```crystal
drag = session.drag(10, 10, paths: ["/tmp/report.pdf"])
drag.move_to(200, 150)
drag.drop                                      # or drag.cancel
drag.wait { window.wait_events(10.milliseconds) }
drag.finished? # => true when the program took the drop
drag.action    # => Poltergeist::Drag::Actions::Copy
```

`target` is the MIME type the window under the drag accepts, `dropped?`
whether the drop landed on a window that accepted it, `cancelled?` whether
it ended without a drop.

### Input method

`session.input_method` composes text into the focused text field as an
IME does:

| Method | Effect |
|---|---|
| `active?` | whether a text field takes input |
| `surrounding_text`, `cursor`, `anchor`, `purpose`, `hints` | what the field reports |
| `preedit(text, cursor_begin, cursor_end)` | shows text being composed; `""` clears it |
| `commit(text)` | inserts text |
| `delete_surrounding(before:, after:)` | deletes bytes around the cursor |

### Screenshots

`session.screenshot` returns a `Poltergeist::Screenshot` of the output in
buffer pixels: `width`, `height`, `pixels` (RGBA, top row first),
`[x, y]` for one pixel as `{r, g, b, a}`, `save(path)` and `to_png(io)`.

## Errors

`Poltergeist::Error` when sway is missing, fails to start, refuses a
command, a drag cannot start or the connection breaks; `ArgumentError` for bad sizes, unknown
layouts or text the layout cannot type.
