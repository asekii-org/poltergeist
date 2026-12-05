# poltergeist for agents

Crystal shard that drives keyboards and pointers for testing Wayland
programs: a headless sway session with a virtual keyboard
(zwp_virtual_keyboard_v1) and pointer (zwlr_virtual_pointer_v1).

## Install and require

```yaml
development_dependencies:
  poltergeist:
    github: asekii-org/poltergeist
```

Needs `sway` on the `PATH` and system libs `wayland-client`, `xkbcommon`.
`require "poltergeist"`; everything is under `Poltergeist`.

## Typical spec setup

```crystal
SESSION = Poltergeist::Nested.available? ? Poltergeist::Nested.new(800, 600).tap(&.export) : nil
Spec.after_suite { SESSION.try &.close }
```

`export` sets `WAYLAND_DISPLAY` and `SWAYSOCK` in this process, so windows
opened afterwards land in the session. For child processes pass
`session.env`. Skip (`pending!`) when `SESSION` is nil.

## API

- `Nested.new(output_width = 1280, output_height = 800, layout: "us",
  variant: "", sway: "sway", timeout: 5.seconds)`; `Nested.open(...) { }`
  closes for you. `close` is idempotent; the compositor runs until then.
- `display`, `env`, `export`, `width`/`height` (logical),
  `output_width`/`output_height`, `scale=`, `command(sway_command)`.
- `keyboard`: `press`, `release`, `held?`, `tap(key, mods)`,
  `hold(mods) { }`, `type(text)`, `release_all`. Keys are evdev-coded
  `Poltergeist::Key` (US position names: `:a`, `:digit1`, `:enter`,
  `:left_shift`, `:f12`); `Mods` = Shift, Control, Alt, Super.
- `pointer`: `move_to(x, y)`, `move_by(dx, dy)`, `press`/`release`/`held?`
  (`Button` Left, Right, Middle, Back, Forward), `click(button, count:)`,
  `wheel(dy:, dx:)` (notches),
  `scroll(dy:, dx:)` + `scroll_end` (touchpad pixels), `release_all`.
- `clipboard`, `primary_selection`: `text=`, `set(Hash(String, Bytes))`,
  `clear`, `mimes`, `read(mime, timeout)`, `text(timeout)`; the readers
  take an optional block run while waiting (pump the program under test
  there when it holds the selection). nil = empty or timed out.
- `drag(x, y, text:, paths:, data:, actions: Drag::Actions)` → `Drag`:
  `move_to`, `drop`, `cancel`, `wait(timeout) { pump }`, `target`,
  `action`, `dropped?`, `finished?`, `cancelled?`. Holds the left button
  until `drop`/`cancel`; the window first sees the pointer leave.
- `input_method`: `active?`, `surrounding_text`, `cursor`, `anchor`,
  `purpose`, `hints`, `preedit(text, cursor_begin, cursor_end)`,
  `commit(text)`, `delete_surrounding(before:, after:)` (bytes).
- `screenshot(timeout)` → `Screenshot`: `width`, `height` (buffer
  pixels), `pixels` (RGBA), `[x, y]` → `{r, g, b, a}`, `save(path)`,
  `to_png(io)`.
- Every input call returns after a compositor roundtrip; the client under
  test must still dispatch its events (e.g. a short settle loop).

## Errors and gotchas

- `Poltergeist::Error`: sway missing or failing to start (message has the
  log tail), sway refusing a command, broken connection.
- `ArgumentError`: non-positive size, unknown layout, `type` text with a
  character the layout cannot produce without AltGr (raised before any
  key is sent).
- The output starts focused on the newest window; sway tiles windows to
  fill the output unless made floating (`command("floating enable")`
  needs a focused window).
- State the program reports (input method `active?`, `surrounding_text`,
  a drag's `target`) changes only after the program took its events:
  settle the window before reading it.
- `drag` raises `Error` when the press does not reach its overlay or the
  compositor does not start the drag.
- Only modifiers held through `press`/`tap`/`hold` reach clients; the
  session tracks modifier state itself because wlroots does not for
  virtual keyboards.

## :nodoc: for other shards

- `Poltergeist::LibXkb`: libxkbcommon bindings (context, keymap from RMLVO
  names with `RuleNames`, keymap as string, state). Use these instead of
  declaring the same C functions with a different struct, which Crystal
  rejects as a fun redefinition.
