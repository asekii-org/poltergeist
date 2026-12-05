# poltergeist

Drives keyboards and pointers for testing Wayland programs. Poltergeist
starts a headless [sway](https://swaywm.org) session with a virtual
keyboard and pointer; the program under test opens its windows there and
receives input as if a person were typing and clicking.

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

## Errors

`Poltergeist::Error` when sway is missing, fails to start, refuses a
command or the connection breaks; `ArgumentError` for bad sizes, unknown
layouts or text the layout cannot type.
