# poltergeist for agents

Crystal shard that drives keyboards and pointers for testing Wayland
programs: a headless sway session with a virtual keyboard
(zwp_virtual_keyboard_v1) and pointer (zwlr_virtual_pointer_v1), or the
running desktop (any compositor) through /dev/uinput devices.

## Install and require

```yaml
development_dependencies:
  poltergeist:
    github: asekii-org/poltergeist
```

Needs system libs `wayland-client` (loaded at run time), `xkbcommon`; `sway` on the `PATH`
for `Nested`; write access to `/dev/uinput` (group `input`) for `Live`.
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
  variant: "", sway: "sway", timeout: 5.seconds, cursor: true)`;
  `Nested.open(...) { }` closes for you. `close` is idempotent; the
  compositor runs until then. `cursor: false` makes the pointer invisible
  (a blank Xcursor theme; `env` adds `XCURSOR_PATH`, `XCURSOR_THEME`), so
  screenshots never show it.
- `display`, `env`, `export`, `width`/`height` (logical),
  `output_width`/`output_height`, `scale=`, `command(sway_command)`,
  `layout(layout, variant = "")` (switches the virtual keyboard's keymap,
  releasing held keys; `ArgumentError` for an unknown layout).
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

## Live desktop

- `Live.new(display = ENV["WAYLAND_DISPLAY"], layout: nil, variant: "",
  stop: Key::Escape, settle: 500.milliseconds, pace: 4.milliseconds,
  grab_wait: Time::Span.zero)`;
  `Live.open(...) { }`. Devices are made on first use of `keyboard`,
  `pointer`, `touch`, `tablet` and named `poltergeist <kind> <pid>`.
- Input goes to whatever has focus on the real desktop: check the target
  window is focused before typing. A real press of `stop` removes all
  devices; afterwards input raises `Stopped` (`stopped?`).
- A device another program grabs (EVIOCGRAB, e.g. an input sharing tool
  that re-emits it, or sends it to another machine) prints once to stderr
  `note: another program grabbed NAME; its input goes where that program
  sends it`. Input continues; where it lands is up to that program.
- Such a tool grabs a new keyboard a moment later; keys sent before may be
  lost or lose their modifiers. `grab_wait` makes a new keyboard wait up to
  that long for a grab, ending early once it happens. sshbridge ignores
  devices named `poltergeist …` (`input.ignore`; 0.6.2 and older grab them
  within 2 s), so the harness and the MCP server do not wait.
- `StopWatch` looks for new keyboards every 0.5 s. A keyboard whose input a
  sharing tool sends to another machine cannot stop a session here.
- Motion, the wheel or a press right after a button release waits 40 ms:
  libinput delays the release by its debounce window but not motion or
  the wheel.
- `keyboard` uses the compositor's keymap (or `layout:`). `pointer`
  `move_to` maps over the workspace bounding box (`x`, `y`, `width`,
  `height`, `screens`); `scroll`/`scroll_end` move two fingers on a
  touchpad of their own (`poltergeist touchpad PID`), about a pixel a
  unit.
- `touch`: `down/move/up(x, y, finger = 0)`, `down?`, `tap`, `swipe`,
  `release_all`, `area=`. `tablet`: `hover`, `draw(x, y, pressure 0..1)`,
  `stroke`, `lift`, `leave`, `press/release(StylusButton)`, `held?`,
  `near?`, `touching?`, `area=`. `area` defaults to the workspace; set
  it when the compositor maps the device to one screen of several.
- `clipboard`/`primary_selection` use ext-data-control or
  wlr-data-control (KWin has ext; GNOME has neither → `Error`).
- `Live.new(nested.display, layout: "us")` aims the Wayland side at a
  nested session (screens, clipboard) while devices stay kernel-wide.

## Harness (golden-screenshot GUI tests)

- `require "poltergeist/harness"` (not loaded by `require "poltergeist"`).
- Write an executable: subclass `Poltergeist::Harness::Subject` (`name`,
  `arguments(test, app_id)`; optional `binary`, `keys`, `check`, `env`,
  `cleanup`) or `Poltergeist::Harness::Terminal` (`arguments(options,
  app_id)` with `options.cols/rows/command`), then
  `exit Poltergeist::Harness.run(ARGV, MyApp.new)`. The app must use the
  app id as its Wayland app id.
- CLI: `HARNESS [-m kde|sway] [-S] [-b BINARY] [-c FILE] [-o DIR] [-u] [-x]
  [-v] [CASE...]`, `HARNESS setup` (once per executable path, for KWin
  ScreenShot2). Exit 0 pass, 1 a case failed, 2 usage/cases error.
  Output in `out/<case>/` (log, `fifo.log` of the FIFO's lines, shots,
  `<shot>.diff.png`); a failed `expect` names the last line it skipped. Goldens sit
  next to the cases file: `goldens/<mode>/<case>/<shot>.png` (`kde`,
  `sway`), else the shared `goldens/<case>/<shot>.png`; `-u` writes the
  mode's own.
- Modes: `kde` (default; the real Plasma session, takes over keyboard and
  pointer, stops on a real Escape press with exit 130 "aborted by Escape")
  and `sway` (nested headless sway, for CI; `-S` shows it as a window).
  Shots show no pointer in either mode.
- `kde`: the window loses its server-side decoration and keeps its client
  size. When another program's window takes the focus (e.g. the one
  `wl-paste` maps on clipboard changes), the next key or shot activates
  the app again and prints `note: took the focus back from CLASS (pid N)`;
  focus going to the app's own other window, or to none, fails "the
  window lost the keyboard focus to …". Activating it retries for 1 s,
  then fails "the window did not get the keyboard focus; CLASS has it".
  Steps `free-focus` and `unfocus` stop the taking back until `focus`:
  keys then reach a dock of the app (a quick terminal).
- Cases file grammar (keys, steps, escapes) is in guides/harness.md "Cases file".
  Key `layout: LAYOUT [VARIANT]` types the case on that xkb layout (`key`
  and `type` name what the layout types: on `fr`, `key ctrl+q` presses
  the key in the place of A); sway mode only, other modes fail the case
  "layout needs mode sway".
  The app gets `POLTERGEIST_FIFO` (`echo LINE > "$POLTERGEIST_FIFO"` pairs
  with step `expect LINE`), `POLTERGEIST_DIR`, and `SWAYSOCK` in sway mode.
- Gotcha: `drag` across text selects by character cells and may overshoot;
  select words with `move` + `click left 2`.
- Judged steps `see TEXT`, `point TEXT`, `click [BUTTON] [COUNT] on TEXT`
  ask a model about the settled window's screenshot. They need
  `require "poltergeist/harness/jev"` (`TYPESAFE_API_KEY`, optional
  `TYPESAFE_DEFAULT_MODEL`/`TYPESAFE_BASE_URL`, network, one paid call
  each; no extra shard); without a judge they
  fail with `no judge; require "poltergeist/harness/jev"`. Threshold 0.7:
  `Poltergeist::Harness.judge = Poltergeist::Harness::Jev.new(0.8, client)`.
  Failures read `does not see "…" (p=0.42, needs 0.7)` / `cannot find`;
  Jev errors become step failures `Jev: …` (`Jev: HTTP 400: reason`);
  connection failures, 408, 429 and 5xx are retried twice.
- Extension point (`:nodoc:`): subclass `Poltergeist::Harness::Judge`
  (`initialize(threshold)`, `see(image, statement) : Float64`,
  `find(image, target) : {probability, center_x, center_y}` with the
  center as 0–1 fractions of the image; raise `Judge::Error`) and assign
  it to `Poltergeist::Harness.judge`.

## MCP server (agents driving GUIs)

- `src/poltergeist/mcp/main.cr` builds `poltergeist-mcp` (stdio; `check`,
  `setup`, `watch`, `close`, `version`); `require "poltergeist/mcp"` +
  `Poltergeist::MCP.serve(input, output)` embeds it. Not loaded by
  `require "poltergeist"`. Tools: guides/mcp.md.
- Everything under `Poltergeist::MCP` but `serve` is `:nodoc:`. Tools are
  data in `mcp/tools/*.cr` (a new one goes in a list there); input steps
  are the `STEPS` table in `mcp/tools/input.cr`; a kind of desktop is a
  `Desktop` subclass in `mcp/desktops/`.
- `Harness::Input` drives any `Harness::Device` (keymap plus raw events);
  harness backends and MCP desktops both are one.
- A tool with `app: true` is hidden from the model and answered during other
  calls. `mcp/viewer.cr` streams sessions to a client's interface.
- Macros (`mcp/macro.cr`, YAML) are lists of tool calls: `Recorder` turns
  calls into steps, `Tools::Player` runs them through the same tools, for the
  tool `replay` and `poltergeist-mcp replay` (`mcp/replay.cr`). A new tool
  that acts on a session goes into `Recorder::TOOLS`; an argument that holds
  for one run only (an id, a pid) needs replacing in `Recorder#prepare`.
- `Reaper` cleans up after a server that was killed: tell it of every
  process and folder a session makes (`Reaper.process`, `Reaper.folder`).
- When the process ends, `Sessions#abandon` kills programs at once: clients
  send SIGKILL about 0.5 s after the first signal.
- `plugin/` is the Claude Code and Pi plugin around it: plugin/AGENTS.md.
- Nothing may print to stdout while serving: it carries the protocol.
- Live input is refused while `org.freedesktop.ScreenSaver` `GetActive` is
  true: KWin still lists the windows then, but keys reach the lock screen.
- Live screenshots need `poltergeist-mcp setup` once per executable path.
- A screenshot is still once nothing changed for 100 ms, counted from the
  last change or tool call: a nested desktop tells through
  `Desktop#changed_at` (`ChangeWatch`, screencopy damage), so a screen that
  already stands still is shown at once. Live desktops return nil there and
  compare pictures. A tool that changes something without `reads: true`
  restarts the count by itself; within one call use `Desktop#touch`.
- `mcp/accessibility.cr` reads controls over AT-SPI. A nested desktop starts
  its own bus and registry with its first program (`AccessibilityBus`): the
  desktop's launcher needs systemd, and a `dbus-daemon` may not start the
  registry under SELinux. Questions are sent in batches before the first
  answer is awaited. Positions are relative to the window and checked
  against Qt 6, Firefox and Chromium; GTK 4 leaves out paddings, in its hit
  test too, and refuses `GrabFocus`, so `Control#exact` is false there and a
  click uses its action. Chromium scales what is in a page by the screen.
- Typed text has no pause between keys in nested sessions
  (`Desktop#typing_delay`), where each key waits for sway; live keeps 8 ms.
- `Harness::KWin#eval` runs in one script that stays loaded and asks for
  work over D-Bus (about 2 ms a call, 12 ms when it must be loaded, as
  after 20 s without a call). It asks KWin each time; nothing is cached.
- `spec/mcp` covers nested sessions. Check live window handling without
  touching the desktop on `kwin_wayland --virtual` in a `dbus-run-session`
  with `KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1`; not input: uinput devices
  reach every compositor on the machine.

## Errors and gotchas

- `Poltergeist::Error`: sway missing or failing to start (message has the
  log tail), sway refusing a command, `/dev/uinput` not writable, broken
  connection. `Poltergeist::Stopped < Error` after the stop key.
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

## Vendored Wayland

- `src/poltergeist/wayland.cr`, `src/poltergeist/wayland/`, `THIRD_PARTY_NOTICES` are written by `tools/vendor.cr` of the [wayland](https://gitlab.com/shpeckman/wayland) repository from `wayland.yml`. Never edit them: fix the runtime there, or add an interface to `wayland.yml`, then run `crystal run tools/vendor.cr -- PATH/TO/poltergeist/wayland.yml` in that repository.
- `Poltergeist::Pointer` hides the standard library's `Pointer` in there, so
  that code writes `::Pointer`.

## :nodoc: for other shards

- `Poltergeist::LibXkb`: libxkbcommon bindings (context, keymap from RMLVO
  names with `RuleNames`, keymap as string, state). Use these instead of
  declaring the same C functions with a different struct, which Crystal
  rejects as a fun redefinition. It also binds `xkb_keymap_num_layouts`,
  `xkb_keymap_num_levels_for_key`, `xkb_keymap_key_get_mods_for_level`,
  `xkb_keysym_from_name` and `xkb_utf32_to_keysym`.
